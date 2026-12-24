// Stock pool rendering and recommendation fetching: pool tabs, sector filters,
// candidate tables and the overview ledger refresh. Extracted from navigation.js
// unchanged in behavior.
import {selectedMarket, marketRows, marketName} from './market-scope.js';
import {watchSectorLabels, sectorNames} from './state.js';
import {$, option} from './dom.js';
import {replaceSelectOptions} from './select-control.js';
import {workspace, account, recommendationCache} from './workspace-state.js';
import {activeView, poolView, catalogPool, poolSector, workspaceModules, setPool, doSubscribe, requestRecommendations} from './navigation.js';

export function poolCandidates() {
  if (poolView === 'watch') {
    return {rows: marketRows(account().stocks).filter((stock) => poolSector === 'all' || stock.sector === poolSector)};
  }
  return recommendationCache.get(rankKey()) ?? {rows: []};
}

export function rankKey() {
  return [selectedMarket, poolView, poolSector].join('/');
}

export function renderPool() {
  $('pool-title').textContent = '股票池';
  $('pool-count').textContent = marketName() + ' · ' + account().name + ' · ' + marketRows(account().stocks).length + ' 只自选';
  $('overview-agent-research').disabled = !marketRows(account().stocks).length;
  for (const tab of document.querySelectorAll('[data-pool="recommended"],[data-pool="trending"]')) tab.hidden = !['CN', 'HK', 'US'].includes(selectedMarket);
  const tableMode = activeView === 'stocks' && !catalogPool() ? poolView : null;
  $('pool-sector-control').hidden = !tableMode || tableMode === 'signals' || (tableMode !== 'watch' && selectedMarket !== 'CN');
  workspaceModules.marketCatalog.enter(activeView === 'stocks' && catalogPool() ? poolView : null);
  workspaceModules.candidates.show(tableMode);
  if (!tableMode) {
    if (poolView === 'portfolio') workspaceModules.marketCatalog.updateQuotes();
    return;
  }
  workspaceModules.candidates.update();
  if (tableMode === 'signals') return;
  const selector = $('pool-sector');
  const sectorOptions = [
    option('all', poolView === 'watch' ? '全部板块' : '市场榜单'),
    ...(poolView === 'watch' ? [option('', '未分类')] : []),
    ...Object.entries(poolView === 'watch' ? watchSectorLabels(account().stocks) : sectorNames).map(([id, label]) => option(id, label)),
  ];
  const optionsKey = JSON.stringify(sectorOptions.map((item) => [item.value, item.textContent]));
  if (selector.dataset.options !== optionsKey) {
    replaceSelectOptions(selector, ...sectorOptions);
    selector.dataset.options = optionsKey;
  }
  selector.value = poolSector;
}

export function localPoolData() {
  const data = poolCandidates();
  if (poolView === 'watch') return {...data, sectors: watchSectorLabels(account().stocks), empty: '当前板块还没有自选股。'};
  const at = data.fetched_at && new Date(data.fetched_at).toLocaleTimeString('zh-CN', {hour12: false});
  const caption = [data.source ?? '腾讯财经', data.scope, data.ranking && data.ranking + '降序', at && '获取于 ' + at,
    data.status === 'failed' && data.rows.length ? '刷新失败 · 上次榜单' : ''].filter(Boolean).join(' · ');
  const empty = !workspace.sources.quotes ? '请在设置中启用报价快照。' : data.status === 'failed'
    ? '腾讯财经榜单暂时无法获取。' : data.status === 'done' ? '腾讯财经未返回匹配的证券。' : '正在读取腾讯财经榜单…';
  return {...data, caption, empty};
}

export async function doRequestRecommendations(force = false) {
  if (activeView !== 'stocks' || !['recommended','trending'].includes(poolView) || !workspace.sources.quotes) return;
  const key = rankKey();
  const cached = recommendationCache.get(key);
  if (cached?.status === 'loading' || (!force && cached && Date.now() - cached.at < 60000)) return;
  const entry = {...cached, rows: cached?.rows ?? [], status: 'loading', at: Date.now()};
  recommendationCache.set(key, entry);
  const params = new URLSearchParams({market: selectedMarket, kind: poolView, sector: poolSector});
  try {
    const response = await fetch('/api/catalog/candidates?' + params, {signal: AbortSignal.timeout(12000)});
    if (!response.ok) throw new Error();
    Object.assign(entry, await response.json(), {status: 'done'});
  } catch { entry.status = 'failed'; }
  if (activeView === 'stocks' && key === rankKey() && recommendationCache.get(key) === entry) {
    renderPool();
    doSubscribe();
  }
}

export async function refreshOverviewLedger() {
  if (document.hidden || activeView !== 'overview') return;
  const owner = account().id;
  if (workspaceModules.overviewLedgerRequest?.owner === owner) return;
  const request = {owner};
  workspaceModules.overviewLedgerRequest = request;
  try { await workspaceModules.paper.refresh({quiet: true}); }
  finally { if (workspaceModules.overviewLedgerRequest === request) workspaceModules.overviewLedgerRequest = undefined; }
}