import {marketFor, markets} from './state.js';

export const currencies = Object.freeze({CNY: '人民币', HKD: '港币', USD: '美元', JPY: '日元', KRW: '韩元', SGD: '新加坡元'});
const days = Object.fromEntries(Object.values(markets)
  .map(([, currency, timeZone]) => [currency, new Intl.DateTimeFormat('sv-SE', {dateStyle: 'short', timeZone})]));

export function tickerCurrency(symbol) {
  return markets[marketFor(symbol)][1];
}

export function paperQuoteInput(symbol, quote) {
  if (!symbol || quote?.symbol !== symbol || !['tencent', 'yahoo'].includes(quote.source)
    || (quote.quote_currency ?? quote.currency) !== tickerCurrency(symbol)) return null;
  const {price, as_of: at} = quote;
  if (!Number.isFinite(price) || price <= 0 || !at || !Number.isFinite(new Date(at).valueOf())) return null;
  const text = String(Number(price.toFixed(4)));
  return Number(text) === price && /^\d{1,10}(?:\.\d{1,4})?$/.test(text) ? {price: text, at, stale: Boolean(quote.stale)} : null;
}

export function markedPortfolio(positions, quotes) {
  const bySymbol = new Map();
  const groups = new Map();
  for (const position of positions) {
    const {symbol, currency, quantity, basis} = position;
    const quote = quotes.get(symbol);
    const stamp = new Date(quote?.as_of);
    const valid = (quote?.quote_currency ?? quote?.currency) === currency && Number.isFinite(quote.price) && quote.price > 0 && Number.isFinite(stamp.valueOf());
    const date = valid ? days[currency]?.format(stamp) ?? null : null;
    const value = valid ? Math.round(quote.price * quantity * 100) : null;
    const move = valid && Number.isFinite(quote.previous_close) && quote.previous_close > 0
      ? value - Math.round(quote.previous_close * quantity * 100) : null;
    const marked = {...position, quote: valid ? quote : null, date, value, move,
      unrealized: value === null ? null : value - basis};
    bySymbol.set(symbol, marked);
    if (!groups.has(currency)) groups.set(currency, []);
    groups.get(currency).push(marked);
  }
  const totals = new Map();
  for (const [currency, rows] of groups) {
    const available = rows.filter((item) => item.value !== null);
    const date = available.map((item) => item.date).sort().at(-1) ?? null;
    const daily = available.filter((item) => item.date === date && item.move !== null);
    const value = available.reduce((sum, item) => sum + item.value, 0);
    for (const row of available) row.weight = value > 0 ? row.value / value : null;
    totals.set(currency, {value, count: rows.length, coverage: available.length, date, dailyCoverage: daily.length,
      unrealized: available.length ? available.reduce((sum, item) => sum + item.unrealized, 0) : null,
      daily: daily.length ? daily.reduce((sum, item) => sum + item.move, 0) : null});
  }
  return {bySymbol, totals};
}
