import {number, percent, price, quantity} from './market-state.js';
import {compareSortValues} from './table-sort.js';

const plainPercent = v => Number.isFinite(v) ? number(v) + '%' : '—';
export const metrics = {
  price: {label: '最新价', format: price}, change_pct: {label: '涨跌幅', format: percent},
  amplitude: {label: '振幅', format: plainPercent}, volume: {label: '成交量', format: quantity},
  turnover_amount: {label: '成交额', format: quantity}, turnover_pct: {label: '换手率', format: plainPercent},
  relative_volume: {label: '量比', format: number}, pe: {label: '市盈率', format: number},
  pb: {label: '市净率', format: number}, market_cap: {label: '总市值', format: quantity},
  float_cap: {label: '流通市值', format: quantity}, from_open: {label: '较开盘涨跌', format: percent},
};

// Keep form units, range checks and comparisons aligned for every metric.
export const rangeFields = [
  {metric: 'change_pct', low: 'minimum', high: 'maximum'},
  {metric: 'price', low: 'priceMin', high: 'priceMax'},
  {metric: 'pe', low: 'peMin', high: 'pe'},
  {metric: 'pb', low: 'pbMin', high: 'pb'},
  {metric: 'market_cap', low: 'market_cap', high: 'capMax', unit: '亿', factor: 1e8},
  {metric: 'float_cap', low: 'floatMin', high: 'floatMax', unit: '亿', factor: 1e8},
  {metric: 'volume', low: 'volume', high: 'volumeMax', unit: '股'},
  {metric: 'turnover_amount', low: 'turnover_amount', high: 'amountMax', unit: '万', factor: 1e4},
  {metric: 'turnover_pct', low: 'turnover_pct', high: 'turnoverMax', unit: '%'},
  {metric: 'amplitude', low: 'amplitude', high: 'amplitudeMax', unit: '%'},
  {metric: 'relative_volume', low: 'relative_volume', high: 'rvolMax', unit: '倍'},
  {metric: 'from_open', low: 'fromOpenMin', high: 'fromOpenMax', unit: '%'},
];

export function readPoolFilters(fields) {
  const ranges = [];
  for (const {metric, low, high, factor = 1} of rangeFields) {
    for (const [side, key] of [['min', low], ['max', high]]) {
      const raw = fields[key];
      if (raw != null && raw !== '' && Number.isFinite(Number(raw))) {
        ranges.push({metric, side, value: Number(raw) * factor});
      }
    }
  }
  return {q: fields.q?.trim() || '', concept: fields.concept?.trim() || '', exchange: fields.exchange || '', ranges,
    metric: fields.metric || '', ascending: fields.direction === 'asc', watched: fields.watched || '', freshness: fields.freshness || ''};
}

export function metricValue(key, quote, stock) {
  if (key === 'from_open') {
    return quote?.open > 0 && quote.price > 0 ? 100 * (quote.price - quote.open) / quote.open : null;
  }
  if (key === 'amplitude') {
    if (Number.isFinite(quote?.amplitude_pct)) return quote.amplitude_pct;
    return quote?.previous_close > 0 && quote.low > 0 && quote.high >= quote.low
      ? 100 * (quote.high - quote.low) / quote.previous_close : null;
  }
  return quote?.[key] ?? (key === 'relative_volume' ? stock?.relative_volume : null);
}

export function selectPoolRows(rows, filters, directory = false) {
  const term = filters.q.toLowerCase();
  const selected = rows.filter(({stock, name, ticker, quote, watched}) => {
    if (!directory && term && ![stock.symbol, name, ticker].some(v => v?.toLowerCase().includes(term))) return false;
    if (filters.watched && watched !== (filters.watched === 'yes')) return false;
    const status = !Number.isFinite(quote?.price) ? 'missing' : quote.stale ? 'stale' : 'fresh';
    if (filters.freshness && filters.freshness !== status) return false;
    return filters.ranges.every(({metric, side, value}) => {
      const current = metricValue(metric, quote, stock);
      return Number.isFinite(current) && (side === 'min' ? current >= value : current <= value);
    });
  });
  const field = filters.metric;
  if (!field) return selected;
  const type = field === 'name' || field === 'code' ? 'text' : field === 'quote_time' ? 'date' : 'number';
  const value = (row) => {
    if (field === 'name') return row.name;
    if (field === 'code') return row.ticker;
    if (field === 'quote_time') return row.quote?.as_of;
    return metricValue(field, row.quote, row.stock);
  };
  return selected.sort((a, b) => compareSortValues(value(a), value(b), type, filters.ascending ? 'asc' : 'desc'));
}
