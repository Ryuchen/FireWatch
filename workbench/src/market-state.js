import {archiveForReport} from './report-archive.js';
import {researchRuns} from './research-state.js';
import {markets} from './state.js';

export const indices = Object.freeze([
  ['sh000001', '上证指数'], ['sz399001', '深证成指'], ['sz399006', '创业板指'],
  ['sh000300', '沪深 300'], ['sh000688', '科创 50'], ['sz399107', '深证 A 指'],
  ['HSI.HK', '恒生指数'], ['HSCEI.HK', '恒生国企指数'], ['HSTECH.HK', '恒生科技指数'],
  ['IXIC', '纳斯达克综合'], ['INX', '标普 500'], ['DJI', '道琼斯工业平均'],
  ['N225.JP', '日经 225'], ['NKVI.JP', '日经波动率指数'],
  ['KOSPI.KR', '韩国综合指数'], ['KOSPI200.KR', 'KOSPI 200'], ['KOSDAQ.KR', 'KOSDAQ 综合'],
  ['STI.SG', '海峡时报指数'], ['FSTM.SG', '富时新加坡中盘'], ['SGDOW.SG', '道琼斯新加坡'],
]);
export const indexNames = new Map(indices);
const clocks = Object.fromEntries(Object.values(markets)
  .map(([, code, timeZone]) => [code, new Intl.DateTimeFormat('sv-SE', {dateStyle: 'short', timeStyle: 'short', timeZone})]));
const decimals = new Intl.NumberFormat('zh-CN', {minimumFractionDigits: 2, maximumFractionDigits: 2});
const precision = new Intl.NumberFormat('zh-CN', {minimumFractionDigits: 2, maximumFractionDigits: 4});

export const price = (value) => Number.isFinite(value) ? precision.format(value) : '—';
export const sign = (value) => value > 0 ? 'up' : value < 0 ? 'down' : '';
export const percent = (value) => Number.isFinite(value) ? `${value > 0 ? '+' : ''}${value.toFixed(2)}%` : '—';
export const number = (value) => Number.isFinite(value) ? decimals.format(value) : '—';

export function quantity(value) {
  if (!Number.isFinite(value)) return '—';
  const absolute = Math.abs(value);
  if (absolute >= 1e12) return number(value / 1e12) + '万亿';
  if (absolute >= 1e8) return number(value / 1e8) + '亿';
  if (absolute >= 1e4) return number(value / 1e4) + '万';
  return decimals.format(value).replace(/\.00$/, '');
}

export function marketStamp(quote) {
  if (!quote?.as_of) return '';
  const at = new Date(quote.as_of);
  return Number.isFinite(at.valueOf()) ? (clocks[quote.currency] ?? clocks.CNY).format(at) : '';
}

export function marketBreadth(symbols, quotes) {
  const quoted = [...new Set(symbols)].map((symbol) => quotes.get(symbol)).filter((quote) => Number.isFinite(quote?.change_pct) && marketStamp(quote));
  const date = quoted.reduce((latest, quote) => [latest, marketStamp(quote).slice(0, 10)].sort().at(-1), '');
  const aligned = quoted.filter((quote) => marketStamp(quote).slice(0, 10) === date);
  const up = aligned.filter((quote) => quote.change_pct > 0).length;
  const down = aligned.filter((quote) => quote.change_pct < 0).length;
  return {date, up, down, flat: aligned.length - up - down, count: aligned.length,
    average: aligned.length ? aligned.reduce((sum, quote) => sum + quote.change_pct, 0) / aligned.length : null};
}

export function relatedStockReports(workspace, account, catalog, symbol) {
  return researchRuns(workspace.threads, account.id, workspace.reportFiles).filter(({turn}) => turn.reportFile
    ? archiveForReport(turn, account.stocks, catalog).symbols.includes(symbol)
    : turn.resolvedSymbols?.includes(symbol) || turn.artifact?.rows?.some((item) => item.symbol === symbol)
      || turn.records?.some((record) => record.symbol === symbol && record.channel !== 'benchmark'));
}

export function averages(rows, span) {
  let sum = 0;
  return rows.map((row, index) => {
    sum += row.close;
    if (index >= span) sum -= rows[index - span].close;
    return index + 1 >= span ? sum / span : null;
  });
}
