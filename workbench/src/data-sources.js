import {researchHeaders} from './identity.js';
import {markets} from './state.js';
import {runTime} from './research-state.js';

// 只读面板：GET /api/market/warehouse、/api/market/feeds、/api/market/calendar/{market}。
// 后端把缺口序列化成 [from, to] 数组（Python tuple），也兼容 {from, to} 对象，两种形状都要能读。
const $ = (id) => document.getElementById(id);
const calendarMarkets = ['CN', 'HK', 'US'];
const requestTimeout = 12000;

export const providerNames = Object.freeze({
  tencent: '腾讯财经', sina: '新浪', eastmoney: '东方财富', yahoo: 'Yahoo Finance',
  edgar: 'SEC EDGAR', cninfo: '巨潮资讯', warehouse: '本机仓库',
  hkex: '披露易 HKEXnews', csindex: '中证指数', nasdaq: 'Nasdaq',
});

export const feedStates = Object.freeze({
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

// delay_seconds 是后端按 secondary || primary 声明的延迟（firewatch_feed.py），所以归属那条通道。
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

// 后端声明过的通道都列出来；本轮没有健康记录的（edgar、cninfo）如实标注，不伪装成正常。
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

// 分歧阈值是后端 firewatch_feed.py 的 TOLERANCE = 0.005，也就是 0.5%。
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

// 核验区间取仓库里已声明的历史范围；没有覆盖记录时退回最近 90 天。当日 bar 要收盘后才入库，
// 所以区间终点用仓库的 last，不用今天，免得把今天报成缺口。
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

async function request(path, signal) {
  let response;
  try {
    response = await fetch('/api/market' + path, {method: 'GET', cache: 'no-store',
      headers: researchHeaders(), signal: signal ?? AbortSignal.timeout(requestTimeout)});
  } catch {
    throw new Error('无法连接本地行情服务。');
  }
  const payload = await response.json().catch(() => ({}));
  if (!response.ok) throw new Error(typeof payload.detail === 'string' ? payload.detail : '本地行情服务暂不可用。');
  return payload;
}

export function createDataSources({el}) {
  const feedback = $('data-sources-feedback'), refreshButton = $('data-sources-refresh');
  const providers = $('data-source-providers'), coverage = $('data-source-coverage'),
    channels = $('data-source-channels'), gaps = $('data-source-gaps'), diverged = $('data-source-diverged');
  const coverageCaption = $('data-source-coverage-caption'), feedCaptionNode = $('data-source-feed-caption'),
    channelNote = $('data-source-channel-caption');
  let loading = false;

  function announce(message, error = false) {
    feedback.textContent = message;
    feedback.dataset.error = String(error);
  }

  function row(title, detail, warning = false) {
    const item = el('li');
    item.append(el('strong', '', title));
    if (detail) item.append(el('small', '', detail));
    // A failure row has to say what to do next, not only that something failed;
    // the section's 刷新 button is the only re-check affordance.
    if (warning) {
      item.dataset.warning = 'true';
      item.append(el('small', '', '点上方「刷新」重新核验。'));
    }
    return item;
  }

  function fill(list, items, emptyText) {
    list.replaceChildren(...(items.length ? items : [row(emptyText, '', false)]));
    list.dataset.empty = String(!items.length);
  }

  function render(warehouse, feeds, calendars) {
    const detail = feeds?.detail ?? {};
    fill(providers, warehouse ? providerRows(warehouse.health, detail)
      .map((item) => row(providerLabel(item.provider), item.text, item.warning)) : [],
      '仓库端点不可用 · 未读取通道健康记录。');

    const entries = coverageBySymbol(warehouse?.coverage ?? []);
    const window = coverageWindow(warehouse?.coverage ?? []);
    coverageCaption.textContent = warehouse
      ? `已收录 ${warehouse.symbols ?? entries.length} 个证券 · 声明区间 ${window.start} → ${window.end}`
      : '仓库端点不可用 · 未读取覆盖记录';
    fill(coverage, entries.map((entry) => {
      const item = row(entry.symbol, coverageLine(entry), coverageIncomplete(entry));
      if (coverageIncomplete(entry)) item.dataset.incomplete = 'true';
      return item;
    }), '仓库里没有该证券的 K 线记录。');

    const rows = arbitrationRows(warehouse?.agreements ?? [], detail);
    feedCaptionNode.textContent = feeds ? feedCaption(feeds) : '实时通道端点不可用 · 未读取本轮仲裁';
    channelNote.textContent = channelCaption(rows, feeds);
    const warnings = rows.filter((item) => item.state === 'diverge');
    const spread = Array.isArray(feeds?.diverged) ? feeds.diverged : [];
    diverged.textContent = spread.length ? `不一致标的：${spread.join(' · ')}` : '';
    diverged.dataset.warning = String(spread.length > 0 || warnings.length > 0);
    fill(channels, rows.map((item) => row(item.symbol, arbitrationLine(item), item.state === 'diverge')),
      '还没有通道比对记录。');

    fill(gaps, calendarMarkets.map((market) => {
      const payload = calendars.get(market);
      if (!payload) return row(markets[market]?.[0] ?? market, '日历端点不可用', true);
      const line = calendarLine(payload);
      return row(line.head, line.wholeRange
        ? `整段区间没有本地 bar：该市场历史未回填（基准 ${payload.reference ?? '未命名'}），不是市场未交易`
        : line.holes.length ? `缺口：${line.holes.join('；')}` : '无连续缺口', line.holes.length > 0 || line.wholeRange);
    }), '没有日历记录。');
  }

  async function refresh({manual = false} = {}) {
    if (loading) return;
    loading = true;
    if (manual) refreshButton.disabled = true;
    const problems = new Map();
    const failed = (label) => (error) => {
      const text = error instanceof Error ? error.message : String(error);
      problems.set(text, [...(problems.get(text) ?? []), label]);
      return null;
    };
    const warehouse = await request('/warehouse').catch(failed('仓库状态'));
    const feeds = await request('/feeds').catch(failed('实时通道'));
    const window = coverageWindow(warehouse?.coverage ?? []);
    const calendars = new Map();
    const params = new URLSearchParams({start: window.start, end: window.end});
    await Promise.all(calendarMarkets.map(async (market) => {
      calendars.set(market, await request(`/calendar/${market}?${params}`).catch(failed(`${markets[market]?.[0] ?? market} 日历`)));
    }));
    render(warehouse, feeds, calendars);
    announce(problems.size ? [...problems].map(([text, labels]) => `${labels.join('、')}不可用：${text}`).join('；') : '',
      problems.size > 0);
    loading = false;
    refreshButton.disabled = false;
  }

  if (refreshButton) refreshButton.addEventListener('click', () => refresh({manual: true}));
  return {refresh};
}
