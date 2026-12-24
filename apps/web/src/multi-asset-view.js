// Pure helpers for the multi-asset observatory: watchlist grouping, asset
// formatting, board sorting and detail mapping. Leaf module — imports only
// state.js constants, no DOM.
import {displayTicker, sectorNames} from './state.js';

export const ASSET_CLASSES = Object.freeze([
  {id: 'stocks', label: '股指'},
  {id: 'etf', label: 'ETF'},
  {id: 'futures', label: '期货'},
  {id: 'crypto', label: '加密货币'},
  {id: 'commodity', label: '大宗商品'},
]);

export function upperCode(symbol) {
  if (!symbol) return '—';
  return /^(sh|sz|bj)\d{6}$/.test(symbol) ? displayTicker(symbol) : symbol.toUpperCase();
}

export function groupWatchByIndustry(watch, industries) {
  const groups = new Map();
  for (const stock of watch) {
    const name = industries?.[stock.symbol]?.name || '未归类行业';
    if (!groups.has(name)) groups.set(name, []);
    groups.get(name).push(stock);
  }
  return [...groups.entries()].map(([name, stocks]) => ({name, stocks, average: averageChange(stocks)}))
    .sort((a, b) => (b.average ?? -Infinity) - (a.average ?? -Infinity) || a.name.localeCompare(b.name));
}

export function groupWatchBySector(watch) {
  const groups = new Map();
  for (const stock of watch) {
    const key = stock.sector || '';
    const name = key ? (sectorNames[key] ?? key) : '未分组';
    if (!groups.has(name)) groups.set(name, []);
    groups.get(name).push(stock);
  }
  return [...groups.entries()].map(([name, stocks]) => ({name, stocks, average: averageChange(stocks)}))
    .sort((a, b) => (b.average ?? -Infinity) - (a.average ?? -Infinity));
}

export function averageChange(stocks) {
  const values = stocks.map(({quote}) => quote?.change_pct).filter(Number.isFinite);
  return values.length ? values.reduce((sum, value) => sum + value, 0) / values.length : null;
}

export function sortRows(rows, key, direction) {
  const sign = direction === 'asc' ? 1 : -1;
  return [...rows].sort((a, b) => {
    const left = a[key], right = b[key];
    if (typeof left === 'number' && typeof right === 'number') return (left - right) * sign;
    if (typeof left === 'number') return -1;
    if (typeof right === 'number') return 1;
    return String(left ?? '').localeCompare(String(right ?? '')) * sign;
  });
}

export function sortBoards(rows, key, direction) {
  return sortRows(rows, key, direction);
}

export function formatFuturesChange(row) {
  const pct = row?.change_pct;
  if (!Number.isFinite(pct)) return '—';
  const basis = row.change_basis === 'prev_settle' ? '较昨结算' : '较前收';
  return `${basis} ${pct > 0 ? '+' : ''}${pct.toFixed(2)}%`;
}

export function formatCryptoPrice(quote) {
  if (!Number.isFinite(quote?.price)) return '—';
  const currency = quote.quote_currency || quote.currency || '';
  return `${quote.price.toLocaleString('zh-CN', {maximumFractionDigits: 4})} ${currency}`.trim();
}

export function formatCommodityPrice(row) {
  if (!Number.isFinite(row?.price)) return '—';
  const unit = row.unit_label ? ` ${row.unit_label}` : '';
  return `${row.price.toLocaleString('zh-CN', {maximumFractionDigits: 2})}${unit}`;
}

export function sourcesComparisonRows(detail) {
  return (detail?.sources_comparison ?? []).map((source) => ({
    name: source.name || source.adapter,
    available: Boolean(source.available),
    price: Number.isFinite(source.price) ? source.price.toLocaleString('zh-CN', {maximumFractionDigits: 4}) : '—',
    deviation: Number.isFinite(source.deviation_pct) ? `${source.deviation_pct > 0 ? '+' : ''}${source.deviation_pct.toFixed(2)}%` : '—',
    reason: source.available ? '' : (REASON_LABELS[source.reason] || source.reason || '该数据源暂不可用'),
  }));
}

export function linkageSpreadText(detail) {
  const spread = detail?.link_spread_pct;
  if (!Number.isFinite(spread)) return '联动差暂不可计算';
  return `内外盘联动差 ${spread > 0 ? '+' : ''}${spread.toFixed(2)} 个百分点`;
}

export function breadthRatio(breadth) {
  const traded = breadth?.traded ?? 0;
  if (!traded) return {up: 0, flat: 0, down: 0};
  return {
    up: (breadth.up ?? 0) / traded,
    flat: (breadth.flat ?? 0) / traded,
    down: (breadth.down ?? 0) / traded,
  };
}

export function assetListColumns(assetClass) {
  const base = [
    {key: 'name', label: '标的'},
    {key: 'symbol', label: '代码'},
    {key: 'price', label: '最新价'},
    {key: 'change_pct', label: '涨跌幅'},
  ];
  const extra = {
    etf: [{key: 'category_label', label: '分类'}, {key: 'turnover_pct', label: '换手率'}, {key: 'main_inflow', label: '主力净流入'}],
    futures: [{key: 'volume', label: '成交量(手)'}, {key: 'open_interest', label: '持仓量'}],
    crypto: [{key: 'high', label: '24h最高'}, {key: 'low', label: '24h最低'}, {key: 'turnover_amount', label: '成交额'}, {key: 'quote_currency', label: '计价币'}],
    commodity: [{key: 'high', label: '最高'}, {key: 'low', label: '最低'}, {key: 'previous_close', label: '昨收'}, {key: 'unit_label', label: '单位'}],
  };
  return [...base, ...(extra[assetClass] ?? [])];
}

export const ETF_CATEGORY_KEYS = Object.freeze(['all', 'broad', 'industry', 'cross_border', 'commodity', 'bond', 'money']);

const REASON_LABELS = Object.freeze({
  CircuitOpenError: '熔断保护中', RemoteProtocolError: '连接中断', TimeoutError: '请求超时',
  HTTPStatusError: '接口拒绝访问', UnsupportedCapability: '不支持该数据',
});

const ADAPTER_LABELS = Object.freeze({
  tencent: '腾讯财经', eastmoney: '东方财富', sina: '新浪财经', sina_futures: '新浪期货',
  local_compute: '本地计算', yahoo: 'Yahoo Finance', binance: '币安', coingecko: 'CoinGecko',
});

export function degradedText(degraded) {
  if (!Array.isArray(degraded) || !degraded.length) return '';
  return degraded.map((entry) => {
    if (typeof entry === 'string') return entry;
    if (entry && typeof entry === 'object') {
      const name = ADAPTER_LABELS[entry.adapter] || entry.adapter || '数据源';
      const reason = REASON_LABELS[entry.reason] || entry.reason;
      return reason ? `${name}（${reason}）` : String(name);
    }
    return String(entry);
  }).filter(Boolean).join('、');
}
