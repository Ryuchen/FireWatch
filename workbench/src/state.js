export const defaultSources = Object.freeze({provider: 'tencent', quotes: true, daily: true, intraday: true, interval: 1});
export const sectorNames = Object.freeze({PCB: 'PCB', '封测': '半导体封测', '昇腾': '昇腾生态', '家装': '家装建材'});
export const watchlistLimit = 80;
export function watchSectorLabels(stocks) {
  return Object.fromEntries([...Object.entries(sectorNames), ...stocks.filter(({sector}) => sector)
    .map(({sector}) => [sector, Object.hasOwn(sectorNames, sector) ? sectorNames[sector] : sector])]);
}
export const markets = Object.freeze({CN: ['A 股', 'CNY', 'Asia/Shanghai'], US: ['美股', 'USD', 'America/New_York'],
  HK: ['港股', 'HKD', 'Asia/Hong_Kong'], JP: ['日经', 'JPY', 'Asia/Tokyo'],
  KR: ['韩国', 'KRW', 'Asia/Seoul'], SG: ['新加坡', 'SGD', 'Asia/Singapore']});
const marketSuffixes = Object.freeze({HK: 'HK', T: 'JP', JP: 'JP', KS: 'KR', KQ: 'KR', KN: 'KR', KR: 'KR', SI: 'SG', SG: 'SG'});
const regionalIndexes = ['HSI.HK', 'HSCEI.HK', 'HSTECH.HK', 'N225.JP', 'NKVI.JP', 'KOSPI.KR',
  'KOSPI200.KR', 'KOSDAQ.KR', 'STI.SG', 'FSTM.SG', 'SGDOW.SG'];

export function marketFor(symbol) {
  if (/^(sh|sz|bj)\d{6}$/.test(symbol)) return 'CN';
  return symbol?.includes('.') ? marketSuffixes[symbol.split('.').at(-1)] ?? 'US' : 'US';
}
export const channelNames = Object.freeze({quotes: '报价快照', daily: '日 K 线', intraday: '分钟 K 线'});
export const evidenceChannels = Object.freeze({...channelNames, benchmark: '深证 A 指基准',
  limits: '涨停价与收盘', flow: '分单资金流', filing: '财报', market_cap: '市值快照', contract: '合同公告'});
const documentChannels = new Set(['filing', 'market_cap', 'contract']);
export const storageKey = 'firewatcher_workbench_v1';

const defaultStocks = [
  {symbol: 'sz002815', name: '崇达技术', sector: 'PCB'},
  {symbol: 'sz002077', name: '大港股份', sector: '封测'},
  {symbol: 'sz000158', name: '常山北明', sector: '昇腾'},
  {symbol: 'sz002463', name: '沪电股份', sector: 'PCB'},
];

export function normalizeTicker(value) {
  const s = value.trim().toUpperCase();
  if (regionalIndexes.includes(s)) return s;
  if (['SH000001', 'SH000300', 'SH000688', 'SZ399001', 'SZ399006', 'SZ399107'].includes(s)) return s.toLowerCase();
  const match = /^(?:(SH|SZ|BJ))?([036489]\d{5})(?:\.(SH|SZ|SS|BJ))?$/.exec(s);
  if (match) {
    const [, prefix, code, suffix] = match;
    const exchange = /^[69]/.test(code) && !code.startsWith('92') ? 'SH' : /^[489]/.test(code) ? 'BJ' : 'SZ';
    if ([prefix, suffix].some((id) => id && (id === 'SS' ? 'SH' : id) !== exchange)) return null;
    return exchange.toLowerCase() + code;
  }
  if (/^\d{1,5}\.HK$/.test(s)) return s.split('.')[0].padStart(4, '0') + '.HK';
  if (/^(?:\d{3}[0-9A-Z]|\d{5})\.T$|^\d[0-9A-Z]{5}\.(KS|KQ|KN)$|^[0-9A-Z][0-9A-Z-]{1,9}\.SI$/.test(s)) return s;
  return /^[A-Z][A-Z0-9-]{0,9}$/.test(s) ? s : null;
}

export function displayTicker(symbol) {
  const match = /^(sh|sz|bj)(\d{6})$/.exec(symbol);
  return match ? match[2] + '.' + match[1].toUpperCase() : symbol;
}

export function parseSources(value) {
  const channels = {};
  for (const key of Object.keys(channelNames)) {
    channels[key] = typeof value?.[key] === 'boolean' ? value[key] : defaultSources[key];
  }
  return {provider: 'tencent', ...channels, interval: [1, 3, 5, 10].includes(value?.interval) ? value.interval : 1};
}

function loadPortfolios(value) {
  if (!Array.isArray(value)) return [];
  return value.filter((group) => typeof group?.id === 'string' && typeof group.name === 'string' && Array.isArray(group.stocks))
    .slice(0, 30).map((group) => {
      const stocks = new Map();
      for (const stock of group.stocks) {
        const symbol = typeof stock?.symbol === 'string' && normalizeTicker(stock.symbol);
        if (symbol && !stocks.has(symbol) && stocks.size < 30) {
          stocks.set(symbol, {symbol, name: typeof stock.name === 'string' ? stock.name.slice(0, 120) : displayTicker(symbol)});
        }
      }
      return {id: group.id, name: group.name.slice(0, 48), stocks: [...stocks.values()]};
    });
}

export function loadWorkspace(storage) {
  const initial = [{id: 'default', name: '我的研究', stocks: defaultStocks.map((stock) => ({...stock}))}];
  let data, previous;
  try {
    data = JSON.parse(storage.getItem(storageKey));
    if (!data) {
      const legacy = JSON.parse(storage.getItem('flutter.research_accounts_v1'));
      previous = typeof legacy === 'string' ? JSON.parse(legacy) : legacy;
    }
  } catch { /* Retain the default when stored preferences are unreadable. */ }
  const book = data ?? previous;
  const savedAccounts = Array.isArray(book?.accounts) ? book.accounts.filter((account) =>
    typeof account?.id === 'string' && Array.isArray(account.stocks)) : [];
  const accounts = savedAccounts.length ? savedAccounts.map((account) => ({
    id: account.id,
    name: account.name ?? '我的研究',
    stocks: account.stocks.filter((stock) => typeof stock?.symbol === 'string')
      .map((stock) => ({...stock, sector: stock.sector ?? ''})),
    mapStocks: Array.isArray(account.mapStocks) ? account.mapStocks.filter((item) => typeof item === 'string') : [],
    mapBranches: Array.isArray(account.mapBranches) ? account.mapBranches : [],
    mapPositions: Object.fromEntries(Object.entries(account.mapPositions ?? {}).filter(([, point]) =>
      Number.isFinite(point?.x) && Number.isFinite(point?.y))),
    portfolios: loadPortfolios(account.portfolios),
  })) : initial;
  const active = accounts.find((account) => account.id === book?.active)?.id ?? accounts[0].id;
  const threads = Array.isArray(data?.threads) ? data.threads.filter((thread) => Array.isArray(thread?.turns)) : [];
  for (const thread of threads) {
    for (const turn of thread.turns) if (turn.status === 'running') turn.status = 'interrupted';
  }
  return {
    accounts, active, threads, activeThreads: data?.activeThreads ?? {},
    reportFiles: Array.isArray(data?.reportFiles) ? data.reportFiles.filter((item) => typeof item?.id === 'string'
      && typeof item.title === 'string' && typeof item.reportFile === 'string' && typeof item.content === 'string') : [],
    stationBriefs: Array.isArray(data?.stationBriefs) ? data.stationBriefs.filter((entry) =>
      accounts.some(({id}) => id === entry?.owner) && entry.report?.version === 1 && ['pre', 'post'].includes(entry.report.kind)
        && entry.report.market_dates && ['wallets', 'positions', 'risks', 'sectors', 'observations', 'fills']
          .every((key) => Array.isArray(entry.report[key]))) : [],
    market: Object.hasOwn(markets, data?.market) ? data.market : 'CN',
    sources: parseSources(data?.sources), paused: data?.paused === true,
  };
}

export function resolveScope(value, account, thread, catalog) {
  if (value.startsWith('stock:')) return {symbols: [value.slice(6)]};
  if (value.startsWith('portfolio:')) {
    const group = account.portfolios?.find(({id}) => id === value.slice(10));
    const symbols = group?.stocks.map(({symbol}) => symbol) ?? [];
    const representatives = new Map();
    for (const symbol of symbols) {
      const market = marketFor(symbol);
      if (!representatives.has(market)) representatives.set(market, symbol);
    }
    return {symbols: [...new Set([...representatives.values(), ...symbols])]};
  }
  if (value.startsWith('watch-sector:')) {
    const sector = value.slice('watch-sector:'.length);
    if (sector === '' || Object.hasOwn(watchSectorLabels(account.stocks), sector)) {
      return {watch_sector: sector, symbols: account.stocks.filter((stock) => stock.sector === sector).map((stock) => stock.symbol)};
    }
  }
  if (value.startsWith('sector:')) {
    const sector = value.slice(7);
    if (Object.hasOwn(sectorNames, sector)) return {sector, symbols: (catalog[sector] ?? []).map((stock) => stock.symbol)};
  }
  if (value === 'auto' && thread?.symbols?.length) return {symbols: thread.symbols, follow_up: true};
  return {symbols: account.stocks.map((stock) => stock.symbol)};
}

export function quoteDate(quote) {
  if (!quote?.as_of) return null;
  const stamp = new Date(quote.as_of);
  if (Number.isNaN(stamp.valueOf())) return null;
  return new Intl.DateTimeFormat('sv-SE', {dateStyle: 'short', timeZone: 'Asia/Shanghai'}).format(stamp);
}

export function trendRows(sample, quotes) {
  const candidates = sample
    .map((stock) => ({...stock, quote: quotes.get(stock.symbol)}))
    .filter((stock) => Number.isFinite(stock.quote?.change_pct) && quoteDate(stock.quote));
  const date = candidates.map((stock) => quoteDate(stock.quote)).sort().at(-1) ?? null;
  const rows = candidates.filter((stock) => quoteDate(stock.quote) === date)
    .sort((a, b) => Math.abs(b.quote.change_pct) - Math.abs(a.quote.change_pct) || a.symbol.localeCompare(b.symbol));
  return {date, rows};
}

export function evidenceUrl(raw, record) {
  try {
    const url = new URL(raw);
    if (url.protocol !== 'https:' || url.username || url.password) return null;
    if (record?.provider === 'eastmoney' && record.channel === 'filing' && !url.port
      && url.hostname === 'emweb.securities.eastmoney.com') return url.href;
    if (record?.provider === 'dataset' && documentChannels.has(record.channel)) return url.href;
    if (!url.port && ['qt.gtimg.cn', 'ifzq.gtimg.cn', 'web.ifzq.gtimg.cn'].includes(url.hostname)) return url.href;
    if (!url.port && record?.provider === 'yahoo' && url.hostname === 'query1.finance.yahoo.com'
      && url.pathname.startsWith('/v8/finance/chart/')) return url.href;
  } catch { /* A missing or malformed URL leaves the record as plain text. */ }
  return null;
}
