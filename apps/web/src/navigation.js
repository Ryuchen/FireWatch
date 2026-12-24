// View navigation, workspace rendering, account/stock management and settings.
// Extracted from main.js unchanged in behavior. Live feed wiring lives in
// market-feed.js; conversation rendering lives in research-conversation.js.
import {inMarket, selectedMarket, setMarket, marketName, marketRows} from './market-scope.js';
export {inMarket, marketName};
import {researchRuns} from './research-state.js';
import {researchSymbols, stockNode} from './mind-state.js';
import {displayTicker, sectorNames, watchSectorLabels, watchlistLimit, marketFor} from './state.js';
import {indexNames} from './market-state.js';
import {replaceSelectOptions} from './select-control.js';
import {$, el, icon, button, option, empty} from './dom.js';
import {providerLabel} from './data-sources-view-model.js';
import {renderIcons} from './icons.js';
import {removeChartAnnotations} from './chart-annotations.js';
import {removeAccountData} from './paper.js';
import {identity, identityRequest, researchHeaders} from './identity.js';
export {identity, identityRequest, researchHeaders};
import {workspace, quotes, watchQuotes, catalog, account, thread, lastRun, uuid, persist, notify, openPanel, closePanel, preferredName, wsUrl, scopeAccount, setComposerAccountId, motionPreference} from './workspace-state.js';
export {workspace, account, thread, persist, notify, openPanel, closePanel, motionPreference, catalog};
import {renderConversation, renderLedger, renderScope, selectSkill, newThread, setChartDraft, setPageDraft, switchQuestionContext, openConversation, openMindStock, preparePageDraft, chartDraft, pageDraft, suggestedQuestion, suggestQuestion, updateStream, formatThread} from './research-conversation.js';
export {chartDraft, pageDraft, suggestedQuestion, updateStream, formatThread, newThread, renderScope, renderConversation, renderLedger};
export const setSuggestedQuestion = suggestQuestion;
import {updateScope, refreshScreeningTools} from './research-scope.js';
export {updateScope, refreshScreeningTools};
export function setSelectedSkill(value) { selectedSkill = value; }
import {startResearch, finishResearch, updateRunChrome, refreshResearchRuntime, currentResearchRuntime, setRuntimeRoute} from './research-run.js';
export {finishResearch};
import {subscribedSymbols, doSubscribe, connectFeeds, updateMarket, loadScene} from './market-feed.js';
export {loadScene, connectFeeds};
export {updateMarket, doSubscribe};
import {poolCandidates as poolCandidatesImpl, rankKey as rankKeyImpl, renderPool as renderPoolImpl, localPoolData as localPoolDataImpl, doRequestRecommendations, refreshOverviewLedger as refreshOverviewLedgerImpl} from './pool-view.js';
import {openAccounts, saveAccount, confirmAccountDelete, removeAccount, bindFeesPanel} from './account-management.js';
import {normalizeTicker} from './state.js';
import {channelNames} from './state.js';
import {changeSign} from './quote-format.js';

export const workspaceModules = {};
export function bindWorkspaceModules(mods) { Object.assign(workspaceModules, mods); }

export let activeView = location.hash === '#station-briefs' ? 'briefs' : 'overview';
export let detailReturn = 'overview';
export let poolView = 'signals';
export const catalogPool = () => poolView === 'catalog' || poolView === 'portfolio';
export let poolResearchScope;
export function setPoolResearchScope(scope) { poolResearchScope = scope; }
export let poolSector = 'all';
export function setPoolSector(value) { poolSector = value; }
export let selectedSkill = null;
export let researchDetailSymbol;
export let questionDrafts = new Map();
export let mindDraft;
export function setMindDraft(value) { mindDraft = value; }
export let activeResearch;
export function setActiveResearch(value) { activeResearch = value; }
export let ledgerRun;
export function setLedgerRun(value) {
  ledgerRun = value;
}
export let tickSocket;
export let tickRetry;
export let retries = 0;
export let connected = false;
export let channelError = false;
export function setTickSocket(value) { tickSocket = value; }
export function setTickRetry(value) { tickRetry = value; }
export function setRetries(value) { retries = value; }
export function setConnected(value) { connected = value; }
export function setChannelError(value) { channelError = value; }
export let scene;
export let sceneLoad;
export function setScene(value) { scene = value; }
export function setSceneLoad(value) { sceneLoad = value; }
export let stockBeingEdited;
export let selectedForRemoval;
export function setSelectedForRemoval(value) { selectedForRemoval = value; }
export let marketKey;
export function setMarketKey(value) {
  marketKey = value;
}
export let paperScopeKey;
export function setPaperScopeKey(value) { paperScopeKey = value; }

export function openStockDetail(symbol) {
  if (activeView !== 'detail') detailReturn = activeView;
  chooseView('detail', {symbol, focus: true});
}

export function showSettingsSection(heading, focus = true) {
  for (const control of document.querySelectorAll('[data-settings-jump]')) {
    const active = control.dataset.settingsJump === heading;
    control.setAttribute('aria-pressed', String(active));
    $(control.getAttribute('aria-controls')).hidden = !active;
  }
  if (focus) $(heading).focus();
}

// 模型不可用时把用户带到设置页的「大模型 API」区块，而不是用本地规则代答。
export function openModelSettings() {
  chooseView('settings', {focus: true});
  showSettingsSection('model-settings-title');
}

export function showResearchPane(pane) {
  const dock = $('research-dock');
  if (dock.hidden) dock.showModal();
  dock.setAttribute('data-pane', pane);
  for (const tab of document.querySelectorAll('[data-dock-pane]')) {
    const active = tab.dataset.dockPane === pane;
    tab.setAttribute('aria-pressed', String(active));
    $(tab.getAttribute('aria-controls')).hidden = !active;
  }
  if (pane === 'chat') $('prompt').focus();
}

export function focusResearch(pane = 'chat') {
  showResearchPane(pane);
  if (pane === 'conversation') $('conversation').focus();
}

export function revealEvidence() {
  showResearchPane('evidence');
}

export function setResearchDetailSymbol(symbol) {
  researchDetailSymbol = symbol;
}

export function chooseView(view, {runId, nodeId, fallbackNode, symbol, fillId, briefId, focus = false} = {}) {
  const prior = activeView;
  if (view !== 'settings' && location.hash === '#model-settings') {
    history.replaceState(history.state, '', location.pathname + location.search);
  }
  if (view === 'detail' && symbol) setMarket(marketFor(symbol));
  const targetRun = runId ?? (nodeId?.startsWith('run:') ? nodeId.slice(4) : null);
  if (targetRun) {
    const run = researchRuns(workspace.threads, account().id, workspace.reportFiles, {includeUnfinished: true})
      .find(({turn}) => turn.id === targetRun);
    if (run) {
      const symbols = researchSymbols(run, account().stocks, catalog);
      if (!symbols.length) setMarket(run.turn.market ?? 'CN');
      else if (!symbols.some(inMarket)) setMarket(marketFor(symbols[0]));
    }
  }
  syncMarketControls();
  if (view === 'briefs' && location.hash !== '#station-briefs') {
    history.replaceState({...history.state, briefReturn: prior}, '');
    history.pushState(null, '', '#station-briefs');
  } else if (view !== 'briefs' && location.hash === '#station-briefs') {
    history.pushState({briefReturn: view}, '', location.pathname + location.search);
  }
  if (prior === 'detail' && view !== 'detail') workspaceModules.stockDetail.leave();
  if (prior === 'paper' && view !== 'paper') workspaceModules.paper.clearLinkedFill();
  if (prior === 'evolution' && view !== 'evolution') workspaceModules.evolution?.leave();
  activeView = view;
  $('workspace-shell').dataset.workspaceView = view;
  $('overview-view').hidden = view !== 'overview';
  $('station-briefs').hidden = view !== 'briefs';
  $('detail-view').hidden = view !== 'detail';
  $('stocks-view').hidden = view !== 'stocks';
  $('research-view').hidden = view !== 'research';
  $('mind-view').hidden = view !== 'mind';
  $('paper-view').hidden = view !== 'paper';
  $('portfolio-backtest-view').hidden = view !== 'portfolio';
  $('portfolio-optimization-view').hidden = view !== 'allocation';
  $('settings-view').hidden = view !== 'settings';
  $('skill-library-view').hidden = view !== 'skills';
  $('tracking-view').hidden = view !== 'tracking';
  $('data-sources-view').hidden = view !== 'data-sources';
  $('evolution-view').hidden = view !== 'evolution';
  $('workspace-market').hidden = !['overview','stocks'].includes(view);
  if (view !== 'stocks') { workspaceModules.marketCatalog.enter(null); workspaceModules.candidates.show(null); }
  $('settings-open').setAttribute('aria-pressed', String(view === 'settings'));
  for (const item of document.querySelectorAll('[data-view]')) {
    const current = item.dataset.view === (view === 'detail' ? detailReturn : view);
    item.setAttribute('aria-pressed', String(current));
    if (current) item.setAttribute('aria-current', 'page');
    else item.removeAttribute('aria-current');
  }
  workspaceModules.workspaceShell.navigate();
  if (prior !== view) window.scrollTo(0, 0);
  if (view === 'overview') {
    workspaceModules.marketOverview.refresh();
    workspaceModules.observatory?.refresh();
    workspaceModules.stationBrief.enter();
    if (prior !== view) refreshOverviewLedger();
    loadScene();
    if (focus) $('overview-title').focus();
  } else if (view === 'briefs') {
    workspaceModules.stationBrief.enter();
    if (briefId) workspaceModules.stationBrief.openSaved(String(briefId));
    if (focus) $('station-brief-title').focus();
  } else if (view === 'detail') {
    workspaceModules.stockDetail.show(symbol ?? workspaceModules.stockDetail.current());
    workspaceModules.marketCatalog.detail(symbol ?? workspaceModules.stockDetail.current());
    if (prior !== view) workspaceModules.paper.refresh({quiet: true});
    if (focus) $('detail-title').focus();
  } else if (view === 'stocks') {
    renderPool();
    requestRecommendations();
    if (focus) $('pool-title').focus();
  } else if (view === 'research') {
    workspaceModules.researchSpace.refresh(runId);
    if (focus) $('research-space-title').focus();
  } else if (view === 'mind') {
    ensureLazyView('mind').then((mindMap) => mindMap.refresh(nodeId, fallbackNode)).catch(() => {});
    if (focus && !nodeId) $('mind-title').focus();
  } else if (view === 'paper') {
    workspaceModules.paper.refresh();
    workspaceModules.paperStrategies.refresh();
    if (fillId) workspaceModules.paper.showLinkedFill(fillId);
    else {
      workspaceModules.paper.clearLinkedFill();
      if (focus) $('paper-title').focus();
    }
  } else if (view === 'portfolio') {
    ensureLazyView('portfolio').then((portfolioBacktest) => {
      portfolioBacktest.refresh();
      if (focus) $('portfolio-title').focus();
    }).catch(() => {});
  } else if (view === 'allocation') {
    ensureLazyView('portfolio-optimization').then((portfolioOptimization) => {
      portfolioOptimization.refresh();
      if (focus) $('po-title').focus();
    }).catch(() => {});
  } else if (view === 'settings') {
    workspaceModules.modelSettings.refresh();
    workspaceModules.agentWorkbench.loadEditor();
    if (focus) $('settings-page-title').focus();
  } else if (view === 'tracking') {
    $('tracking-panel').open = true;
    workspaceModules.tracking.refresh();
    if (focus) $('tracking-page-title').focus();
  } else if (view === 'data-sources') {
    ensureLazyView('data-sources').then((dataSources) => {
      dataSources.refresh();
      if (focus) $('data-sources-title').focus();
    }).catch(() => {});
  } else if (view === 'evolution') {
    ensureLazyView('evolution').then((evolution) => {
      evolution.refresh();
      if (focus) $('evolution-title').focus();
    }).catch(() => {});
  } else if (view === 'skills') {
    workspaceModules.agentWorkbench.refreshSkills();
    if (focus) $('skill-library-title').focus();
  }
  scene?.pause(view !== 'overview' || workspace.paused || motionPreference.matches);
  doSubscribe();
}

// Lazy workspace modules are imported on first navigation and cached; a failed
// load shows a retryable banner instead of a dead view.
const lazyLoaders = {
  mind: () => import('./mind-map.js').then(({createMindMap}) => createMindMap(workspaceModules.mindDeps)),
  portfolio: () => import('./portfolio-backtest.js').then(({createPortfolioBacktest}) => createPortfolioBacktest(workspaceModules.portfolioDeps)),
  'portfolio-optimization': () => import('./portfolio-optimization.js').then(({createPortfolioOptimization}) => createPortfolioOptimization({account})),
  evolution: () => import('./evolution.js').then(({createEvolution}) => createEvolution(workspaceModules.evolutionDeps)),
  'data-sources': () => import('./data-sources.js').then(({createDataSources}) => createDataSources({})),
};
const lazyInstances = new Map();
const lazyInFlight = new Map();
const lazyHostIds = {mind: 'mind-view', portfolio: 'portfolio-backtest-view',
  'portfolio-optimization': 'portfolio-optimization-view', evolution: 'evolution-view', 'data-sources': 'data-sources-view'};

export function ensureLazyView(view) {
  if (lazyInstances.has(view)) return lazyInstances.get(view);
  if (lazyInFlight.has(view)) return lazyInFlight.get(view);
  const fail = () => {
    lazyInFlight.delete(view);
    showLazyError(view);
    throw new Error('workspace module failed to load');
  };
  let loaderResult;
  try { loaderResult = lazyLoaders[view](); } catch { fail(); return lazyInFlight.get(view); }
  const promise = Promise.resolve(loaderResult).then((instance) => {
    lazyInFlight.delete(view);
    lazyInstances.set(view, promise);
    $(lazyHostIds[view])?.querySelector('.lazy-error-banner')?.remove();
    workspaceModules[view === 'mind' ? 'mindMap' : view === 'portfolio' ? 'portfolioBacktest' : view === 'portfolio-optimization' ? 'portfolioOptimization' : view === 'evolution' ? 'evolution' : 'dataSources'] = instance;
    return instance;
  }).catch(fail);
  lazyInFlight.set(view, promise);
  return promise;
}

function showLazyError(view) {
  const host = $(lazyHostIds[view]);
  if (!host || host.querySelector('.lazy-error-banner')) return;
  const banner = el('div', 'lazy-error-banner');
  banner.append(el('p', '', '该工作区模块加载失败。'), button('重试', 'button', 'rotate-ccw', () => {
    ensureLazyView(view).then((instance) => instance.refresh()).catch(() => {});
  }));
  host.prepend(banner);
}

export function refreshLazy(view) {
  return ensureLazyView(view).then((instance) => instance.refresh()).catch(() => {});
}

export function renderWorkspace() {
  renderAccount();
  workspaceModules.accountReference.refresh();
  renderThreads();
  renderScope();
  renderConversation();
  renderLedger();
  workspaceModules.stationBrief.refresh();
  if (activeView === 'overview') { workspaceModules.marketOverview.refresh(); workspaceModules.observatory?.refresh(); }
  else if (activeView === 'detail') workspaceModules.stockDetail.show(workspaceModules.stockDetail.current());
  else if (activeView === 'research') workspaceModules.researchSpace.refresh();
  else if (activeView === 'tracking') workspaceModules.tracking.refresh();
  else if (activeView === 'mind') ensureLazyView('mind').then((mindMap) => mindMap.refresh()).catch(() => {});
  else if (activeView === 'paper') { workspaceModules.paper.refresh(); workspaceModules.paperStrategies.refresh(); }
  else if (activeView === 'portfolio') ensureLazyView('portfolio').then((portfolioBacktest) => portfolioBacktest.refresh()).catch(() => {});
  renderPool();
}

function renderAccount() {
  const select = $('account');
  replaceSelectOptions(select, ...workspace.accounts.map((item) => option(item.id, item.name)));
  select.value = workspace.active;
}

export function selectAccount(id) {
  if (!workspace.accounts.some((item) => item.id === id)) return;
  setComposerAccountId(id);
  switchQuestionContext(() => { workspace.active = id; });
  setChartDraft(null);
  setPageDraft(null);
  workspaceModules.paper.clearLinkedFill();
  mindDraft = undefined;
  researchDetailSymbol = undefined;
  $('scope').value = 'auto';
  selectSkill(null);
  poolSector = 'all';
  persist();
  renderWorkspace();
  if (activeView === 'overview') refreshOverviewLedger();
  else if (activeView !== 'paper') workspaceModules.paper.refresh({quiet: true});
  doSubscribe();
  requestRecommendations();
}

export function renderThreads() {
  const list = $('threads');
  const items = workspace.threads.filter((item) => item.account === workspace.active);
  list.replaceChildren();
  if (!items.length) {
    const li = el('li');
    li.append(empty('暂无研究会话'));
    list.append(li);
  }
  for (const item of items) {
    const li = el('li');
    const entry = button('', 'thread-button', null, () => {
      switchQuestionContext(() => { workspace.activeThreads[workspace.active] = item.id; });
      setChartDraft(null);
      setPageDraft(null);
      mindDraft = undefined;
      researchDetailSymbol = undefined;
      persist();
      $('scope').value = 'auto';
      selectSkill(null);
      renderWorkspace();
      const conversation = $('conversation');
      focusResearch(item.turns.length ? 'conversation' : 'prompt');
      conversation.scrollTop = conversation.scrollHeight;
    }, item.title);
    entry.append(icon('file-text'), el('span', '', item.title));
    if (item === thread()) entry.setAttribute('aria-current', 'true');
    li.append(entry);
    list.append(li);
  }
  renderIcons();
}

export function setPool(view, sector = 'all') {
  if (view !== poolView || sector !== 'all') poolSector = sector;
  poolView = view;
  for (const item of document.querySelectorAll('[data-pool]')) item.setAttribute('aria-pressed', String(item.dataset.pool === view));
  renderPool();
  doSubscribe();
  requestRecommendations();
}

export const poolCandidates = poolCandidatesImpl;
export const rankKey = rankKeyImpl;
export const renderPool = renderPoolImpl;
export const localPoolData = localPoolDataImpl;
export const requestRecommendations = doRequestRecommendations;
export const refreshOverviewLedger = refreshOverviewLedgerImpl;

export function resolveStock(value) {
  const name = value.trim().toLowerCase();
  const local = account().stocks.find((item) => item.name?.toLowerCase() === name);
  if (local) return local.symbol;
  for (const [symbol, label] of indexNames) if (label === value.trim()) return symbol;
  for (const entries of Object.values(catalog)) {
    const match = entries.find((item) => item.name.toLowerCase() === name || item.name_en?.toLowerCase() === name);
    if (match) return match.symbol;
  }
  return normalizeTicker(value);
}

export function openStockForm(stock = null) {
  stockBeingEdited = stock;
  const form = $('stock-form');
  form.reset();
  $('stock-error').textContent = '';
  $('stock-title').textContent = stock ? '调整自选股板块' : '添加自选';
  const tickerField = $('ticker-field');
  const ticker = form.elements.symbol;
  tickerField.hidden = Boolean(stock);
  ticker.required = !stock;
  ticker.disabled = Boolean(stock);
  const selector = $('stock-sector');
  const labels = watchSectorLabels(account().stocks);
  replaceSelectOptions(selector, option('', '未分类'), ...Object.entries(labels).map(([key, label]) => option(key, label)));
  selector.value = stock?.sector ?? (Object.hasOwn(labels, poolSector) ? poolSector : '');
  $('stock-dialog').showModal();
  if (stock) selector.focus();
}

async function syncWatch(owner, stock, method) {
  if (!identity) return true;
  const alerts = [$('stock-error'), $('pool-alert'), $('detail-alert')];
  try {
    await identityRequest('accounts/' + owner.id + '/watch/' + encodeURIComponent(stock.symbol),
      method, method === 'DELETE' ? {} : {name: stock.name, sector: stock.sector});
    for (const alert of alerts) alert.textContent = '';
    return true;
  } catch (error) {
    // The failure stays in the area the operation came from, naming a retry path.
    const message = '未能保存到账户：' + error.message + '。恢复连接后可重试。';
    if ($('stock-dialog').open) $('stock-error').textContent = message;
    else if (activeView === 'detail') $('detail-alert').textContent = message;
    else $('pool-alert').textContent = message;
    notify(error.message);
    return false;
  }
}

export async function addStock(stock) {
  const owner = account();
  const stocks = owner.stocks;
  if (stocks.some((item) => item.symbol === stock.symbol)) return false;
  if (stocks.length >= watchlistLimit) {
    notify('每个账户最多保存 ' + watchlistLimit + ' 只自选股。');
    return false;
  }
  if (!await syncWatch(owner, stock, 'PUT')) return false;
  if (!stocks.some(item => item.symbol === stock.symbol)) stocks.push(stock);
  if (!persist() && !identity) {
    stocks.pop();
    return false;
  }
  renderScope();
  updateMarket();
  renderPool();
  workspaceModules.stationBrief.syncScope();
  doSubscribe();
  notify('已加入自选 · ' + preferredName(stock.symbol));
  return true;
}

export async function saveStock(event) {
  event.preventDefault();
  const {symbol, sector} = event.currentTarget.elements;
  if (stockBeingEdited) {
    const edited = stockBeingEdited;
    const value = sector.value;
    if (!await syncWatch(account(), {...edited, sector: value}, 'PUT')) return;
    edited.sector = value;
    persist();
    renderPool();
    $('stock-dialog').close();
    return;
  }
  const key = resolveStock(symbol.value);
  if (key && !inMarket(key)) { $('stock-error').textContent = '请先选择该证券所属市场。'; return; }
  if (!key || account().stocks.some((item) => item.symbol === key)) {
    $('stock-error').textContent = key ? '该股票已在当前账户的自选列表中。' : '请输入有效股票代码或板块股票名。';
    return;
  }
  if (await addStock({symbol: key, sector: sector.value, name: preferredName(key)})) $('stock-dialog').close();
  else $('stock-error').textContent = '未能保存，请检查账户状态和自选数量。';
}

export async function removeStock(symbol) {
  const owner = account();
  if (!await syncWatch(owner, {symbol}, 'DELETE')) return;
  owner.stocks = owner.stocks.filter((item) => item.symbol !== symbol);
  persist();
  renderScope();
  renderPool();
  workspaceModules.stationBrief.syncScope();
  doSubscribe();
  notify('已移除自选 · ' + displayTicker(symbol));
}

export function openSettings() {
  const fields = $('settings-form').elements;
  fields.interval.value = String(workspace.sources.interval);
  for (const name of Object.keys(channelNames)) fields[name].checked = workspace.sources[name];
  $('settings-dialog').showModal();
}

export function overrideSettings(event) {
  event.preventDefault();
  const fields = event.currentTarget.elements;
  const next = {provider: workspace.sources.provider, interval: Number(fields.interval.value)};
  for (const name of Object.keys(channelNames)) next[name] = fields[name].checked;
  workspace.sources = next;
  workspaceModules.stationBrief.syncScope();
  recommendationCache.clear();
  const saved = persist();
  $('settings-dialog').close();
  doSubscribe();
  if (activeView === 'mind') ensureLazyView('mind').then((mindMap) => mindMap.refresh());
  else renderLedger(ledgerRun);
  renderPool();
  requestRecommendations();
  notify(saved ? '行情数据源设置已保存。' : '设置未能写入本机存储，请检查存储空间后重试。');
}

export function setPaused(paused) {
  workspace.paused = paused;
  const toggle = $('motion-toggle');
  const label = paused ? '开启自选盯盘' : '暂停自选盯盘';
  toggle.title = label;
  toggle.setAttribute('aria-label', label);
  toggle.replaceChildren(icon(paused ? 'play' : 'pause'));
  renderIcons();
  scene?.pause(paused || motionPreference.matches || activeView !== 'overview');
}

export {openAccounts, saveAccount, confirmAccountDelete, removeAccount, bindFeesPanel};

export function syncMarketControls() {
  $('compact-market').value = selectedMarket;
  for (const control of $('index-markets').children) {
    control.setAttribute('aria-pressed', String(control.dataset.market === selectedMarket));
  }
  workspaceModules.workspaceShell.syncSelection();
}

export function switchMarket(code) {
  if (selectedMarket === code) return;
  setMarket(code);
  workspace.market = code;
  persist();
  poolSector = 'all';
  if (!['CN','HK','US'].includes(code) && ['recommended', 'trending'].includes(poolView)) setPool('signals');
  chooseView(activeView === 'detail' ? 'stocks' : activeView);
}

export function showSceneFailure(failed) {
  $('scene-fallback').hidden = !failed;
}

export function updateScene() {
  const stocks = marketRows(account().stocks);
  const covered = stocks.filter(({symbol}) => watchQuotes.has(symbol));
  const label = !workspace.paused && workspace.sources.quotes && connected ? !stocks.length ? '本市场暂无自选'
    : !covered.length ? '等待行情' : covered.some(({symbol}) => !watchQuotes.get(symbol).stale) ? '报价已更新' : '历史快照' : activeChannelLabel();
  const monitoring = !workspace.paused && workspace.sources.quotes && connected && stocks.length > 0;
  const phase = $('phase');
  if (phase.textContent !== label) phase.textContent = label;
  $('scene-provider').textContent = `报价覆盖 ${covered.length}/${stocks.length}`;
  scene?.update(stocks.map(({symbol}) => ({symbol, sign: watchQuotes.has(symbol)
    ? changeSign(watchQuotes.get(symbol)) || 'flat' : 'missing'})), monitoring);
}

export function activeChannelLabel() {
  if (workspace.paused) return '盯盘已暂停';
  if (!workspace.sources.quotes) return '报价已停用';
  if (!account().stocks.length) return '等待添加自选';
  if (!connected) return watchQuotes.size ? '离线缓存' : '等待连接';
  if (!watchQuotes.size) return channelError ? '上游暂不可用' : '等待行情';
  return [...watchQuotes.values()].some((quote) => !quote.stale) ? '报价已更新' : '历史快照';
}

export const subscribe = doSubscribe;