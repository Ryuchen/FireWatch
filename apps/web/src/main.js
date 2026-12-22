import {identity, identityRequest, userWorkspace, workspaceKey, researchHeaders, researchViewer} from './identity.js';
import {mountWorkspaceShell} from './workspace-shell.js';
import {assistantExamples, fetchResearchPortfolios, readReasoningEffort, saveResearchPortfolios, writeReasoningEffort} from './assistant-context.js';
import {mountWorkspaceSearch} from './workspace-search.js';
import {reviewLimit} from './ranked-review.js';
import {inMarket, selectedMarket, setMarket, marketName, marketRows} from './market-scope.js';
import {createCandidateScreen} from './candidate-screen.js';
import {renderIcons} from './icons.js';
import {
  channelNames, displayTicker, evidenceChannels, evidenceUrl, marketFor, markets, normalizeTicker, resolveScope,
  sectorNames, watchlistLimit, watchSectorLabels,
} from './state.js';
import {createResearchSpace} from './research-space.js';
import {slidingSelection} from './research-controls.js';
import {createTracking, trackingStatus} from './tracking.js';
import {createPlanEditor, defaultPlan, screeningDraft, screeningId} from './research-plan.js';
import {createMindMap} from './mind-map.js';
import {researchSymbols, runNode, stockNode} from './mind-state.js';
import {createPaper, removeAccountData} from './paper.js';
import {reportSource} from './report-format.js';
import {createModelSettings} from './model-settings.js';
import {createDataSources, providerLabel} from './data-sources.js';
import {createEvolution} from './evolution.js';
import {createAgentWorkbench} from './agent-workbench.js';
import {createMarketOverview, createStockDetail} from './market-workspace.js';
import {removeChartAnnotations} from './chart-annotations.js';
import {chanLayerNames} from './chart-chan.js';
import {createStationBrief} from './station-brief.js';
import {createPortfolioBacktest} from './portfolio-backtest.js';
import {createPortfolioOptimization} from './portfolio-optimization.js';
import {createPaperStrategy} from './paper-strategy.js';
import {createAccountReference} from './account-reference.js';
import {setupReportLibrary} from './institutional-reports.js';
import {createMarketCatalog} from './market-catalog.js';
import {indexNames} from './market-state.js';
import {researchRuns, runTime} from './research-state.js';
import {enhanceSelectTriggers, replaceSelectOptions} from './select-control.js';
import { $, el, icon, button, option, empty } from './dom.js';
import { priceText, changeText, changeSign, quoteTime } from './quote-format.js';

enhanceSelectTriggers();

const workspace = userWorkspace();
setMarket(workspace.market);
const quotes = new Map();
const watchQuotes = new Map();
let watchOwner;
const catalog = {};
const skills = new Map();
const marketNodes = new Map();
const recommendationCache = new Map();
const motionPreference = matchMedia('(prefers-reduced-motion: reduce)');
const account = () => workspace.accounts.find((item) => item.id === workspace.active);
const accountReference = createAccountReference({account, request: identityRequest});
const thread = () => workspace.threads.find((item) => item.id === workspace.activeThreads[workspace.active]);
const lastRun = () => thread()?.turns.findLast((turn) => turn.role === 'assistant');
let activeView = location.hash === '#station-briefs' ? 'briefs' : 'overview';
let detailReturn = 'overview';
let poolView = 'signals';
const catalogPool = () => poolView === 'catalog' || poolView === 'portfolio';
let poolResearchScope;
let poolSector = 'all';
let selectedSkill = null;
let researchDetailSymbol;
let chartDraft;
let pageDraft;
let suggestedQuestion = '', activeAgent, activeRoute;
const questionDrafts = new Map();
let mindDraft;
let activeResearch;
let ledgerRun;
let tickSocket;
let tickRetry;
let retries = 0;
let connected = false;
let channelError = false;
let scene;
let sceneLoad;
let noticeTimer;
let stockBeingEdited;
let selectedForRemoval;
let marketKey;
let paperScopeKey;

const workspaceShell = mountWorkspaceShell();
mountWorkspaceSearch({
  *stocks(includeCatalog) {
    yield* account().stocks;
    if (includeCatalog) {
      for (const [symbol, name] of indexNames) yield {symbol, name};
      for (const rows of Object.values(catalog)) yield* rows;
    }
  },
  resolveStock, openStock: openStockDetail, openView: view => chooseView(view, {focus: true}), openResearch: focusResearch,
});

function uuid() {
  return crypto.randomUUID();
}

function persist() {
  try {
    localStorage.setItem(workspaceKey(), JSON.stringify(workspace));
    $('storage-alert').hidden = true;
    return true;
  } catch {
    // A persistence failure stays visible next to the workspace, not only in a toast.
    $('storage-alert').hidden = false;
    return false;
  }
}

function notify(message) {
  const notice = $('notice');
  notice.hidden = false;
  notice.textContent = message;
  clearTimeout(noticeTimer);
  noticeTimer = setTimeout(() => { notice.hidden = true; }, 4500);
}

// 账户面板里的就地展开区：不是第二个模态框，收起后焦点回到触发按钮。
function openPanel(panelId, triggerId) {
  const panel = $(panelId);
  panel.hidden = false;
  $(triggerId).setAttribute('aria-expanded', 'true');
  panel.querySelector('input')?.focus();
}

function closePanel(panelId, triggerId) {
  const panel = $(panelId);
  panel.hidden = true;
  $(triggerId).setAttribute('aria-expanded', 'false');
  $(triggerId).focus();
}

function preferredName(symbol) {
  return quotes.get(symbol)?.name
    || Object.values(catalog).flat().find((item) => item.symbol === symbol)?.name
    || account().stocks.find((item) => item.symbol === symbol)?.name
    || displayTicker(symbol);
}

function wsUrl(path) {
  const url = new URL(path, location.href);
  url.protocol = url.protocol === 'https:' ? 'wss:' : 'ws:';
  return url;
}

function showResearchPane(name) {
  const chat = $('chat-pane'), showChat = name === 'chat';
  chat.hidden = !showChat;
  $('evidence-pane').hidden = showChat;
  $('research-dock').dataset.pane = name;
  for (const control of document.querySelectorAll('[data-dock-pane]')) {
    control.setAttribute('aria-pressed', String(control.dataset.dockPane === name));
  }
}

function focusResearch(target = 'prompt') {
  workspaceShell.openResearch();
  void pullAssistantPortfolios(account());
  if ($('thread-list').matches(':popover-open')) $('thread-list').hidePopover();
  showResearchPane('chat');
  $(target).focus({preventScroll: true});
}

function revealEvidence() {
  workspaceShell.openResearch();
  showResearchPane('evidence');
  $('ledger-title').focus({preventScroll: true});
}

// 模型不可用时把用户带到设置页的「大模型 API」区块，而不是用本地规则代答。
function openModelSettings() {
  chooseView('settings', {focus: true});
  showSettingsSection('model-settings-title');
}

function showSettingsSection(heading, focus = true) {
  for (const control of document.querySelectorAll('[data-settings-jump]')) {
    const active = control.dataset.settingsJump === heading;
    control.setAttribute('aria-pressed', String(active));
    $(control.getAttribute('aria-controls')).hidden = !active;
  }
  if (focus) $(heading).focus();
}

function chooseView(view, {runId, nodeId, fallbackNode, symbol, fillId, briefId, focus = false} = {}) {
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
  if (prior === 'detail' && view !== 'detail') stockDetail.leave();
  if (prior === 'paper' && view !== 'paper') paper.clearLinkedFill();
  if (prior === 'evolution' && view !== 'evolution') evolution.leave();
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
  if (view !== 'stocks') { marketCatalog.enter(null); candidates.show(null); }
  $('settings-open').setAttribute('aria-pressed', String(view === 'settings'));
  for (const item of document.querySelectorAll('[data-view]')) {
    const current = item.dataset.view === (view === 'detail' ? detailReturn : view);
    item.setAttribute('aria-pressed', String(current));
    if (current) item.setAttribute('aria-current', 'page');
    else item.removeAttribute('aria-current');
  }
  workspaceShell.navigate();
  if (prior !== view) window.scrollTo(0, 0);
  if (view === 'overview') {
    marketOverview.refresh();
    stationBrief.enter();
    if (prior !== view) refreshOverviewLedger();
    loadScene();
    if (focus) $('overview-title').focus();
  } else if (view === 'briefs') {
    stationBrief.enter();
    if (briefId) stationBrief.openSaved(String(briefId));
    if (focus) $('station-brief-title').focus();
  } else if (view === 'detail') {
    stockDetail.show(symbol ?? stockDetail.current());
    marketCatalog.detail(symbol ?? stockDetail.current());
    if (prior !== view) paper.refresh({quiet: true});
    if (focus) $('detail-title').focus();
  } else if (view === 'stocks') {
    renderPool();
    requestRecommendations();
    if (focus) $('pool-title').focus();
  } else if (view === 'research') {
    researchSpace.refresh(runId);
    if (focus) $('research-space-title').focus();
  } else if (view === 'mind') {
    mindMap.refresh(nodeId, fallbackNode);
    if (focus && !nodeId) $('mind-title').focus();
  } else if (view === 'paper') {
    paper.refresh();
    paperStrategies.refresh();
    if (fillId) paper.showLinkedFill(fillId);
    else {
      paper.clearLinkedFill();
      if (focus) $('paper-title').focus();
    }
  } else if (view === 'portfolio') {
    portfolioBacktest.refresh();
    if (focus) $('portfolio-title').focus();
  } else if (view === 'allocation') {
    portfolioOptimization.refresh();
    if (focus) $('po-title').focus();
  } else if (view === 'settings') {
    modelSettings.refresh();
    agentWorkbench.loadEditor();
    if (focus) $('settings-page-title').focus();
  } else if (view === 'tracking') {
    $('tracking-panel').open = true;
    tracking.refresh();
    if (focus) $('tracking-page-title').focus();
  } else if (view === 'data-sources') {
    dataSources.refresh();
    if (focus) $('data-sources-title').focus();
  } else if (view === 'evolution') {
    evolution.refresh();
    if (focus) $('evolution-title').focus();
  } else if (view === 'skills') {
    agentWorkbench.refreshSkills();
    if (focus) $('skill-library-title').focus();
  }
  scene?.pause(view !== 'overview' || workspace.paused || motionPreference.matches);
  subscribe();
}

function openStockDetail(symbol) {
  if (activeView !== 'detail') detailReturn = activeView;
  chooseView('detail', {symbol, focus: true});
}

function setChartDraft(context) {
  chartDraft = context;
  $('chart-context-draft').hidden = !context;
  $('chart-context-details').open = false;
  if (!context) return;
  const periods = {day: '日 K', week: '周 K', month: '月 K', m15: '15 分钟', m30: '30 分钟', m60: '60 分钟'};
  const counts = Object.entries(context.layers).map(([key, layer]) => chanLayerNames[key] + ' ' + layer.count).join(' · ');
  $('chart-context-summary').textContent = [displayTicker(context.symbol), periods[context.period],
    context.adjustment === 'qfq' ? '前复权' : '不复权', `${context.start.slice(0, 16)} — ${context.end.slice(0, 16)}`, counts].join(' · ');
  const number = new Intl.NumberFormat('zh-CN', {maximumFractionDigits: 4});
  const time = (value) => value.slice(0, 16).replace('T', ' ');
  $('chart-context-items').replaceChildren(...Object.entries(context.layers).flatMap(([key, {items}]) => (
    items.map((item) => {
      const point = ({time: stamp, price}) => `${time(stamp)} ${number.format(price)}`;
      const value = key === 'fractals' ? `${item.kind === 'top' ? '顶' : '底'} · ${point(item)}`
        : key === 'zones' ? `${time(item.start)} → ${time(item.end)} · ${number.format(item.low)}–${number.format(item.high)}`
          : `${point(item.from)} → ${point(item.to)}`;
      return el('li', '', chanLayerNames[key] + ' · ' + value);
    })
  )));
  $('chart-context-items').hidden = !$('chart-context-items').children.length;
}

function setPageDraft(context, scopeKey, sourceNode) {
  pageDraft = context ? {context, scopeKey, sourceNode} : null;
  $('page-context-draft').hidden = !context;
  $('page-context-details').open = false;
  if (!context) return;
  $('page-context-title').textContent = context.title;
  $('page-context-details').querySelector('summary').title = context.title;
  $('page-context-scope').textContent = context.symbols.length ? context.symbols.map(displayTicker).join(' · ') : '仅附带材料';
  $('page-context-text').textContent = [context.text, ...(context.rows || []).map((row, i) =>
    (i + 1) + '. ' + displayTicker(row.symbol) + ' · ' + row.summary)].filter(Boolean).join('\n');
  $('page-context-text').hidden = !context.text && !context.rows?.length;
}

function suggestQuestion(question) {
  const field = $('prompt');
  if (!field.value.trim() || field.value.trim() === suggestedQuestion) {
    field.value = question;
    suggestedQuestion = question;
  }
}

// Returning to another chat or account should also return to its own question.
function switchQuestionContext(change) {
  const key = () => JSON.stringify([workspace.active, thread()?.id ?? null]);
  const field = $('prompt');
  if (field.value) questionDrafts.set(key(), {text: field.value, suggestedQuestion});
  else questionDrafts.delete(key());
  change();
  const draft = questionDrafts.get(key());
  field.value = draft?.text ?? '';
  suggestedQuestion = draft?.suggestedQuestion ?? '';
}

function preparePageDraft({kind, title, text = '', rows, symbols = rows?.map(row => row.symbol), question, scopeKey = 'auto', prepare, sourceNode, briefId}) {
  const scope = [...new Set(symbols.filter((symbol) => typeof symbol === 'string').map(normalizeTicker).filter(Boolean))].slice(0, rows ? reviewLimit : 6);
  const material = text.trim().slice(0, 3000);
  if (!scope.length && !(['report', 'mind'].includes(kind) && material)) return;
  setChartDraft(null);
  setPageDraft(null);
  if (!thread() || thread().turns.length) newThread();
  mindDraft = undefined;
  researchDetailSymbol = undefined;
  selectSkill(null);
  prepare?.();
  renderScope();
  $('scope').value = scopeKey;
  setPageDraft({kind, title: title.trim().slice(0, 120), text: material, symbols: scope, ...(rows ? {rows} : {})}, scopeKey, sourceNode);
  if (briefId) pageDraft.briefId = briefId;
  suggestQuestion(question);
  refreshScreeningTools();
  updateScope();
  focusResearch();
}

function researchStock(symbol, context) {
  if (!context) {
    preparePageDraft({kind: 'stock', title: preferredName(symbol) || displayTicker(symbol), symbols: [symbol],
      question: `分析 ${displayTicker(symbol)} 的行情、量价与需要复核的条件。`, scopeKey: 'stock:' + symbol,
      prepare() { researchDetailSymbol = symbol; }});
    return;
  }
  setChartDraft(null);
  setPageDraft(null);
  if (!thread() || thread().turns.length) newThread();
  mindDraft = undefined;
  researchDetailSymbol = symbol;
  selectSkill(null);
  renderScope();
  $('scope').value = 'stock:' + symbol;
  suggestQuestion(`复核 ${displayTicker(symbol)} 的缠论识别结果，解释当前结构与待验证条件。`);
  setChartDraft(context);
  updateScope();
  refreshScreeningTools();
  focusResearch();
}

function renderAccount() {
  const select = $('account');
  replaceSelectOptions(select, ...workspace.accounts.map((item) => option(item.id, item.name)));
  select.value = workspace.active;
}

function selectAccount(id) {
  if (!workspace.accounts.some((item) => item.id === id)) return;
  composerAccountId = id;
  switchQuestionContext(() => { workspace.active = id; });
  setChartDraft(null);
  setPageDraft(null);
  paper.clearLinkedFill();
  mindDraft = undefined;
  researchDetailSymbol = undefined;
  $('scope').value = 'auto';
  selectSkill(null);
  poolSector = 'all';
  persist();
  renderWorkspace();
  if (activeView === 'overview') refreshOverviewLedger();
  else if (activeView !== 'paper') paper.refresh({quiet: true});
  subscribe();
  requestRecommendations();
}

function formatThread(name) {
  return name.replace(/\s+/g, ' ').slice(0, 48);
}

function newThread() {
  setChartDraft(null);
  setPageDraft(null);
  const next = {id: uuid(), account: workspace.active, title: '新研究', turns: [], symbols: []};
  workspace.threads.unshift(next);
  workspace.activeThreads[workspace.active] = next.id;
  mindDraft = undefined;
  researchDetailSymbol = undefined;
  persist();
  $('scope').value = 'auto';
  renderThreads();
  renderConversation({follow: true});
  renderLedger(null);
  return next;
}

function renderThreads() {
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

let composerAccountId = '';
const portfolioPullAt = new Map();
const portfolioPushTimers = new Map();

function scopeAccount() {
  return workspace.accounts.find(item => item.id === composerAccountId) || account();
}

function schedulePortfolioPush(acct) {
  if (!acct?.id || !Array.isArray(acct.portfolios)) return;
  clearTimeout(portfolioPushTimers.get(acct.id));
  portfolioPushTimers.set(acct.id, setTimeout(() => {
    saveResearchPortfolios(acct.id, acct.portfolios).catch(() => {});
  }, 400));
}

function persistCatalog() {
  const ok = persist();
  if (ok) schedulePortfolioPush(account());
  return ok;
}

async function pullAssistantPortfolios(acct = scopeAccount()) {
  if (!acct?.id) return;
  const last = portfolioPullAt.get(acct.id) ?? 0;
  if (Date.now() - last < 4000) return;
  portfolioPullAt.set(acct.id, Date.now());
  try {
    const remote = await fetchResearchPortfolios(acct.id);
    if (remote.length) {
      const normalized = remote.filter(group => group && typeof group.id === 'string' && typeof group.name === 'string' && Array.isArray(group.stocks))
        .map(group => ({...group, stocks: group.stocks.map(stock => ({...stock, sector: stock.sector ?? ''}))}));
      acct.portfolios = normalized;
      persist();
      if (scopeAccount().id === acct.id) renderScope();
    } else if (acct.portfolios?.length) {
      await saveResearchPortfolios(acct.id, acct.portfolios);
    }
  } catch { /* Keep local groups when sync endpoint is unreachable. */ }
}

function renderAssistantAccountOptions() {
  const accountSelect = $('assistant-account');
  replaceSelectOptions(accountSelect, ...workspace.accounts.map(item =>
    option(item.id, item.broker ? `${item.name} · ${item.broker}` : item.name)));
  accountSelect.value = scopeAccount().id;
  accountSelect.title = '选择研究使用的证券账户自选与组合';

  const userSelect = $('assistant-user');
  replaceSelectOptions(userSelect,
    option('current', identity ? `${identity.username} · 当前` : '本机工作区 · 访客'),
    option('switch-user', identity ? '切换 / 登录其他用户…' : '登录用户账户…'));
  userSelect.value = 'current';
}

function renderScope() {
  renderAssistantAccountOptions();
  const ctx = scopeAccount();
  const select = $('scope');
  const prior = select.value;
  const watchScopes = el('optgroup');
  watchScopes.label = '自选股板块';
  watchScopes.append(option('watch-sector:', '自选 · 未分类'),
    ...Object.entries(watchSectorLabels(ctx.stocks)).map(([id, label]) => option('watch-sector:' + id, '自选 · ' + label)));
  const groups = (ctx.portfolios ?? []).filter(group => group.stocks.length);
  const groupOptions = el('optgroup');
  groupOptions.label = '自建组合';
  groupOptions.append(...groups.map(group => option('portfolio:' + group.id, `${group.name}（${group.stocks.length} 只）`)));
  const stockOptions = el('optgroup');
  stockOptions.label = '单只股票';
  stockOptions.append(...ctx.stocks.map(stock => option('stock:' + stock.symbol, `${preferredName(stock.symbol) || stock.name} · ${displayTicker(stock.symbol)}`)));
  if (researchDetailSymbol && !ctx.stocks.some(({symbol}) => symbol === researchDetailSymbol)) {
    stockOptions.append(option('stock:' + researchDetailSymbol, preferredName(researchDetailSymbol) + ' · ' + displayTicker(researchDetailSymbol)));
  }
  replaceSelectOptions(select,
    option('auto', thread()?.symbols?.length ? '沿用会话范围' : '会话默认范围'),
    ...(mindDraft ? [option('mind', '脑图 · ' + mindDraft.title)] : []),
    option('account', ctx.name + ' · 自选池'),
    ...(poolResearchScope?.owner === ctx.id ? [option('pool-sample', poolResearchScope.title)] : []),
    ...(paper.symbols().length && ctx.id === account().id ? [option('paper', '模拟持仓标的')] : []),
    ...(groupOptions.children.length ? [groupOptions] : []),
    ...(stockOptions.children.length ? [stockOptions] : []),
    watchScopes,
    ...Object.entries(sectorNames).map(([id, label]) => option('sector:' + id, label + '板块样本')),
  );
  if ([...select.options].some((item) => item.value === prior)) select.value = prior;
  updateScope();
}

function composerScope(value) {
  if (value === 'pool-sample' && poolResearchScope?.owner === scopeAccount().id) return {symbols: poolResearchScope.symbols};
  if (value === 'mind' && mindDraft) return mindDraft.scope;
  if (value === 'paper' && scopeAccount().id === account().id) return {symbols: paper.symbols()};
  return resolveScope(value, scopeAccount(), thread(), catalog);
}
function updateScope() {
  const attached = !$('screening-dataset-control').hidden && $('screening-dataset').files.length > 0;
  const selection = composerScope($('scope').value);
  if (chartDraft && $('scope').value !== 'stock:' + chartDraft.symbol) setChartDraft(null);
  if (pageDraft && $('scope').value !== pageDraft.scopeKey) setPageDraft(null);
  const maxSymbols = skills.get(selectedSkill)?.max_symbols ?? 6;
  const label = selection.sector ? sectorNames[selection.sector] + '板块'
    : selection.symbols.length === 1 ? displayTicker(selection.symbols[0])
    : selection.symbols.length ? Math.min(selection.symbols.length, maxSymbols) + ' 只标的 / 次' : '可输入股票代码';
  $('scope').disabled = attached || Boolean(pageDraft);
  $('scope').closest('label').hidden = $('scope').disabled;
  const scopeSummary = $('scope-summary');
  scopeSummary.classList.remove('sr-only');
  $('dataset-clear').hidden = !attached;
  scopeSummary.textContent = attached ? '文件与问题定范围' : pageDraft ? '已带入研究范围' : label;
  $('scope').title = $('scope').selectedOptions[0]?.textContent ?? '';
  updateMarket();
}

function refreshScreeningTools() {
  $('send').disabled = Boolean(activeResearch) || !$('prompt').value.trim();
  const usesScreening = screeningDraft($('prompt').value, selectedSkill, skills);
  const control = $('screening-dataset-control');
  const changed = control.hidden !== !usesScreening;
  control.hidden = !usesScreening;
  $('screening-templates').hidden = !skills.get(screeningId)?.workflows?.length;
  if (changed) updateScope();
  planEditor.refresh();
}

function selectSkill(id) {
  const skill = skills.get(id);
  if (skill) { setChartDraft(null); setPageDraft(null); }
  const newDraft = !skill || selectedSkill !== skill.id;
  selectedSkill = skill?.id ?? null;
  $('skill-label').textContent = skill?.name ?? '研究技能';
  $('active-skill-name').textContent = skill?.name ?? '';
  $('active-skill-name').title = skill?.name ?? '';
  $('active-skill-name').hidden = !skill;
  $('skills-open').dataset.selected = String(Boolean(skill));
  if (!skill?.accepts_dataset) {
    $('screening-dataset').value = '';
    $('screening-dataset').setCustomValidity('');
  }
  refreshScreeningTools();
  updateScope();
  if (newDraft) planEditor.reset();
  else planEditor.refresh();
}

function openScreeningTemplates(selection = $('scope').value) {
  const workflows = skills.get(screeningId)?.workflows;
  if (!workflows?.length) return;
  const dialog = $('screening-dialog');
  const scope = composerScope(selection);
  const scopeLabel = [...$('scope').options].find((item) => item.value === selection)?.textContent;
  const attached = !$('screening-dataset-control').hidden && $('screening-dataset').files.length;
  $('screening-context').textContent = attached ? `导入文件 · ${$('screening-dataset').files[0].name}`
    : `${scopeLabel ?? '当前自选范围'} · ${scope.symbols.length} 只标的`;
  $('screening-draft-note').textContent = $('prompt').value.trim()
    ? '载入模板会替换当前问题，发送前可编辑。' : '载入一个模板，编辑问题后发送。';
  $('screening-workflows').replaceChildren(...workflows.map((workflow) => {
    const item = el('li');
    const control = button('', 'skill-option', null, () => {
      $('prompt').value = workflow.prompt;
      selectSkill(screeningId);
      $('scope').value = selection;
      updateScope();
      planEditor.reset({...planEditor.value(), depth: workflow.depth});
      dialog.close();
      focusResearch();
    }, workflow.name);
    control.removeAttribute('aria-label');
    const title = el('span', 'skill-option-title');
    title.append(el('strong', '', workflow.name));
    control.append(title, el('span', 'skill-option-summary', workflow.detail),
      el('small', 'skill-option-source', workflow.evidence));
    item.append(control);
    return item;
  }));
  dialog.showModal();
}

function useSkill(skill) {
  selectSkill(skill.id);
  suggestQuestion(skill.prompt);
  focusResearch();
}

function openSkills() {
  const list = $('skill-list');
  list.replaceChildren();
  for (const skill of skills.values()) {
    const card = button('', 'skill-option', null, () => {
      $('skills-dialog').close();
      useSkill(skill);
    }, skill.name);
    card.removeAttribute('aria-label');
    card.dataset.skill = skill.id;
    card.setAttribute('aria-pressed', String(selectedSkill === skill.id));
    const title = el('span', 'skill-option-title');
    title.append(el('strong', '', skill.name), el('code', '', skill.command));
    const source = skill.requires_model ? '开源技能 · 需要大模型'
      : skill.accepts_dataset ? '腾讯财经 · 支持导入研究 JSON' : '需要 ' + skill.required;
    card.append(title, el('span', 'skill-option-summary', skill.summary), el('small', 'skill-option-source', source));
    list.append(card);
  }
  $('skill-clear').disabled = selectedSkill === null;
  $('skills-dialog').showModal();
}

function openMindStock(symbol) {
  setMarket(marketFor(symbol));
  chooseView('mind', {nodeId: stockNode(symbol)});
}

function turnStatus(turn) {
  if (turn.status === 'running') return turn.stage === 'writing' ? '正在整理结论'
    : turn.datasetName ? '正在计算导入数据' : turn.pageContext?.kind === 'ranked' ? '正在核对排名与财报' : '正在读取腾讯财经';
  if (turn.status === 'interrupted') return '研究已中断';
  if (turn.status === 'stopped') return '已停止';
  if (turn.status === 'failed') return turn.error || '研究请求未完成';
  if (turn.status === 'done' && !turn.content) return '没有收到研究正文';
  return '';
}

// Lucian UX/UI Prompt #453/#454 · MIT © 2026 Seokwoooo · https://lucianlabs.dev/uxui-prompt/
function researchProgress(turn, status, open) {
  const running = turn.status === 'running';
  const writing = turn.stage === 'writing' || Boolean(turn.content);
  const completed = turn.status === 'done';
  const later = writing || completed;
  const details = el('details', 'research-progress');
  details.open = open;
  details.dataset.phase = running ? 'running' : turn.status;
  const summary = el('summary');
  const label = el('span', 'research-progress-label',
    running ? status : completed ? '研究已完成' : '查看执行进度');
  if (running) label.setAttribute('role', 'status');
  summary.append(el('span', 'research-progress-mark'), label, icon('chevron-down'));
  details.append(summary);
  const steps = el('ol', 'research-progress-steps');
  const material = turn.datasetName ? '读取导入数据' : turn.pageContext?.kind === 'ranked' ? '核对排名与财报' : '读取市场与引用材料';
  const writingLabel = turn.mode === 'model' ? '模型撰写结论' : '整理研究结论';
  const states = [later ? 'done' : running ? 'running' : 'paused',
    completed ? 'done' : later ? (running ? 'running' : 'paused') : 'waiting', completed ? 'done' : 'waiting'];
  [material, writingLabel, '输出研究成果'].forEach((label, index) => {
    const row = el('li', '', label);
    row.dataset.step = states[index];
    const state = {done: '已完成', running: '进行中', waiting: '待处理', paused: '未完成'}[states[index]];
    row.append(el('small', '', state));
    if (states[index] === 'running') row.setAttribute('aria-current', 'step');
    steps.append(row);
  });
  details.append(steps);
  return details;
}

function renderTurn(turn, index, progressOpen) {
  const node = el('article', 'turn');
  node.dataset.turn = turn.id;
  node.dataset.role = turn.role;
  node.setAttribute('aria-label', turn.role === 'assistant' ? '吹哨人回复' : '你的问题');
  const head = el('header');
  head.append(el('strong', '', turn.role === 'assistant' ? '吹哨人' : '你'));
  if (turn.role === 'assistant' && (turn.mode || turn.skill)) {
    const method = turn.skill ? turn.skill.name + (turn.skill.version ? ' · v' + turn.skill.version : '')
      : turn.mode === 'model' ? [turn.agent?.name, turn.model?.id || '模型研究'].filter(Boolean).join(' · ') : '研究';
    head.append(el('span', 'turn-mode', method + (turn.reasoningEffort ? ` · 推理 ${{low: '低', medium: '中', high: '高'}[turn.reasoningEffort] || turn.reasoningEffort}` : '')));
  }
  if (turn.role === 'assistant' && turn.datasetName) head.append(el('span', 'turn-mode', '导入 · ' + turn.datasetName));
  const finished = turn.role === 'assistant' && turn.status === 'done' && turn.content;
  const body = el(finished ? 'div' : 'p', finished ? 'turn-content markdown-content' : 'turn-content', turn.content);
  body.hidden = !turn.content;
  if (finished) import('./markdown-view.js').then(({renderMarkdown}) => {
    if (body.isConnected) return renderMarkdown(body, reportSource(turn), {prefix: `reply-${turn.id}`, headerLevel: 3});
  }).catch(() => {});
  const status = turnStatus(turn);
  node.append(head);
  if (turn.role === 'assistant' && turn.stage) node.append(researchProgress(turn, status, progressOpen));
  node.append(body);
  if (status && turn.status !== 'running') {
    const badge = el('div', 'turn-status', status);
    badge.dataset.error = String(turn.status === 'failed');
    node.append(badge);
  }
  if (turn.role !== 'assistant') return node;
  const controls = el('div', 'turn-tools');
  if (turn.content) {
    const copyBtn = button('', 'turn-icon-btn', 'copy', async () => {
      try {
        await navigator.clipboard.writeText(turn.content);
        copyBtn.dataset.copied = 'true';
        setTimeout(() => { delete copyBtn.dataset.copied; }, 1200);
      } catch { /* clipboard unavailable */ }
    }, '复制回复');
    controls.append(copyBtn);
  }
  if (turn.status === 'done' && turn.content) {
    controls.append(button('', 'turn-icon-btn', 'book-open', () =>
      chooseView('research', {runId: turn.id, focus: true}), '查看研究成果'));
  }
  const more = el('details', 'turn-secondary');
  const moreSummary = el('summary', 'turn-icon-btn');
  moreSummary.append(icon('ellipsis'));
  moreSummary.title = '更多操作';
  moreSummary.setAttribute('aria-label', '更多操作');
  more.append(moreSummary, button('在脑图定位', 'button', 'git-fork', () => chooseView('mind', {nodeId: runNode(turn.id)})));
  if (turn.briefId) more.append(button('查看原计划或复盘', 'button', 'calendar-clock', () => {
    setMarket(turn.market ?? 'CN');
    chooseView('briefs', {briefId: turn.briefId, focus: true});
  }));
  if (turn.records?.length) {
    controls.append(button('', 'turn-icon-btn', 'database', () => {
      renderLedger(turn);
      revealEvidence();
    }, `证据 ${turn.records.length} 条`));
  }
  const pool = turn.resolvedSymbols ?? [...new Set(turn.records?.map((record) => record.symbol))];
  const savedScope = turn.skill?.version && pool.length
    ? {symbols: pool, replay_version: turn.skill.version}
    : null;
  if (!turn.datasetName && ((turn.status === 'done' && savedScope) || ['failed', 'stopped', 'interrupted'].includes(turn.status))) {
    const label = savedScope ? '重跑原股票池' : '重新运行';
    const retry = button('', 'turn-icon-btn', 'rotate-ccw', () => {
      const question = thread()?.turns[index - 1]?.content;
      if (question) {
        startResearch(question, {
          skillId: turn.skill?.id ?? null,
          scope: savedScope ?? turn.requestedScope,
          screeningPlan: turn.artifact?.plan ?? turn.requestedPlan,
          mindParent: turn.mindParent,
          chartContext: turn.chartContext,
          pageContext: turn.pageContext,
          briefId: turn.briefId,
          preserveDraft: true,
        });
        focusResearch('conversation');
      }
    }, savedScope ? '沿用原股票池和技能版本，按当前设置更新证据' : label);
    retry.dataset.replay = '';
    retry.setAttribute('aria-label', label);
    if (turn.status === 'done') more.append(retry);
    else controls.prepend(retry);
  }
  // 模型不可用是这条回复的首要问题，按钮放在折叠区之外，直接可点。
  if (turn.modelUnavailable) {
    controls.prepend(button('', 'turn-icon-btn', 'settings-2', openModelSettings, '配置大模型 API'));
  }
  if (turn.status !== 'running') controls.append(more);
  node.append(controls);
  return node;
}

const conversation = $('conversation');
const transcript = $('conversation-thread');
const latest = $('conversation-latest');
let followingLatest = true;
function syncLatest() {
  if (conversation.clientHeight) latest.hidden = conversation.scrollHeight - conversation.scrollTop - conversation.clientHeight < 48;
}
conversation.addEventListener('scroll', () => {
  if (!conversation.clientHeight) return;
  syncLatest();
  followingLatest = latest.hidden;
}, {passive: true});
function followLatest() {
  followingLatest = true;
  conversation.scrollTop = conversation.scrollHeight;
  syncLatest();
}
latest.addEventListener('click', () => {
  followLatest();
  conversation.focus({preventScroll: true});
});
const transcriptSize = new ResizeObserver(() => {
  if (!conversation.clientHeight) return;
  if (followingLatest) followLatest();
  else syncLatest();
});
transcriptSize.observe(transcript);
transcriptSize.observe(conversation);

function renderConversation({follow = followingLatest, resultId} = {}) {
  const current = thread();
  const container = conversation;
  const priorScroll = container.scrollTop;
  const hasTurns = Boolean(current?.turns.length);
  $('research-dock').toggleAttribute('data-empty', !hasTurns);
  $('thread-title').textContent = hasTurns ? current.title : '';
  $('thread-title').title = $('thread-title').textContent;
  const openProgress = new Set([...transcript.querySelectorAll('.research-progress[open]')]
    .map(item => item.closest('[data-turn]').dataset.turn));
  const progressFocus = document.activeElement.closest('.research-progress summary');
  const focusedTurn = progressFocus?.closest('[data-turn]').dataset.turn;
  transcript.replaceChildren();
  if (hasTurns) current.turns.forEach((turn, index) => {
    const rendered = renderTurn(turn, index, openProgress.has(turn.id));
    transcript.append(rendered);
    if (turn.id === focusedTurn) rendered.querySelector('.research-progress summary')?.focus({preventScroll: true});
  });
  else {
    const state = el('div', 'conversation-empty');
    const head = el('div', 'empty-head');
    const logo = el('img', 'empty-logo');
    logo.src = '/assets/brand/firewatcher.svg';
    logo.alt = '';
    logo.width = 22;
    logo.height = 22;
    head.append(logo, el('span', '', '吹哨人'));
    const examples = el('div', 'conversation-examples');
    for (const question of assistantExamples) {
      const item = el('button', 'conversation-example');
      item.type = 'button';
      item.textContent = question;
      item.dataset.example = question;
      examples.append(item);
    }
    state.append(head, el('p', 'empty-greeting', '想研究什么？可以直接输入股票或问题，也可以试试下面几个方向。'), examples);
    transcript.append(state);
  }
  followingLatest = follow && !resultId;
  container.scrollTop = follow ? container.scrollHeight : priorScroll;
  if (resultId) {
    const result = container.querySelector(`[data-turn="${resultId}"]`);
    if (result) {
      result.dataset.located = 'true';
      const question = result.previousElementSibling;
      const start = question?.dataset.role === 'user' ? question : result;
      container.scrollTop += start.getBoundingClientRect().top - container.getBoundingClientRect().top - 8;
    }
  }
  syncLatest();
  renderIcons();
  updateRunChrome();
}

function updateStream(turn) {
  const parent = $('conversation');
  const node = [...parent.querySelectorAll('.turn')].find((item) => item.dataset.turn === turn.id);
  if (!node) return;
  const body = node.querySelector('.turn-content');
  body.hidden = !turn.content;
  body.classList.toggle('markdown-content', Boolean(turn.content));
  // Stream the answer as Markdown too: a pending renderMarkdown bumps `renders.get(body)`,
  // so an older async pass aborts before it mutates the node.
  void import('./markdown-view.js').then(({renderMarkdown}) => {
    if (body.isConnected) return renderMarkdown(body, turn.content, {prefix: `reply-${turn.id}`, headerLevel: 3});
  }).catch(() => { body.textContent = turn.content; });
}

function updateRunChrome() {
  for (const retry of $('conversation').querySelectorAll('[data-replay]')) {
    retry.disabled = Boolean(activeResearch);
  }
  $('stop').hidden = !activeResearch;
  $('send').disabled = Boolean(activeResearch) || !$('prompt').value.trim();
  const runningHere = activeResearch && activeResearch.thread === thread();
  $('composer').toggleAttribute('data-generating', Boolean(runningHere));
  const stopLabel = activeResearch && !runningHere ? '停止另一会话的研究' : '停止研究';
  $('stop').title = stopLabel;
  $('stop').setAttribute('aria-label', stopLabel);
  const mode = $('run-mode');
  mode.hidden = !runningHere;
  if (runningHere) mode.textContent = '研究中';
  $('composer-model-settings').hidden = Boolean(activeRoute?.model && $('dock-model').value)
    && !$('dock-model-feedback').textContent;
  $('composer-note').textContent = runningHere ? '研究进行中，可随时停止'
    : activeResearch ? '另一会话正在研究' : 'Enter 发送 · Shift + Enter 换行';
  $('composer-note').toggleAttribute('data-running', Boolean(activeResearch));
  updateScene();
}

function activeChannelLabel() {
  if (workspace.paused) return '盯盘已暂停';
  if (!workspace.sources.quotes) return '报价已停用';
  if (!account().stocks.length) return '等待添加自选';
  if (!connected) return watchQuotes.size ? '离线缓存' : '等待连接';
  if (!watchQuotes.size) return channelError ? '上游暂不可用' : '等待行情';
  return [...watchQuotes.values()].some((quote) => !quote.stale) ? '报价已更新' : '历史快照';
}

function updateScene() {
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

function updateMarket() {
  const list = $('market-list');
  const stocks = account().stocks;
  const key = JSON.stringify(stocks.map((stock) => [stock.symbol, stock.name]));
  if (key !== marketKey) {
    marketKey = key;
    marketNodes.clear();
    list.replaceChildren();
    if (!stocks.length) list.append(empty('这个账户暂无自选股。'));
    for (const stock of stocks) {
      const row = button('', 'quote-row', null, () => openStockDetail(stock.symbol), displayTicker(stock.symbol));
      const names = el('span');
      const name = el('strong');
      const meta = el('small');
      names.append(name, meta);
      const rates = el('span', 'quote-numbers');
      const price = el('span');
      const change = el('span', 'change');
      rates.append(price, change);
      row.append(names, rates);
      list.append(row);
      marketNodes.set(stock.symbol, {row, name, meta, price, change});
    }
  }
  for (const [symbol, refs] of marketNodes) {
    const quote = watchQuotes.get(symbol);
    refs.name.textContent = preferredName(symbol);
    const time = quoteTime(quote);
    const code = displayTicker(symbol);
    refs.meta.textContent = time ? code + ' · ' + time + (quote.stale || !connected ? ' 缓存' : '') : code;
    refs.price.textContent = priceText(quote);
    refs.change.textContent = changeText(quote);
    refs.change.dataset.sign = changeSign(quote);
    refs.row.setAttribute('aria-label', `查看 ${refs.name.textContent} ${code}，价格 ${refs.price.textContent}，涨跌 ${refs.change.textContent}`);
  }
  const market = activeChannelLabel();
  $('market-tag').textContent = market;
  $('market-tag').dataset.active = String(market === '报价已更新' || market === '历史快照');
  $('connection').textContent = connected ? '后端已连接' : retries ? '连接中断' : '正在连接';
  $('connection-dot').dataset.active = String(connected);
  updateScene();
}

const evidenceFilters = $('evidence-filters');
const evidenceOptions = [...evidenceFilters.querySelectorAll('button')];
const syncEvidenceIndicator = slidingSelection(evidenceFilters, '[aria-pressed="true"]');
let evidenceKind = 'all';
function setEvidenceFilter(next) {
  evidenceKind = next;
  for (const control of evidenceOptions) control.setAttribute('aria-pressed', String(control.dataset.evidenceFilter === next));
  for (const row of $('ledger').querySelectorAll('[data-evidence-state]')) {
    row.hidden = next !== 'all' && row.dataset.evidenceState !== next;
  }
  syncEvidenceIndicator();
}
for (const control of evidenceOptions) {
  control.addEventListener('click', () => setEvidenceFilter(control.dataset.evidenceFilter));
}
function renderLedger(run = lastRun()) {
  if (run?.id !== ledgerRun?.id) evidenceKind = 'all';
  ledgerRun = run;
  const container = $('ledger');
  container.replaceChildren();
  $('ledger-count').hidden = !run?.records?.length;
  evidenceFilters.hidden = true;
  $('ledger-title').textContent = run?.records?.length ? '研究证据' : '数据来源';
  if (run?.records?.length) {
    const available = run.records.filter((item) => item.status === 'available').length;
    $('ledger-count').textContent = available + '/' + run.records.length + ' 已取得';
    const list = el('div', 'evidence-list');
    for (const record of run.records) {
      const row = el('article', 'evidence-row');
      const label = el('header', 'evidence-heading');
      const channel = evidenceChannels[record.channel] ?? record.channel;
      const title = el('h4', '', record.title || channel);
      const link = evidenceUrl(record.url, record);
      const imported = record.provider === 'dataset';
      if (link) {
        const anchor = el('a');
        anchor.href = link;
        anchor.target = '_blank';
        anchor.rel = 'noopener noreferrer';
        anchor.append(title);
        label.append(anchor);
      } else label.append(title);
      const provider = imported ? '导入文件' : providerLabel(record.provider);
      const host = imported && link ? new URL(link).hostname : '';
      const status = el('span', 'card-chip', record.status === 'available' ? imported ? '文件提供' : record.stale ? '缓存' : '已取得' : '未取得');
      row.dataset.evidenceState = record.status !== 'available' ? 'missing' : record.stale ? 'cached' : 'available';
      status.dataset.tone = record.status !== 'available' || record.stale ? 'warning' : 'done';
      label.append(status);
      const context = el('p', 'card-meta', [displayTicker(record.symbol), channel !== title.textContent && channel, record.context].filter(Boolean).join(' · '));
      const footer = el('footer', 'evidence-meta');
      footer.append(el('span', 'card-meta', [provider, host].filter(Boolean).join(' · ')));
      if (typeof record.date === 'string' && record.date) {
        const time = record.date.includes('T') ? runTime(record.date) : '';
        const stamp = el('span', 'card-meta', time ? `${time} 上海时间` : record.date);
        if (time) stamp.title = record.date;
        footer.append(stamp);
      }
      row.append(label, context, footer);
      list.append(row);
    }
    container.append(list);
    const states = new Set([...list.children].map(row => row.dataset.evidenceState));
    for (const control of evidenceOptions) control.hidden = control.dataset.evidenceFilter !== 'all' && !states.has(control.dataset.evidenceFilter);
    evidenceFilters.hidden = states.size < 2;
    setEvidenceFilter(!evidenceFilters.hidden && states.has(evidenceKind) ? evidenceKind : 'all');
    return;
  }
  const data = el('div', 'ledger-data');
  const row = el('div');
  row.append(el('span', '', '内置报价来源'), el('strong', '', ['tencent', 'sina', 'eastmoney', 'yahoo'].map(providerLabel).join(' · ')));
  data.append(row);
  for (const [key, caption] of Object.entries(channelNames)) {
    const item = el('div');
    item.append(el('span', '', caption), el('small', workspace.sources[key] ? '' : 'disabled', workspace.sources[key] ? '已启用' : '已停用'));
    data.append(item);
  }
  const importer = el('div');
  importer.append(el('span', '', '研究 JSON'), el('strong', '', '本地导入'));
  data.append(importer);
  container.append(data);
}

function renderWorkspace() {
  renderAccount();
  accountReference.refresh();
  renderThreads();
  renderScope();
  renderConversation();
  renderLedger();
  stationBrief.refresh();
  if (activeView === 'overview') marketOverview.refresh();
  else if (activeView === 'detail') stockDetail.show(stockDetail.current());
  else if (activeView === 'research') researchSpace.refresh();
  else if (activeView === 'tracking') tracking.refresh(); else if (activeView === 'mind') mindMap.refresh();
  else if (activeView === 'paper') { paper.refresh(); paperStrategies.refresh(); }
  else if (activeView === 'portfolio') portfolioBacktest.refresh();
  renderPool();
}

function subscribedSymbols() {
  const readPool = activeView === 'stocks' && poolView === 'watch';
  const symbols = [];
  if (activeView === 'overview') {
    // The quote subscription is capped. Mark held and sold-today shares before the watch/catalog samples.
    symbols.push(...paper.symbols().filter(inMarket), ...marketOverview.paperQuoteSymbols());
  }
  if (!workspace.paused || readPool) symbols.push(...account().stocks.map(stock => stock.symbol));
  if (activeView === 'overview') symbols.push(...marketOverview.symbols());
  if (activeView === 'stocks' && poolView === 'signals') symbols.push(...candidates.symbols());
  if (activeView === 'paper') symbols.push(...paper.symbols().filter(inMarket));
  if (activeView === 'stocks' && poolView === 'portfolio') symbols.push(...marketCatalog.symbols());
  if (activeView === 'stocks' && ['recommended', 'trending'].includes(poolView)) {
    symbols.push(...poolCandidates().rows.map(stock => stock.symbol));
  }
  if (activeView === 'detail') symbols.unshift(stockDetail.current());
  if (paper.tradeSymbol()) symbols.unshift(paper.tradeSymbol());
  return new Set([...new Set([...symbols, ...stationBrief.symbols()])].slice(0, 120));
}

function subscribe() {
  const symbols = subscribedSymbols();
  if (watchOwner !== account().id || !workspace.sources.quotes) watchQuotes.clear();
  watchOwner = account().id;
  const watched = new Set(account().stocks.map((stock) => stock.symbol));
  for (const symbol of watchQuotes.keys()) if (!watched.has(symbol)) watchQuotes.delete(symbol);
  for (const symbol of quotes.keys()) {
    if (!workspace.sources.quotes || !symbols.has(symbol)) quotes.delete(symbol);
  }
  if (tickSocket?.readyState === WebSocket.OPEN) {
    tickSocket.send(JSON.stringify({type: 'subscribe', symbols: [...symbols], sources: workspace.sources}));
  }
  updateMarket();
  if (activeView === 'paper' || paper.tradeSymbol()) paper.updateQuotes();
  if (activeView === 'overview') marketOverview.update();
  if (activeView === 'detail') stockDetail.update();
  if (activeView === 'stocks' && poolView === 'portfolio') marketCatalog.updateQuotes();
}

function connectFeeds() {
  const socket = new WebSocket(wsUrl('/ws/ticks'));
  tickSocket = socket;
  socket.addEventListener('open', () => {
    connected = true;
    retries = 0;
    subscribe();
  });
  socket.addEventListener('message', ({data}) => {
    let frame;
    try { frame = JSON.parse(data); } catch { return; }
    if (frame.type !== 'ticks') return;
    if (frame.sectors) {
      Object.assign(catalog, frame.sectors);
      subscribe();
      updateScope();
    }
    channelError = Object.keys(frame.status?.provider_errors ?? {}).length > 0;
    const symbols = subscribedSymbols();
    if (workspace.sources.quotes) {
      const watched = new Set(account().stocks.map((stock) => stock.symbol));
      for (const quote of frame.quotes ?? []) {
        if (!symbols.has(quote.symbol) || !['tencent', 'yahoo'].includes(quote.source)) continue;
        quotes.set(quote.symbol, quote);
        if (!workspace.paused && watched.has(quote.symbol)) watchQuotes.set(quote.symbol, quote);
      }
    }
    updateMarket();
    if (activeView === 'paper' || paper.tradeSymbol()) paper.updateQuotes();
    if (activeView === 'overview') marketOverview.update();
    if (activeView === 'detail') { stockDetail.update(); stockDetail.refreshChart(); }
    if (activeView === 'stocks') renderPool();
    stationBrief.updateSignals();
  });
  socket.addEventListener('close', () => {
    if (tickSocket !== socket) return;
    connected = false;
    channelError = false;
    retries += 1;
    updateMarket();
    stationBrief.updateSignals();
    tickRetry = setTimeout(connectFeeds, Math.min(2 ** retries, 25) * 1000);
  });
}

function startResearch(raw, {skillId = selectedSkill, scope, preserveDraft = false, screeningPlan, mindParent,
  chartContext = preserveDraft ? null : chartDraft, pageContext = preserveDraft ? null : pageDraft?.context,
  briefId = preserveDraft ? null : pageDraft?.briefId} = {}) {
  const question = raw.trim();
  if (!question || activeResearch) return;
  const skill = skills.get(skillId);
  const screening = screeningDraft(question, skillId, skills);
  if ((chartContext || pageContext) && (skill || screening || /^[/\$]/.test(question))) {
    $('composer-alert').textContent = '附带页面材料时，请使用普通问题，或先移除材料。';
    return;
  }
  const plan = screening ? screeningPlan ?? (preserveDraft ? defaultPlan : planEditor.value()) : null;
  const fileInput = $('screening-dataset');
  const file = !preserveDraft && screening ? fileInput.files[0] : null;
  if (file && file.size > 32 * 1024 * 1024) {
    fileInput.setCustomValidity('请选择大小不超过 32 MiB 的 JSON 文件。');
    fileInput.reportValidity();
    return;
  }
  const usesRuntime = !file && (!skill || skill.requires_model);
  if (usesRuntime && !$('dock-model').value && $('dock-model-feedback').textContent) {
    $('composer-model-settings').hidden = false;
    $('composer-model-settings').focus();
    return;
  }
  const expectedRuntime = usesRuntime ? currentResearchRuntime() : null;
  if (usesRuntime && !expectedRuntime) {
    // 模型不可用时在发送处说明原因与下一步，而不是只发一条 toast。
    $('composer-alert').textContent = '研究运行环境尚未读取，正在重新读取；读取完成后即可发送，或到设置页的「大模型 API」配置模型。';
    $('composer-model-settings').hidden = false;
    void refreshResearchRuntime();
    return;
  }
  $('composer-alert').textContent = '';
  const selection = $('scope').value;
  const reasoningEffort = $('reasoning-effort').value;
  const draftOrigin = pageDraft?.sourceNode ?? (selection === 'mind' ? mindDraft?.id : undefined);
  const origin = mindParent ?? (preserveDraft ? undefined : draftOrigin);
  const chosen = chartContext ? {symbols: [chartContext.symbol]} : pageContext ? {symbols: pageContext.symbols} : scope ?? composerScope(selection);
  const current = thread() ?? newThread();
  $('scope').value = selection;
  const history = current.turns.filter((turn) => !turn.datasetName && turn.content && (turn.role === 'user' || turn.status === 'done'))
    .slice(-8).map(({role, content}) => ({role, content: content.slice(0, 600)}));
  const imported = file ? {datasetName: file.name} : {};
  const prompt = {id: uuid(), role: 'user', content: question, ...imported};
  const response = {id: uuid(), market: selectedMarket, role: 'assistant', content: '', status: 'running', stage: 'observing', records: [],
    requestedScope: chosen, ...imported, ...(reasoningEffort ? {reasoningEffort} : {}),
    ...(origin ? {mindParent: origin} : {}),
    ...(briefId ? {briefId} : {}),
    ...(chartContext ? {chartContext} : {}),
    ...(pageContext ? {pageContext} : {}),
    ...(plan ? {requestedPlan: plan} : {}),
    ...(skill ? {skill: {id: skill.id, name: skill.name, version: skill.version}} : {})};
  if (!current.turns.length) current.title = formatThread(question);
  current.turns.push(prompt, response);
  if (!preserveDraft) {
    setChartDraft(null);
    setPageDraft(null);
    $('prompt').value = '';
    suggestedQuestion = '';
    refreshScreeningTools();
    if (pageContext) updateScope();
    planEditor.reset();
  }
  const socket = file ? null : new WebSocket(wsUrl('/ws/chat'));
  const controller = file ? new AbortController() : null;
  const run = {close: () => { controller?.abort(); socket?.close(); },
    response, thread: current, timer: null, animation: 0};
  activeResearch = run;
  persist();
  if (activeView === 'mind') mindMap.refresh();
  renderThreads();
  showResearchPane('chat');
  renderConversation({follow: true});
  renderLedger(response);

  function timeout() {
    clearTimeout(run.timer);
    run.timer = setTimeout(() => finishResearch(run, 'failed', '研究超时，可重新运行。'), 75000);
  }

  timeout();
  if (file) {
    (async () => {
      const dataset = await file.text();
      const body = new Blob(['{"question":', JSON.stringify(question), ',"plan":', JSON.stringify(plan), ',"dataset":', dataset, '}'],
        {type: 'application/json'});
      const result = await fetch('/api/research/screening', {method: 'POST', body, signal: controller.signal});
      const data = await result.json();
      if (run !== activeResearch) return;
      if (!result.ok) throw new Error(typeof data.detail === 'string' ? data.detail : '研究文件处理失败。');
      response.content = data.report;
      response.reportCitations = data.report_citations;
      response.scope = data.scope;
      response.records = data.records;
      response.artifact = data.artifact;
      response.skill = data.skill;
      response.mode = 'skill';
      if (fileInput.files[0] === file) {
        fileInput.value = '';
        updateScope();
      }
      finishResearch(run, 'done');
    })().catch((error) => {
      if (run !== activeResearch) return;
      if (thread() === current && !$('prompt').value) {
        $('prompt').value = question;
        refreshScreeningTools();
        if (plan) planEditor.reset(plan);
      }
      const message = error instanceof TypeError || error instanceof SyntaxError ? '无法读取研究结果。请检查本地连接后重试。' : error.message;
      finishResearch(run, 'failed', message);
    });
    return;
  }
  const sources = {...workspace.sources};
  socket.addEventListener('open', () => socket.send(JSON.stringify({
    type: 'ask', id: response.id, viewer: researchViewer(), message: question, locale: 'zh', history, events: true, artifacts: true,
    sources, skill: skillId, plan, ...chosen, ...(chartContext ? {chart_context: chartContext} : {}),
    ...(pageContext ? {page_context: pageContext} : {}),
    ...(expectedRuntime ? {expected_runtime: expectedRuntime} : {}),
    ...(reasoningEffort ? {reasoning_effort: reasoningEffort} : {}),
  })));
  socket.addEventListener('message', ({data}) => {
    if (run !== activeResearch) return;
    let frame;
    try { frame = JSON.parse(data); } catch { return; }
    if (frame.id !== response.id) return;
    timeout();
    switch (frame.type) {
      case 'stage':
        response.stage = frame.stage;
        if (Array.isArray(frame.report_citations)) response.reportCitations = frame.report_citations;
        response.mode = frame.mode ?? response.mode;
        if (frame.mode) {
          response.model = frame.mode === 'model' ? frame.model : undefined;
          response.agent = frame.mode === 'model' ? frame.agent : undefined;
        }
        response.skill = frame.skill ?? response.skill;
        if (frame.channels) response.channelConfig = {
          ...sources, ...Object.fromEntries(Object.keys(channelNames).map((key) => [key, frame.channels.includes(key)])),
        };
        if (frame.symbols) {
          current.symbols = frame.symbols;
          response.resolvedSymbols = frame.symbols;
        }
        if (frame.scope) response.scope = frame.scope;
        if (thread() === current) {
          renderScope();
          renderConversation();
        }
        persist();
        break;
      case 'evidence':
        response.records = Array.isArray(frame.records) ? frame.records : [];
        if (thread() === current && ledgerRun === response) renderLedger(response);
        persist();
        break;
      case 'artifact':
        response.artifact = frame.artifact;
        break;
      case 'delta':
        response.content += frame.text ?? '';
        if (response.content && response.stage !== 'writing') {
          response.stage = 'writing';
          if (thread() === current) renderConversation();
        }
        if (!run.animation) run.animation = requestAnimationFrame(() => {
          run.animation = 0;
          if (thread() === current) updateStream(response);
        });
        break;
      case 'error':
        if (frame.code === 'session_changed') location.reload();
        if (frame.code === 'runtime_changed') void refreshResearchRuntime();
        // 模型不可用（未配置或连接失败）时除了错误文案，还给出直达设置里大模型 API 的按钮。
        if (frame.code === 'model_unavailable') response.modelUnavailable = true;
        finishResearch(run, 'failed', frame.error);
        break;
      case 'done':
        finishResearch(run, 'done');
        break;
    }
  });
  socket.addEventListener('close', () => finishResearch(run, 'failed', '研究连接已关闭，可重新运行。'));
}

function finishResearch(run, status, error) {
  if (activeResearch !== run) return;
  activeResearch = undefined;
  clearTimeout(run.timer);
  cancelAnimationFrame(run.animation);
  run.close();
  run.response.status = status;
  run.response.error = error;
  if (status === 'done') run.response.completedAt = new Date().toISOString();
  persist();
  if (run.thread.account === workspace.active) {
    if (activeView === 'overview') marketOverview.refresh();
    if (activeView === 'research') researchSpace.refresh();
    if (activeView === 'mind') mindMap.refresh();
  }
  // Re-render the conversation whenever the finished run belongs to the thread now on screen,
  // even when the user switched threads mid-stream: the final assistant turn then re-renders
  // through renderTurn, which mounts the markdown-content node and triggers renderMarkdown.
  if (thread()?.turns.includes(run.response)) {
    const screening = status === 'done' && run.response.skill?.id === 'firewatcher-stock-screening';
    renderConversation({follow: followingLatest, resultId: screening && followingLatest ? run.response.id : undefined});
    if (ledgerRun === run.response) renderLedger(run.response);
  }
  updateRunChrome();
}

function openSettings() {
  const fields = $('settings-form').elements;
  fields.interval.value = String(workspace.sources.interval);
  for (const name of Object.keys(channelNames)) fields[name].checked = workspace.sources[name];
  $('settings-dialog').showModal();
}

function overrideSettings(event) {
  event.preventDefault();
  const fields = event.currentTarget.elements;
  const next = {provider: workspace.sources.provider, interval: Number(fields.interval.value)};
  for (const name of Object.keys(channelNames)) next[name] = fields[name].checked;
  workspace.sources = next;
  stationBrief.syncScope();
  recommendationCache.clear();
  const saved = persist();
  $('settings-dialog').close();
  subscribe();
  if (activeView === 'mind') mindMap.refresh();
  else renderLedger(ledgerRun);
  renderPool();
  requestRecommendations();
  notify(saved ? '行情数据源设置已保存。' : '设置未能写入本机存储，请检查存储空间后重试。');
}

function setPaused(paused) {
  workspace.paused = paused;
  const toggle = $('motion-toggle');
  const label = paused ? '开启自选盯盘' : '暂停自选盯盘';
  toggle.title = label;
  toggle.setAttribute('aria-label', label);
  toggle.replaceChildren(icon(paused ? 'play' : 'pause'));
  renderIcons();
  scene?.pause(paused || motionPreference.matches || activeView !== 'overview');
}

function openAccounts() {
  const form = $('account-form');
  form.reset();
  $('account-current').textContent = [identity?.username, '当前账户 · ' + account().name].filter(Boolean).join(' / ');
  $('broker-field').hidden = !identity;
  form.elements.broker.required = Boolean(identity);
  form.elements.broker.value = account().broker || '';
  form.elements.name.value = account().name;
  $('account-fees-open').hidden = !identity;
  $('account-fees-open').setAttribute('aria-expanded', 'false');
  $('password-open').setAttribute('aria-expanded', 'false');
  $('fees-panel').hidden = true;
  $('password-panel').hidden = true;
  $('account-delete').disabled = workspace.accounts.length < 2;
  $('account-error').textContent = '';
  workspaceShell.showMenuDialog($('account-dialog'));
}

async function saveAccount(event) {
  event.preventDefault();
  const name = event.currentTarget.elements.name.value.trim();
  const creating = event.submitter?.value !== 'rename';
  if (!name) {
    $('account-error').textContent = '请输入账户名称。';
    return;
  }
  if (workspace.accounts.some((item) => item.name.toLowerCase() === name.toLowerCase() && (creating || item !== account()))) {
    $('account-error').textContent = '该账户名已存在。';
    return;
  }
  if (identity) {
    const current = account();
    const form = event.currentTarget;
    const control = event.submitter;
    if (control.disabled) return;
    control.disabled = true;
    try {
      const changed = await identityRequest(creating ? 'accounts' : 'accounts/' + current.id,
        creating ? 'POST' : 'PUT', {name, broker: form.elements.broker.value.trim()});
      if (creating) workspace.accounts.push(changed);
      else Object.assign(current, changed);
      $('account-dialog').close();
      selectAccount(changed.id);
    } catch (error) { $('account-error').textContent = error.message; }
    finally { control.disabled = false; }
    return;
  }
  $('account-dialog').close();
  if (creating) {
    const id = uuid();
    workspace.accounts.push({id, name, stocks: []});
    selectAccount(id);
  } else {
    account().name = name;
    persist();
    renderWorkspace();
  }
}

$('account-fees-open').addEventListener('click', () => {
  const current = account();
  const fields = $('fees-form').elements;
  fields.buy_bps.value = current.buy_bps;
  fields.sell_bps.value = current.sell_bps;
  fields.minimum.value = (current.minimum / 100).toFixed(2);
  $('fees-context').textContent = current.broker + ' · ' + current.name;
  $('fees-error').textContent = '';
  openPanel('fees-panel', 'account-fees-open');
});
$('fees-cancel').addEventListener('click', () => {
  $('fees-error').textContent = '';
  closePanel('fees-panel', 'account-fees-open');
});
// Escape 收起就地面板；不能让它连带关掉账户对话框。
for (const [panelId, triggerId] of [['fees-panel', 'account-fees-open'], ['password-panel', 'password-open']]) {
  $(panelId).addEventListener('keydown', (event) => {
    if (event.key !== 'Escape') return;
    event.preventDefault();
    event.stopPropagation();
    closePanel(panelId, triggerId);
  });
}
$('fees-form').addEventListener('submit', async event => {
  event.preventDefault();
  const current = account();
  const fields = event.currentTarget.elements;
  const control = event.submitter;
  control.disabled = true;
  try {
    const rules = await identityRequest('accounts/' + current.id + '/fees', 'PUT', {
      buy_bps: Number(fields.buy_bps.value), sell_bps: Number(fields.sell_bps.value),
      minimum: Math.round(Number(fields.minimum.value) * 100),
    });
    Object.assign(current, rules);
    persist();
    closePanel('fees-panel', 'account-fees-open');
    notify('手续费配置已保存');
  } catch (error) { $('fees-error').textContent = error.message; }
  finally { control.disabled = false; }
});

function confirmAccountDelete() {
  if (workspace.accounts.length < 2) return;
  selectedForRemoval = account().id;
  $('remove-copy').textContent = '将从本机删除“' + account().name + '”及其中的自选股、股票组合、K 线标注、脑图分支、研究会话、报告、跟踪任务与模拟盘记录。';
  $('remove-error').textContent = '';
  $('account-dialog').close();
  $('remove-dialog').showModal();
}

async function removeAccount() {
  const confirm = $('remove-dialog');
  const result = confirm.returnValue;
  confirm.returnValue = '';
  if (result !== 'delete' || !selectedForRemoval || workspace.accounts.length < 2) return;
  const target = selectedForRemoval;
  selectedForRemoval = undefined;
  try {
    await removeAccountData(target);
  } catch {
    // A failure stays visible next to the operation, not only in a toast.
    $('remove-error').textContent = '本地账户数据删除失败。恢复后端连接后可在此重试。';
    $('remove-dialog').showModal();
    return;
  }
  if (activeResearch?.thread.account === target) finishResearch(activeResearch, 'stopped');
  try { removeChartAnnotations(localStorage, target); }
  catch { notify('浏览器存储不可用，未能清理该账户的 K 线标注。'); }
  workspace.accounts = workspace.accounts.filter((item) => item.id !== target);
  workspace.threads = workspace.threads.filter((item) => item.account !== target);
  workspace.reportFiles = workspace.reportFiles.filter((item) => item.account !== target);
  workspace.stationBriefs = workspace.stationBriefs.filter((item) => item.owner !== target);
  delete workspace.activeThreads[target];
  selectAccount(workspace.active === target ? workspace.accounts[0].id : workspace.active);
}

function setPool(view, sector = 'all') {
  if (view !== poolView || sector !== 'all') poolSector = sector;
  poolView = view;
  for (const item of document.querySelectorAll('[data-pool]')) item.setAttribute('aria-pressed', String(item.dataset.pool === view));
  renderPool();
  subscribe();
  requestRecommendations();
}

function poolCandidates() {
  if (poolView === 'watch') {
    return {rows: marketRows(account().stocks).filter((stock) => poolSector === 'all' || stock.sector === poolSector)};
  }
  return recommendationCache.get(rankKey()) ?? {rows: []};
}

function rankKey() {
  return [selectedMarket, poolView, poolSector].join('/');
}

function renderPool() {
  $('pool-title').textContent = '股票池';
  $('pool-count').textContent = marketName() + ' · ' + account().name + ' · ' + marketRows(account().stocks).length + ' 只自选';
  $('overview-agent-research').disabled = !marketRows(account().stocks).length;
  for (const tab of document.querySelectorAll('[data-pool="recommended"],[data-pool="trending"]')) tab.hidden = !['CN', 'HK', 'US'].includes(selectedMarket);
  const tableMode = activeView === 'stocks' && !catalogPool() ? poolView : null;
  $('pool-sector-control').hidden = !tableMode || tableMode === 'signals' || (tableMode !== 'watch' && selectedMarket !== 'CN');
  marketCatalog.enter(activeView === 'stocks' && catalogPool() ? poolView : null);
  candidates.show(tableMode);
  if (!tableMode) {
    if (poolView === 'portfolio') marketCatalog.updateQuotes();
    return;
  }
  candidates.update();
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

function localPoolData() {
  const data = poolCandidates();
  if (poolView === 'watch') return {...data, sectors: watchSectorLabels(account().stocks), empty: '当前板块还没有自选股。'};
  const at = data.fetched_at && new Date(data.fetched_at).toLocaleTimeString('zh-CN', {hour12: false});
  const caption = [data.source ?? '腾讯财经', data.scope, data.ranking && data.ranking + '降序', at && '获取于 ' + at,
    data.status === 'failed' && data.rows.length ? '刷新失败 · 上次榜单' : ''].filter(Boolean).join(' · ');
  const empty = !workspace.sources.quotes ? '请在设置中启用报价快照。' : data.status === 'failed'
    ? '腾讯财经榜单暂时无法获取。' : data.status === 'done' ? '腾讯财经未返回匹配的证券。' : '正在读取腾讯财经榜单…';
  return {...data, caption, empty};
}

async function requestRecommendations(force = false) {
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
    subscribe();
  }
}
let overviewLedgerRequest;
async function refreshOverviewLedger() {
  if (document.hidden || activeView !== 'overview') return;
  const owner = account().id;
  if (overviewLedgerRequest?.owner === owner) return;
  const request = {owner};
  overviewLedgerRequest = request;
  try { await paper.refresh({quiet: true}); }
  finally { if (overviewLedgerRequest === request) overviewLedgerRequest = undefined; }
}

document.addEventListener('visibilitychange', refreshOverviewLedger);
setInterval(() => {
  if (document.hidden) return;
  refreshOverviewLedger();
  requestRecommendations();
  if (activeView === 'data-sources') dataSources.refresh();
}, 60000);

function resolveStock(value) {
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

function openStockForm(stock = null) {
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

async function addStock(stock) {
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
  stationBrief.syncScope();
  subscribe();
  notify('已加入自选 · ' + preferredName(stock.symbol));
  return true;
}

async function saveStock(event) {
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

async function removeStock(symbol) {
  const owner = account();
  if (!await syncWatch(owner, {symbol}, 'DELETE')) return;
  owner.stocks = owner.stocks.filter((item) => item.symbol !== symbol);
  persist();
  renderScope();
  renderPool();
  stationBrief.syncScope();
  subscribe();
  notify('已移除自选 · ' + displayTicker(symbol));
}

const planEditor = createPlanEditor({
  applicable: () => screeningDraft($('prompt').value, selectedSkill, skills),
  summary: () => $('screening-dataset').files.length ? '资料来源 · 导入文件'
    : '当前范围 · ' + $('scope').selectedOptions[0].textContent + '。问题中点名的标的优先。',
});
$('prompt').addEventListener('input', refreshScreeningTools);

const tracking = createTracking({getAccount: () => workspace.active, isVisible: () => activeView === 'tracking',
  renderIcons,
  openResult(owner, {task, run, result}) {
    if (owner !== workspace.active) return;
    const threadId = 'tracking-' + task.id;
    const runId = threadId + '-' + run.id;
    let archive = workspace.threads.find((item) => item.id === threadId);
    if (!archive) {
      archive = {id: threadId, account: owner, title: '跟踪 · ' + task.title, turns: [], symbols: task.symbols};
      workspace.threads.unshift(archive);
    }
    if (!archive.turns.some((item) => item.id === runId)) {
      archive.turns.push({id: runId + '-question', role: 'user', content: task.question},
        {id: runId, role: 'assistant', content: result.report, status: 'done', mode: 'skill',
          completedAt: new Date(run.finished_at).toISOString(), scope: result.scope, records: result.records,
          skill: result.skill, artifact: result.artifact, resolvedSymbols: task.symbols, channelConfig: task.sources,
          trackingState: trackingStatus(run.status)});
      persist();
      renderThreads();
    }
    chooseView('research', {runId, focus: true});
  },
});

const paper = createPaper({account, quotes, quotesEnabled: () => workspace.sources.quotes, preferredName, renderIcons,
  resubscribe: () => { if (['paper', 'detail', 'overview'].includes(activeView)) subscribe(); },
  openStock: openStockDetail,
  openStrategy: (strategy, plan) => paperStrategies.refresh(strategy, plan),
  onSnapshotStatus: (owner, state) => marketOverview.setPortfolioStatus(owner, state),
  onSnapshot(owner, snapshot) {
    $('paper-agent-research').disabled = !snapshot?.positions.some(row => inMarket(row.symbol));
    marketOverview.setPortfolio(owner, snapshot);
    if (activeView === 'detail') stockDetail.update();
    const key = JSON.stringify([owner, paper.symbols()]);
    if (key !== paperScopeKey) {
      paperScopeKey = key;
      renderScope();
    }
  },
  onMutation(message) { if (activeView !== 'paper') notify(message); },
  openMind(id, symbol) {
    if (id.startsWith('stock:')) openMindStock(id.slice(6));
    else chooseView('mind', {nodeId: id, fallbackNode: symbol && stockNode(symbol)});
  },
});

function openConversation(run) {
  if (run) {
    setChartDraft(null);
    setPageDraft(null);
    switchQuestionContext(() => { workspace.activeThreads[workspace.active] = run.thread.id; });
    mindDraft = undefined;
    $('scope').value = 'auto';
    selectSkill(null);
    persist();
    renderThreads();
    renderScope();
  }
  if (run) renderLedger(run.turn);
  focusResearch(run ? 'conversation' : 'prompt');
  renderConversation({resultId: run?.turn.id});
}

const mindMap = createMindMap({account, threads: () => workspace.threads, reportFiles: () => workspace.reportFiles,
  catalog, persist, renderIcons, showEvidence: renderLedger,
  openConversation,
  openRun: ({turn}) => chooseView('research', {runId: turn.id, focus: true}),
  startResearch(symbol) {
    if (symbol) researchStock(symbol);
    else { newThread(); focusResearch(); }
  },
  openFollowup(node, scope) {
    const summary = node.kind === 'run' ? '继续复核：' + node.title : node.kind === 'stock'
      ? '分析 ' + displayTicker(node.symbol) + ' 的多周期趋势与放量突破' : '继续研究：' + node.title;
    const material = [node.note, node.row?.url, node.run?.turn?.content].filter(Boolean).join('\n\n') || node.title;
    preparePageDraft({kind: 'mind', title: node.title, text: material, symbols: scope.symbols, question: summary, scopeKey: 'mind',
      prepare() { mindDraft = {id: node.id, title: node.title, scope: {...scope, mind_pool: true}}; }});
  },
  openPaper(symbol, node) {
    chooseView('paper');
    paper.openFill(symbol, {id: node.id, title: node.title, symbol});
  },
});

function setRuntimeRoute(route, name) {
  activeRoute = route;
  stationBrief.setModel(route ? {id: route.provider, model: route.model, name} : null);
  updateRunChrome();
}

function currentResearchRuntime() {
  if (!activeRoute || (activeRoute.model && !activeAgent)) return null;
  return {...activeRoute, agent_revision: activeRoute.model ? activeAgent.revision : null};
}

async function refreshResearchRuntime() {
  try {
    const response = await fetch('/api/agent/runtime', {headers: researchHeaders(), cache: 'no-store', signal: AbortSignal.timeout(7000)});
    if (!response.ok) return;
    const {agent, route, provider_name: providerName} = await response.json();
    activeAgent = agent;
    setRuntimeRoute(route, providerName);
  } catch { /* Preserve the last visible connection until the backend responds. */ }
}

const modelSettings = createModelSettings((model) => {
  setRuntimeRoute(model ? {provider: model.id, model: model.model, base_url: model.saved_url} : null, model?.name);
}, notify);

const agentWorkbench = createAgentWorkbench({useSkill,
  onAgent({name, revision}) { activeAgent = {name, revision}; },
  openSkills: () => chooseView('skills', {focus: true}),
  openImport() {
    chooseView('settings');
    showSettingsSection('skill-import-title');
  },
  onCatalog(items) {
    skills.clear();
    for (const item of items) if (item.enabled) skills.set(item.id, item);
    $('skills-open').disabled = skills.size === 0;
    if (selectedSkill && !skills.has(selectedSkill)) selectSkill(null);
    else refreshScreeningTools();
    renderPool();
  },
});

const portfolioBacktest = createPortfolioBacktest({account, openStock: openStockDetail,
  connectPaper: run => paperStrategies.openDeploy(run),
  openResearch(source) {
    const run = source && researchRuns(workspace.threads, account().id, workspace.reportFiles)
      .find(({turn, thread}) => turn.id === source.turn_id && thread.id === source.thread_id);
    if (!run) { notify('当前工作区找不到这条原始研究。'); return; }
    setMarket('CN');
    chooseView('research', {runId: run.turn.id, focus: true});
    if (source.kind === 'conversation') openConversation(run);
  }});
const portfolioOptimization = createPortfolioOptimization({account});
const paperStrategies = createPaperStrategy({account, openStock: openStockDetail,
  openPaper() { setMarket('CN'); chooseView('paper', {focus: true}); },
  openSource(id) { chooseView('portfolio', {focus: true}); portfolioBacktest.openSaved(id); },
  openFill: fillId => chooseView('paper', {fillId, focus: true}),
  onFill: () => paper.refresh(),
});
const dataSources = createDataSources({});
const evolution = createEvolution({
  getAccount: () => workspace.active,
  accountStocks: () => account()?.stocks ?? [],
  isVisible: () => activeView === 'evolution',
  openBacktest(runId) { chooseView('portfolio', {focus: true}); portfolioBacktest.openSaved(runId); },
  openPaper() { setMarket('CN'); chooseView('paper', {focus: true}); },
});

const stationBrief = createStationBrief({workspace, account, quotes, notify, liveConnected: () => connected, signalsChanged: subscribe, preferredName,
  openStock: openStockDetail, openMind: openMindStock, openFill: (fillId) => chooseView('paper', {fillId}),
  runtime: currentResearchRuntime, refreshRuntime: refreshResearchRuntime,
  openResearch(report, symbols) {
    const title = report.kind === 'pre' ? '盘前观察计划' : '盘后复盘';
    const day = report.session_day || report.generated_at.slice(0, 10);
    const conditions = report.kind === 'pre' ? report.conditions : report.comparison?.checks;
    const relevant = (conditions ?? []).filter(({symbol}) => symbols.includes(symbol)).slice(0, 18);
    const lines = relevant.map(({symbol, code, threshold, basis_day, status}) => [displayTicker(symbol),
      {upper: '价格上沿', lower: '价格下沿', volume: '放量阈值'}[code] ?? code, threshold,
      status ? {triggered: '已触发', follow: '待跟踪', unverified: '未核实'}[status] : basis_day].filter((value) => value != null).join(' · '));
    preparePageDraft({kind: 'station', title: `${day} ${title}`, text: lines.join('\n'), symbols, briefId: report.id,
      question: `复核这份${title}的观察条件，列出需要继续跟踪的证据。`});
  },
});

const candidates = createCandidateScreen({quotes, subscribe, research: researchStock, openStock: openStockDetail,
  account, localData: localPoolData, preferredName, addStock, editStock: openStockForm, removeStock, renderIcons,
  retryLocal: () => requestRecommendations(true), enabled: () => workspace.sources.quotes,
  canScreen: () => selectedMarket === 'CN' && skills.get(screeningId)?.workflows?.length});

const marketOverview = createMarketOverview({workspace, account, quotes, watchQuotes, catalog, preferredName,
  openStock: openStockDetail,
  openReport: (runId) => chooseView('research', {runId, focus: true}),
  openPool(sector) {
    setPool('trending', sector);
    chooseView('stocks');
  },
});

const stockDetail = createStockDetail({workspace, account, quotes, catalog, preferredName, renderIcons,
  openReport: (runId) => chooseView('research', {runId, focus: true}), openMind: openMindStock, openResearch: researchStock,
  openChanResearch: (context) => researchStock(context.symbol, context),
  openTrade: (symbol, side) => paper.openFill(symbol, null, side, {fromStock: true}), paperPosition: paper.position,
  addWatch(symbol) {
    const sector = Object.keys(catalog).find((key) => catalog[key].some((stock) => stock.symbol === symbol)) ?? '';
    return addStock({symbol, sector, name: preferredName(symbol)});
  },
});

const marketCatalog = createMarketCatalog({account, persist: persistCatalog, openStock: openStockDetail,
  quotes,
  openPool: setPool,
  changed() { renderScope(); subscribe(); },
  addBacktestGroup(group) {
    chooseView('portfolio', {focus: true});
    portfolioBacktest.addGroup(group);
  },
  research(group) {
    if (!group?.stocks.length) return;
      preparePageDraft({kind: 'portfolio', title: group.name, symbols: group.stocks.map(row => row.symbol),
      question: `研究「${group.name}」中的标的，各市场按自身交易日和币种呈现，列出需要复核的条件。`});
  },
  researchCatalog({title, symbols, total}) {
    preparePageDraft({kind: 'catalog', title, symbols, text: `目录筛选共 ${total} 条，本次使用当前页样本。`,
      question: '比较这组证券最近可核实的走势，列出值得继续研究的条件。'});
  },
});

const researchSpace = createResearchSpace({workspace, catalog, persist, showEvidence: renderLedger, revealEvidence,
  createStrategy(source, plan) {
    setMarket('CN');
    chooseView('portfolio', {focus: true});
    portfolioBacktest.fromResearch(source, plan);
  },
  reviewReport({id, title, text, symbols, rows}) {
    preparePageDraft({kind: rows ? 'ranked' : 'report', title, text, symbols, rows, sourceNode: runNode(id),
      question: rows ? '按筛选排名逐只复核行情与财务摘要，列出需要继续验证的条件。' : '复核附带报告中的论点、证据和待验证事项。'});
  },
  setTrackingSource: tracking.setSource,
  openMind: (run) => chooseView('mind', {nodeId: runNode(run.turn.id)}),
  openStock: openMindStock,
  openSector: (sector) => chooseView('mind', {nodeId: 'sector:' + sector}),
  stockName: preferredName,
  addWatch(symbol, boards) {
    const sector = boards.find((board) => catalog[board]?.some((item) => item.symbol === symbol))
      ?? Object.keys(catalog).find((board) => catalog[board].some((item) => item.symbol === symbol))
      ?? (boards.length === 1 && Object.hasOwn(sectorNames, boards[0]) ? boards[0] : '');
    return addStock({symbol, sector, name: preferredName(symbol)});
  },
  openConversation,
});

const readerToggle = $('mind-reader-toggle');
readerToggle.addEventListener('click', () => {
  const visible = readerToggle.getAttribute('aria-pressed') !== 'true';
  readerToggle.setAttribute('aria-pressed', String(visible));
  $('workspace-shell').classList.toggle('mind-hide-reader', !visible);
});

function syncMarketControls() {
  $('compact-market').value = selectedMarket;
  for (const control of $('index-markets').children) {
    control.setAttribute('aria-pressed', String(control.dataset.market === selectedMarket));
  }
  workspaceShell.syncSelection();
}

function switchMarket(code) {
  if (selectedMarket === code) return;
  setMarket(code);
  workspace.market = code;
  persist();
  poolSector = 'all';
  if (!['CN','HK','US'].includes(code) && ['recommended', 'trending'].includes(poolView)) setPool('signals');
  chooseView(activeView === 'detail' ? 'stocks' : activeView);
}
for (const [code, [label]] of Object.entries(markets)) {
  const control = button(label, 'index-market', null, () => switchMarket(code));
  control.dataset.market = code;
  $('index-markets').append(control);
  $('compact-market').append(option(code, label));
}
$('compact-market').addEventListener('change', event => switchMarket(event.target.value));
$('composer-model-settings').addEventListener('click', openModelSettings);
syncMarketControls();

for (const item of document.querySelectorAll('[data-view]')) {
  item.addEventListener('click', () => chooseView(item.dataset.view, {focus: true}));
}
$('tracking-go-research').addEventListener('click', () => chooseView('research', {focus: true}));
$('tracking-page-refresh').addEventListener('click', () => tracking.refresh());
for (const item of document.querySelectorAll('[data-dock-pane]')) {
  item.addEventListener('click', () => showResearchPane(item.dataset.dockPane));
}
$('conversation-thread').addEventListener('click', event => {
  const buttonNode = event.target.closest('.conversation-example');
  if (!buttonNode || activeResearch) return;
  startResearch(buttonNode.dataset.example);
});
new MutationObserver(() => {
  if (!$('research-dock').hidden) void pullAssistantPortfolios(scopeAccount());
}).observe($('research-dock'), {attributes: true, attributeFilter: ['hidden', 'open']});
$('assistant-account').addEventListener('change', event => {
  composerAccountId = event.target.value;
  $('scope').value = 'account';
  renderScope();
});
$('assistant-user').addEventListener('change', event => {
  if (event.target.value !== 'switch-user') return;
  event.target.value = 'current';
  if (identity) $('identity-logout').click();
  else {
    sessionStorage.removeItem('firewatch.guest');
    location.reload();
  }
});
const paramPop = $('assistant-param-popover');
const positionParamPop = () => {
  if (!paramPop.matches(':popover-open')) return;
  const box = $('composer').getBoundingClientRect();
  const width = Math.min(300, window.innerWidth - 24);
  paramPop.style.width = width + 'px';
  paramPop.style.left = Math.max(12, Math.min(box.left, window.innerWidth - width - 12)) + 'px';
  paramPop.style.bottom = (window.innerHeight - box.top + 8) + 'px';
  paramPop.style.top = 'auto';
  paramPop.style.maxHeight = Math.max(200, box.top - 24) + 'px';
};
paramPop.addEventListener('toggle', event => {
  const listen = event.newState === 'open' ? 'addEventListener' : 'removeEventListener';
  window[listen]('resize', positionParamPop);
  positionParamPop();
});
$('reasoning-effort').value = readReasoningEffort(localStorage);
$('reasoning-effort').addEventListener('change', event => {
  writeReasoningEffort(localStorage, event.target.value);
});
for (const item of document.querySelectorAll('[data-pool]')) item.addEventListener('click', () => setPool(item.dataset.pool));
for (const item of document.querySelectorAll('[data-close]')) {
  item.addEventListener('click', () => $(item.dataset.close).close());
}
$('market-open').addEventListener('click', () => { chooseView('stocks'); setPool('watch'); });
$('overview-open-pool').addEventListener('click', () => { setPool('watch'); chooseView('stocks'); });
$('overview-catalog').addEventListener('click', () => { setPool('catalog'); chooseView('stocks', {focus: true}); });
$('overview-open-paper').addEventListener('click', () => chooseView('paper', {focus: true}));
$('overview-open-research').addEventListener('click', () => chooseView('research', {focus: true}));
$('overview-agent-research').addEventListener('click', () => preparePageDraft({kind: 'station', title: '观测台 · 当前自选',
  symbols: marketRows(account().stocks).map(row => row.symbol), question: '比较当前自选股的近期量价并列出观察条件。'}));
$('pool-agent-research').addEventListener('click', () => preparePageDraft({kind: 'ranked',
  title: (poolView === 'watch' ? '自选' : poolView === 'recommended' ? '推荐样本' : poolView === 'trending' ? '热门样本' : '指标选股') + (poolView !== 'signals' && poolSector !== 'all' && poolSector ? ' · ' + (sectorNames[poolSector] ?? poolSector) : ''),
  rows: candidates.reviewRows(), text: candidates.reviewScope(), question: '按当前筛选排名逐只复核行情与财务摘要，列出数据缺口。'}));
$('paper-agent-research').addEventListener('click', () => preparePageDraft({kind: 'paper', title: '模拟持仓标的',
  symbols: paper.symbols().filter(inMarket), text: '本次只包括持仓标的代码。', question: '复核这些模拟持仓的公开行情和待验证风险。'}));
$('detail-back').addEventListener('click', () => chooseView(detailReturn, {focus: true}));
$('overview-search').addEventListener('submit', (event) => {
  event.preventDefault();
  const input = $('overview-symbol');
  const symbol = resolveStock(input.value);
  $('overview-feedback').textContent = symbol ? '' : '请输入有效代码，或使用已知的自选股与板块股票名称。';
  if (symbol && inMarket(symbol)) openStockDetail(symbol);
  else if (symbol) $('overview-feedback').textContent = '请先选择该证券所属市场。';
});
$('settings-open').addEventListener('click', () => chooseView('settings', {focus: true}));
for (const input of document.querySelectorAll('input[data-file-drop]')) {
  input.addEventListener('dragenter', event => {
    if (!input.disabled && event.dataTransfer?.types.includes('Files')) input.setAttribute('data-drag', '');
  });
  for (const name of ['dragleave', 'drop', 'change']) input.addEventListener(name, () => input.removeAttribute('data-drag'));
}
for (const jump of document.querySelectorAll('[data-settings-jump]')) {
  jump.addEventListener('click', () => showSettingsSection(jump.dataset.settingsJump));
}
$('market-settings-open').addEventListener('click', openSettings);
$('settings-form').addEventListener('submit', overrideSettings);
$('account').addEventListener('change', (event) => selectAccount(event.target.value));
$('accounts-open').addEventListener('click', openAccounts);
$('account-form').addEventListener('submit', saveAccount);
$('account-delete').addEventListener('click', confirmAccountDelete);
$('remove-dialog').addEventListener('close', removeAccount);
$('scope').addEventListener('change', updateScope);
$('screening-dataset').addEventListener('change', (event) => {
  event.target.setCustomValidity('');
  updateScope();
});
$('dataset-clear').addEventListener('click', () => {
  const input = $('screening-dataset');
  input.value = '';
  input.setCustomValidity('');
  input.focus();
  updateScope();
});
$('skills-open').addEventListener('click', openSkills);
$('skill-library-open').addEventListener('click', () => {
  $('skills-dialog').close();
  chooseView('skills', {focus: true});
});
$('screening-templates').addEventListener('click', () => openScreeningTemplates());
$('pool-screening').addEventListener('click', () => {
  poolResearchScope = {owner: account().id, title: marketName() + ' · 当前列表',
    symbols: candidates.matchedSymbols()};
  renderScope();
  openScreeningTemplates('pool-sample');
});
$('skill-clear').addEventListener('click', () => {
  selectSkill(null);
  $('skills-dialog').close();
});
$('new-thread').addEventListener('click', () => {
  setChartDraft(null);
  setPageDraft(null);
  if (!thread() || thread().turns.length) switchQuestionContext(newThread);
  else if (mindDraft) {
    mindDraft = undefined;
    $('scope').value = 'auto';
  }
  selectSkill(null);
  renderWorkspace();
  focusResearch();
});
setupReportLibrary(() => focusResearch());
$('composer').addEventListener('submit', (event) => { event.preventDefault(); startResearch($('prompt').value); });
$('chart-context-clear').addEventListener('click', () => { setChartDraft(null); $('prompt').focus(); });
$('page-context-clear').addEventListener('click', () => { setPageDraft(null); updateScope(); $('prompt').focus(); });
$('prompt').addEventListener('keydown', (event) => {
  if (event.key !== 'Enter' || event.shiftKey || event.isComposing || event.keyCode === 229) return;
  event.preventDefault();
  if (!activeResearch) $('composer').requestSubmit();
});
$('stop').addEventListener('click', () => {
  if (activeResearch) finishResearch(activeResearch, 'stopped');
  focusResearch();
});
$('pool-sector').addEventListener('change', (event) => {
  poolSector = event.target.value;
  renderPool();
  subscribe();
  requestRecommendations();
});
$('stock-open').addEventListener('click', () => openStockForm());
$('stock-form').addEventListener('submit', saveStock);
$('motion-toggle').addEventListener('click', () => { setPaused(!workspace.paused); subscribe(); persist(); });
motionPreference.addEventListener('change', () => setPaused(workspace.paused));

fetch('/api/research-catalog', {headers: researchHeaders()}).then((response) => response.ok ? response.json() : null).then((data) => {
  const profiles = $('source-profiles');
  for (const profile of data?.source_profiles ?? []) {
    const item = el('li');
    const heading = el('div');
    heading.append(el('strong', '', profile.name), el('span', '', profile.mode));
    item.append(heading, el('p', '', profile.coverage));
    profiles.append(item);
  }
  profiles.hidden = !profiles.childElementCount;
  if (data?.sectors) {
    Object.assign(catalog, data.sectors);
    renderScope();
    subscribe();
  }
  renderPool();
}).catch(() => { /* The quote stream will also deliver the board catalog. */ });
renderWorkspace();
export function openLinkedView() {
  if (location.hash === '#model-settings') openModelSettings();
  else if (location.hash === '#station-briefs') chooseView('briefs');
}
addEventListener('hashchange', () => {
  if (location.hash === '#model-settings') openModelSettings();
  else if (location.hash === '#station-briefs') chooseView('briefs', {focus: true});
  else if (activeView === 'briefs' && (history.state?.briefReturn || !location.hash)) {
    chooseView(history.state?.briefReturn || 'overview', {focus: true});
  }
});
if (activeView === 'overview') refreshOverviewLedger();
else paper.refresh({quiet: true});
modelSettings.refresh({automatic: false});
agentWorkbench.refreshSkills();
agentWorkbench.loadEditor();
if (activeView === 'overview') loadScene();
connectFeeds();
setPaused(workspace.paused);

function showSceneFailure(failed) {
  $('scene-fallback').hidden = !failed;
}
function loadScene() {
  sceneLoad ??= import('./scene.js').then(({mountWatchSignal}) => {
    scene = mountWatchSignal($('watch-signal'), showSceneFailure);
    setPaused(workspace.paused);
    updateScene();
  }).catch(() => showSceneFailure(true));
}

addEventListener('pagehide', (event) => {
  if (event.persisted) return;
  clearTimeout(tickRetry);
  if (activeResearch) finishResearch(activeResearch, 'interrupted');
  const socket = tickSocket;
  tickSocket = null;
  socket?.close();
  scene?.dispose?.();
});
