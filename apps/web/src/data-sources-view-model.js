import {markets} from './state.js';
import {runTime} from './research-state.js';

const providerNames = Object.freeze({
  tencent: '腾讯财经', sina: '新浪', eastmoney: '东方财富', yahoo: 'Yahoo Finance',
  edgar: 'SEC EDGAR', cninfo: '巨潮资讯', warehouse: '本机仓库',
  hkex: '披露易 HKEXnews', csindex: '中证指数', nasdaq: 'Nasdaq',
});

const feedStates = Object.freeze({
  agree: '一致', diverge: '不一致', single_channel: '只有单通道', unavailable: '备源不可用',
});

export function providerLabel(provider) {
  return providerNames[provider] ?? provider ?? '未知通道';
}

export function stateLabel(state) {
  return feedStates[state] ?? '待核验';
}

export function healthLine(item) {
  const errors = Number(item?.errors) || 0;
  if (item?.ok) return errors ? `正常 · 累计 ${errors} 次失败` : '正常';
  const parts = [`${errors} 次失败`];
  if (item?.last_error) parts.push('最近错误：' + item.last_error);
  parts.push(item?.last_ok ? `最近成功 ${runTime(item.last_ok)}` : '无成功记录');
  return parts.join(' · ');
}

export function providerDelays(detail, provider) {
  const seen = [];
  for (const item of Object.values(detail ?? {})) {
    if (!item) continue;
    const owner = item.secondary ?? item.primary;
    if (owner !== provider || !Number.isFinite(item.delay_seconds)) continue;
    seen.push(item.delay_seconds);
  }
  const values = [...new Set(seen)].sort((a, b) => a - b);
  return values.length ? `声明延迟 ${values.map((value) => `${value} 秒`).join('、')}` : '';
}

export function providerRows(health, detail) {
  const seen = new Map((health ?? []).filter((item) => item?.provider).map((item) => [item.provider, item]));
  const names = Object.keys(providerNames);
  for (const provider of seen.keys()) if (!names.includes(provider)) names.push(provider);
  return names.map((provider) => {
    const item = seen.get(provider);
    return {provider,
      text: item ? [healthLine(item), providerDelays(detail, provider)].filter(Boolean).join(' · ')
        : '后端本轮没有该通道的健康记录',
      warning: item ? !item.ok : false};
  });
}

export function channelCaption(rows, feeds) {
  if (!feeds) return '实时通道端点不可用 · 未读取本轮仲裁';
  const diverged = Array.isArray(feeds.diverged) ? feeds.diverged.filter(Boolean).length : 0;
  return `本轮比对 ${rows.length} 个标的 · 分歧阈值 0.50% · 不一致 ${diverged} 个`;
}

export function coverageBySymbol(rows) {
  const grouped = new Map();
  for (const row of rows ?? []) {
    if (!row?.symbol) continue;
    const entry = grouped.get(row.symbol) ?? {symbol: row.symbol, raw: null, qfq: null, provider: null, syncedAt: null};
    if (row.basis === 'raw' || row.basis === 'qfq') entry[row.basis] = row;
    if (row.provider) entry.provider = row.provider;
    if (typeof row.synced_at === 'string' && (!entry.syncedAt || row.synced_at > entry.syncedAt)) entry.syncedAt = row.synced_at;
    grouped.set(row.symbol, entry);
  }
  return [...grouped.values()].sort((a, b) => a.symbol.localeCompare(b.symbol));
}

const basisSpan = (basis, label) => basis
  ? `${label} ${basis.first} → ${basis.last} · ${basis.rows} 根`
  : `${label}缺失`;

export function coverageLine(entry) {
  return `${basisSpan(entry.qfq, '前复权')} · ${basisSpan(entry.raw, '不复权')} · ${providerLabel(entry.provider)} · `
    + `最近同步 ${runTime(entry.syncedAt) || '无记录'}`;
}

export function coverageIncomplete(entry) {
  return !entry.qfq || !entry.raw;
}

export function coverageWindow(coverage, today = new Date()) {
  const firsts = [], lasts = [];
  for (const row of coverage ?? []) {
    if (typeof row?.first === 'string' && row.first) firsts.push(row.first.slice(0, 10));
    if (typeof row?.last === 'string' && row.last) lasts.push(row.last.slice(0, 10));
  }
  if (!firsts.length || !lasts.length) {
    const end = today.toISOString().slice(0, 10);
    return {start: new Date(today.valueOf() - 90 * 86400000).toISOString().slice(0, 10), end};
  }
  return {start: firsts.sort()[0], end: lasts.sort().at(-1)};
}

export function holeRange(hole) {
  const from = Array.isArray(hole) ? hole[0] : hole?.from;
  const to = Array.isArray(hole) ? hole[1] : hole?.to;
  return typeof from === 'string' && typeof to === 'string' ? {from: from.slice(0, 10), to: to.slice(0, 10)} : null;
}

export function tradedDays(from, to) {
  let days = 0;
  for (const cursor = new Date(`${from}T00:00:00Z`), finish = new Date(`${to}T00:00:00Z`); cursor <= finish;) {
    const weekday = cursor.getUTCDay();
    if (weekday >= 1 && weekday <= 5) days += 1;
    cursor.setUTCDate(cursor.getUTCDate() + 1);
  }
  return days;
}

export function holeLine(hole) {
  const range = holeRange(hole);
  if (!range) return '';
  const days = tradedDays(range.from, range.to);
  return `${range.from} → ${range.to}${days ? ` · ${days} 个工作日无 bar` : ''}`;
}

export function calendarLine(payload) {
  const market = payload?.market;
  const openDays = payload?.open_days?.length ?? 0;
  const holes = (payload?.holes ?? []).map(holeLine).filter(Boolean);
  return {
    market,
    name: markets[market]?.[0] ?? market ?? '未知市场',
    head: `${markets[market]?.[0] ?? market ?? '未知市场'} · 基准 ${payload?.reference ?? '未命名'} · `
      + `区间 ${payload?.start ?? ''} → ${payload?.end ?? ''} · 交易日 ${openDays}`,
    holes,
    wholeRange: !openDays && holes.length > 0,
  };
}

export function arbitrationRows(agreements, detail) {
  const rows = new Map();
  for (const item of agreements ?? []) {
    if (!item?.symbol) continue;
    rows.set(item.symbol, {symbol: item.symbol, primary: item.primary, secondary: item.secondary,
      diff_pct: item.diff_pct ?? null, state: item.state ?? 'unknown', at: item.checked_at ?? null, fresh: false});
  }
  for (const [symbol, item] of Object.entries(detail ?? {})) {
    if (!symbol || !item) continue;
    rows.set(symbol, {symbol, primary: item.primary, secondary: item.secondary, diff_pct: item.diff_pct ?? null,
      state: item.state ?? 'unknown', at: null, fresh: true});
  }
  return [...rows.values()].sort((a, b) => a.symbol.localeCompare(b.symbol));
}

const percent = new Intl.NumberFormat('zh-CN', {minimumFractionDigits: 2, maximumFractionDigits: 2});

export function arbitrationLine(row) {
  const pair = row.secondary ? `${providerLabel(row.primary)} ↔ ${providerLabel(row.secondary)}` : providerLabel(row.primary);
  const label = row.state === 'unavailable' ? '备源不可用'
    : row.state === 'single_channel' || !row.secondary ? '只有单通道' : stateLabel(row.state);
  const parts = [pair];
  if (row.secondary && row.state !== 'unavailable') parts.push(`差异 ${percent.format(row.diff_pct ?? 0)}%`);
  parts.push(label);
  if (row.at) parts.push(`核验 ${runTime(row.at)}`);
  if (row.fresh) parts.push('本轮实时');
  return parts.join(' · ');
}

export function feedCaption(payload) {
  const watched = payload?.watched;
  const count = Array.isArray(watched) ? watched.length : Number(watched) || 0;
  const live = Object.values(payload?.live ?? {}).filter((stamp) => typeof stamp === 'string').length;
  return `仲裁轮次 ${Number(payload?.rounds) || 0} · 观察 ${count} 个标的 · 已比对 ${Number(payload?.checked) || 0} 个 · `
    + `有实时通道 ${live} 个（大陆 A 股没有 r_ 流式码，null 不是故障）`;
}

export function compactTime(raw) {
  if (typeof raw !== 'string' || !raw) return '无记录';
  return raw.slice(0, 16).replace('T', ' ');
}

export function healthTableRows(warehouse, feeds) {
  const health = Array.isArray(warehouse?.health) ? warehouse.health : [];
  const detail = feeds?.detail ?? {};
  const byProvider = new Map(health.filter(item => item?.provider).map(item => [item.provider, item]));
  return providerRows(health, detail).map(({provider}) => {
    const item = byProvider.get(provider);
    return {
      provider,
      ok: Boolean(item?.ok),
      errors: Number(item?.errors) || 0,
      lastOkText: compactTime(item?.last_ok),
      lastError: item?.last_error ?? null,
      missing: !item,
      delays: providerDelays(detail, provider),
    };
  });
}

export function arbStateMeta(row) {
  const label = row.state === 'unavailable' ? '备源不可用'
    : row.state === 'single_channel' || !row.secondary ? '只有单通道' : stateLabel(row.state);
  const tone = label === '一致' ? 'down' : label === '不一致' ? 'up'
    : label === '备源不可用' ? 'warning' : 'muted';
  return {label, tone};
}

export function arbPairText(row) {
  return row.secondary ? `${providerLabel(row.primary)} ↔ ${providerLabel(row.secondary)}` : providerLabel(row.primary);
}

export function arbDiffText(row) {
  return row.secondary && row.state !== 'unavailable' ? `差异 ${percent.format(row.diff_pct ?? 0)}%` : '—';
}

export function arbitrationModel(warehouse, feeds) {
  const rows = arbitrationRows(warehouse?.agreements ?? [], feeds?.detail ?? {});
  const divergedCount = Array.isArray(feeds?.diverged) ? feeds.diverged.filter(Boolean).length : 0;
  const agreeCount = rows.filter(row => row.state === 'agree').length;
  const caption = feeds
    ? `本轮比对 ${rows.length} 个标的 · 分歧阈值 0.50% · 不一致 ${divergedCount} 个`
    : '实时通道端点不可用 · 未读取本轮仲裁';
  return {rows, agreeCount, divergedCount, caption};
}

export function coverageModel(warehouse) {
  const entries = coverageBySymbol(warehouse?.coverage ?? []);
  const window = coverageWindow(warehouse?.coverage ?? []);
  const count = Number.isFinite(warehouse?.symbols) ? warehouse.symbols : entries.length;
  const caption = warehouse
    ? `已收录 ${count} 个证券 · 声明区间 ${window.start} → ${window.end}`
    : '仓库端点不可用 · 未读取覆盖记录';
  return {entries, caption, count};
}

export function basisSpanShort(basis) {
  if (!basis) return '缺失';
  return `${String(basis.first ?? '—').slice(0, 10)} → ${String(basis.last ?? '—').slice(0, 10)} · ${Number(basis.rows) || 0}`;
}

export function coverageIncompleteFlag(entry) {
  return coverageIncomplete(entry);
}

const calMarketNames = {CN: 'A 股', HK: '港股', US: '美股'};

export function calendarCardsModel(calendars) {
  return ['CN', 'HK', 'US'].map(market => {
    const payload = calendars.get(market) ?? null;
    if (!payload) {
      return {market, name: calMarketNames[market], head: '日历端点不可用', holes: [],
        wholeRange: false, hasGap: false, unavailable: true, detail: ''};
    }
    const info = calendarLine({...payload, market});
    const prefix = `${info.name} · `;
    const head = info.head.startsWith(prefix) ? info.head.slice(prefix.length) : info.head;
    const hasGap = info.holes.length > 0;
    return {
      market,
      name: calMarketNames[market],
      head,
      holes: info.holes,
      wholeRange: info.wholeRange,
      hasGap,
      unavailable: false,
      detail: info.wholeRange ? '整段区间没有本地 bar：该市场历史未回填'
        : hasGap ? `缺口：${info.holes.join('；')}` : '',
    };
  });
}

export function rateLimitText(rate) {
  const n = Number(rate);
  return Number.isFinite(n) && n > 0 ? `限速 ${n} 次/秒` : '';
}

export const capabilityLabelMap = {
  quote: '实时报价', bars: '历史 K 线', intraday: '分时数据', fundamentals: '基本面',
  disclosures: '公告披露', pool: '涨跌池', constituents: '指数成分',
};

export const capabilityIconMap = {
  quote: 'trending-up', bars: 'activity', intraday: 'clock', fundamentals: 'file-text',
  disclosures: 'file-text', pool: 'layers', constituents: 'layers',
};

export function providerBadgeMeta(provider) {
  if (provider.official) return {label: '官方', tone: 'accent'};
  if (provider.requires_key ?? provider.requiresKey) return {label: '需密钥', tone: 'warning'};
  return {label: '免费', tone: 'down'};
}
