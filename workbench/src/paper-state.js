import {marketFor, markets} from './state.js';

export const currencies = Object.freeze({CNY: '人民币', HKD: '港币', USD: '美元', JPY: '日元', KRW: '韩元', SGD: '新加坡元'});

// The wallet sits one layer above the brokerage account: money enters the
// wallet from outside, then moves between wallet and account, and only then
// into positions. These labels mirror the backend's `wallet_transfers.route`.
export const walletRoutes = Object.freeze({
  topup: '外部注资',
  withdraw: '提现到外部',
  to_account: '钱包 → 证券账户',
  from_account: '证券账户 → 钱包',
});

export function walletLabel(route) {
  return walletRoutes[route] ?? route;
}

/// Maps the fund dialog's direction + source onto the backend request.
export function fundMove(route, direction) {
  const wallet = route === 'wallet';
  if (direction === 'deposit') {
    return {path: '/transfers', direction: 'deposit', route: wallet ? 'wallet' : 'external',
      label: wallet ? '已从仿真钱包划转到证券账户。' : '模拟资金已转入。'};
  }
  return {path: '/transfers', direction: 'withdraw', route: wallet ? 'wallet' : 'external',
    label: wallet ? '已从证券账户划回仿真钱包。' : '模拟资金已转出。'};
}

/// Balance line for the wallet strip, including whether a transfer is possible.
export function walletStatus(row, currency) {
  if (!row) return `还没有 ${currency} 钱包，先注资后才能划转到证券账户。`;
  return `余额 ${currency} ${(row.balance / 100).toFixed(2)} · 累计注资 ${(row.contributed / 100).toFixed(2)}`;
}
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

// Round the entire trade or market value to cents, using the ledger's decimal
// half-up rule. Market quotes can carry more precision than manual fills.
function tradeCents(price, shares) {
  const [mantissa, exponent = '0'] = String(price).split('e');
  const [whole, fraction = ''] = mantissa.split('.');
  const units = BigInt(whole + fraction) * BigInt(shares);
  const scale = Number(exponent) - fraction.length + 2;
  if (scale >= 0) return Number(units * 10n ** BigInt(scale));
  const divisor = 10n ** BigInt(-scale);
  return Number((units + divisor / 2n) / divisor);
}

export function paperFillEstimate(price, quantity, fee, side, account) {
  const shares = Number(quantity);
  if (!/^\d{1,10}(?:\.\d{1,4})?$/.test(price) || !Number.isInteger(shares) || shares < 1 || shares > 10_000_000) return null;
  const gross = tradeCents(price, shares);
  if (!gross || gross > 10 ** 13) return null;
  let fees;
  if (account.buy_bps != null) {
    const rate = side === 'sell' ? account.sell_bps : account.buy_bps;
    const hundredthsOfBasisPoint = BigInt(Math.round(rate * 100));
    const commission = (BigInt(gross) * hundredthsOfBasisPoint + 500_000n) / 1_000_000n;
    fees = Math.max(account.minimum, Number(commission));
  } else {
    if (fee && !/^\d{1,10}(?:\.\d{1,2})?$/.test(fee)) return null;
    fees = Math.round(Number(fee) * 100);
  }
  return {gross, fees, net: side === 'sell' ? gross - fees : gross + fees};
}

export function markedPortfolio(positions, quotes) {
  const bySymbol = new Map();
  const groups = new Map();
  for (const position of positions) {
    const {symbol, currency, quantity, basis} = position;
    const quote = quotes.get(symbol);
    const stamp = new Date(quote?.as_of ?? undefined);
    const valid = (quote?.quote_currency ?? quote?.currency) === currency && Number.isFinite(quote.price) && quote.price > 0 && Number.isFinite(stamp.valueOf());
    const date = valid ? days[currency]?.format(stamp) ?? null : null;
    const value = valid ? tradeCents(quote.price, quantity) : null;
    const move = valid && Number.isFinite(quote.previous_close) && quote.previous_close > 0
      ? value - tradeCents(quote.previous_close, quantity) : null;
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

// Today's account P&L bridges the market-local opening position at yesterday's
// close to current marked value, net of today's trade cash flows and fees.
export function accountPnl(wallet, positions, ledgerDay, quotes, now = new Date()) {
  const {currency, cash, net_contributions: netContributions} = wallet;
  const localPositions = positions.filter(position => position.currency === currency);
  const {bySymbol, totals} = markedPortfolio(localPositions, quotes);
  const mark = totals.get(currency);
  const valuationComplete = !mark || mark.coverage === mark.count;
  const marked = [...bySymbol.values()].filter(row => row.quote);
  const oldest = rows => rows.reduce((first, quote) => !first || Date.parse(quote.as_of) < Date.parse(first.as_of) ? quote : first, null);
  const quoteAt = oldest(marked.map(row => row.quote));
  const equity = valuationComplete ? cash + (mark?.value ?? 0) : null;
  const day = days[currency]?.format(now);
  const result = {
    equity, unrealized: valuationComplete ? (mark?.unrealized ?? 0) : null,
    total: equity != null && Number.isFinite(netContributions) ? equity - netContributions : null,
    valued: marked.length, positions: localPositions.length, quoteAt, day, today: null, todayQuote: null,
    dailyReady: Boolean(day && ledgerDay?.day === day), missing: 0,
  };
  if (!result.dailyReady) return result;

  const activity = new Map(ledgerDay.trades.map(row => [row.symbol, row]));
  const requiredQuotes = [];
  let pnl = ledgerDay.income;
  for (const symbol of new Set([...bySymbol.keys(), ...activity.keys()])) {
    const position = bySymbol.get(symbol);
    const trade = activity.get(symbol);
    const current = position?.quantity ?? 0;
    const opening = current - (trade?.shares ?? 0);
    const quote = quotes.get(symbol);
    const date = new Date(quote?.as_of ?? undefined);
    const sameDay = (quote?.quote_currency ?? quote?.currency) === currency
      && Number.isFinite(date.valueOf()) && days[currency].format(date) === day;
    const canMark = !current || (position?.value != null && sameDay);
    const canValueOpening = !opening || (sameDay && Number.isFinite(quote.previous_close) && quote.previous_close > 0);
    if (opening < 0 || !canMark || !canValueOpening) {
      result.missing++;
      continue;
    }
    const openingValue = opening ? tradeCents(quote.previous_close, opening) : 0;
    pnl += (position?.value ?? 0) - openingValue + (trade?.cash ?? 0);
    if (current || opening) requiredQuotes.push(quote);
  }
  result.today = result.missing ? null : pnl;
  result.todayQuote = oldest(requiredQuotes);
  return result;
}
