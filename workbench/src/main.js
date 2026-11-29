import {
  Activity, ArrowLeft, ArrowUp, ArrowUpRight, BookOpen, BookmarkCheck, BookmarkPlus, CalendarClock, ChevronLeft, ChevronRight,
  Database, Download, Ellipsis, FileText, FileUp, GitFork, HardDrive, Layers3, MessagesSquare, Minus, Orbit, Pause, Pencil, Play, Plus,
  RadioTower, RotateCcw, ScanLine, Search, Settings2, SlidersHorizontal, Square, SquarePen, Telescope, Trash2, Wallet, Workflow, X, createIcons,
} from 'lucide';
import './layout.css';
import './workspace.css';
import './report-layout.css';
import {
  channelNames, displayTicker, evidenceChannels, evidenceUrl, loadWorkspace, marketFor, markets, normalizeTicker, resolveScope,
  sectorNames, storageKey, trendRows,
} from './state.js';
import {createResearchSpace} from './research-space.js';
import {createTracking, trackingStatus} from './tracking.js';
import {createPlanEditor, defaultPlan, screeningDraft, screeningId} from './research-plan.js';
import {createMindMap} from './mind-map.js';
import {runNode, stockNode} from './mind-state.js';
import {createPaper, removeAccountData} from './paper.js';
import {reportSource} from './report-format.js';
import {createModelSettings} from './model-settings.js';
import {createAgentWorkbench} from './agent-workbench.js';
import './settings.css';
import './market-layout.css';
import {createMarketOverview, createStockDetail} from './market-workspace.js';
import {removeChartAnnotations} from './chart-annotations.js';
import {chanLayerNames} from './chart-chan.js';
import {createStationBrief} from './station-brief.js';
import './station-brief.css';
import './research-dock.css';
import './market-catalog.css';
import './theme.css';
import './select.css';
import {setupReportLibrary} from './institutional-reports.js';
import {createMarketCatalog} from './market-catalog.js';
import {indexNames, marketStamp} from './market-state.js';
import {runTime} from './research-state.js';
import {enhanceSelectTriggers, replaceSelectOptions} from './select-control.js';

enhanceSelectTriggers();

const icons = {Activity, ArrowLeft, ArrowUp, ArrowUpRight, BookOpen, BookmarkCheck, BookmarkPlus, CalendarClock, ChevronLeft, ChevronRight,
  Database, Download, Ellipsis, FileText, FileUp, GitFork, HardDrive, Layers3, MessagesSquare, Minus, Orbit, Pause, Pencil, Play, Plus,
  RadioTower, RotateCcw, ScanLine, Search, Settings2, SlidersHorizontal, Square, SquarePen, Telescope, Trash2, Wallet, Workflow, X};
const $ = (id) => document.getElementById(id);
const workspace = loadWorkspace(localStorage);
const quotes = new Map();
const catalog = {};
const skills = new Map();
const marketNodes = new Map();
const stockNodes = new Map();
const recommendationCache = new Map();
const motionPreference = matchMedia('(prefers-reduced-motion: reduce)');
const account = () => workspace.accounts.find((item) => item.id === workspace.active);
const thread = () => workspace.threads.find((item) => item.id === workspace.activeThreads[workspace.active]);
const lastRun = () => thread()?.turns.findLast((turn) => turn.role === 'assistant');
let activeView = location.hash === '#station-briefs' ? 'briefs' : 'overview';
let detailReturn = 'overview';
let poolView = 'watch';
const catalogPool = () => poolView === 'catalog' || poolView === 'portfolio';
let poolSector = 'all';
let selectedSkill = null;
let researchDetailSymbol;
let chartDraft;
let pageDraft;
let suggestedQuestion = '', activeAgent, activeRoute;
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
let poolKey;
let engineLabel = '读取研究模式…';
let paperScopeKey;

function el(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text !== undefined) node.textContent = text;
  return node;
}

function icon(name) {
  const node = el('i');
  node.setAttribute('data-lucide', name);
  node.setAttribute('aria-hidden', 'true');
  return node;
}

function renderIcons() {
  createIcons({icons, attrs: {'aria-hidden': 'true'}});
}

function button(label, className, glyph, action, title = label) {
  const node = el('button', className);
  node.type = 'button';
  node.title = title;
  if (glyph) node.append(icon(glyph));
  if (label) node.append(document.createTextNode(label));
  else node.setAttribute('aria-label', title);
  node.addEventListener('click', action);
  return node;
}

function option(value, text) {
  const result = el('option', '', text);
  result.value = value;
  return result;
}

function uuid() {
  return crypto.randomUUID();
}

function persist() {
  try {
    localStorage.setItem(storageKey, JSON.stringify(workspace));
    return true;
  } catch {
    notify('浏览器无法保存本次更改。请检查站点存储空间。');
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

function preferredName(symbol) {
  return quotes.get(symbol)?.name
    || Object.values(catalog).flat().find((item) => item.symbol === symbol)?.name
    || account().stocks.find((item) => item.symbol === symbol)?.name
    || displayTicker(symbol);
}

function priceText(quote) {
  return Number.isFinite(quote?.price) ? quote.price.toFixed(2) : '—';
}

function changeText(quote) {
  const change = quote?.change_pct;
  return Number.isFinite(change) ? `${change > 0 ? '+' : ''}${change.toFixed(2)}%` : '—';
}

function changeSign(quote) {
  return quote?.change_pct > 0 ? 'up' : quote?.change_pct < 0 ? 'down' : '';
}

function quoteTime(quote) {
  if (!quote?.as_of) return '';
  const at = new Date(quote.as_of);
  return Number.isNaN(at.valueOf()) ? '' : new Intl.DateTimeFormat('sv-SE', {
    dateStyle: 'short', timeStyle: 'short', timeZone: 'Asia/Shanghai',
  }).format(at);
}

function empty(text) {
  return el('p', 'empty', text);
}

function wsUrl(path) {
  const url = new URL(path, location.href);
  url.protocol = url.protocol === 'https:' ? 'wss:' : 'ws:';
  return url;
}

function showResearchPane(name) {
  const chat = $('chat-pane'), showChat = name === 'chat';
  const revealChat = showChat && chat.hidden;
  chat.hidden = !showChat;
  $('evidence-pane').hidden = showChat;
  for (const control of document.querySelectorAll('[data-dock-pane]')) {
    control.setAttribute('aria-pressed', String(control.dataset.dockPane === name));
  }
  if (revealChat && activeResearch?.thread === thread()) {
    $('conversation').scrollTop = $('conversation').scrollHeight;
  }
}

function focusResearch(target = 'prompt') {
  $('thread-list').open = false;
  showResearchPane('chat');
  $(target).focus();
}

function revealEvidence() {
  showResearchPane('evidence');
  $('ledger-title').focus();
}

function chooseView(view, {runId, nodeId, fallbackNode, symbol, fillId, focus = false} = {}) {
  const prior = activeView;
  if (view === 'briefs' && location.hash !== '#station-briefs') {
    history.replaceState({...history.state, briefReturn: prior}, '');
    history.pushState(null, '', '#station-briefs');
  } else if (view !== 'briefs' && location.hash === '#station-briefs') {
    history.pushState({briefReturn: view}, '', location.pathname + location.search);
  }
  if (prior === 'detail' && view !== 'detail') stockDetail.leave();
  if (prior === 'paper' && view !== 'paper') paper.clearLinkedFill();
  activeView = view;
  $('workspace-shell').dataset.workspaceView = view;
  $('overview-view').hidden = view !== 'overview';
  $('station-briefs').hidden = view !== 'briefs';
  $('detail-view').hidden = view !== 'detail';
  $('stocks-view').hidden = view !== 'stocks';
  $('research-view').hidden = view !== 'research';
  $('mind-view').hidden = view !== 'mind';
  $('paper-view').hidden = view !== 'paper';
  $('settings-view').hidden = view !== 'settings';
  $('skill-library-view').hidden = view !== 'skills';
  if (view !== 'stocks') marketCatalog.enter(null);
  $('settings-open').setAttribute('aria-pressed', String(view === 'settings'));
  for (const item of document.querySelectorAll('[data-view]')) item.setAttribute('aria-pressed', String(item.dataset.view === view));
  if (view === 'overview') {
    marketOverview.refresh();
    stationBrief.enter();
    if (prior !== view) paper.refresh({quiet: true});
    loadScene();
    if (focus) $('overview-title').focus();
  } else if (view === 'briefs') {
    stationBrief.enter();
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
    tracking.refresh();
    if (focus) $('research-space-title').focus();
  } else if (view === 'mind') {
    mindMap.refresh(nodeId, fallbackNode);
    if (focus && !nodeId) $('mind-title').focus();
  } else if (view === 'paper') {
    paper.refresh();
    if (fillId) paper.showLinkedFill(fillId);
    else {
      paper.clearLinkedFill();
      if (focus) $('paper-title').focus();
    }
  } else if (view === 'settings') {
    modelSettings.refresh();
    agentWorkbench.loadEditor();
    if (focus) $('settings-page-title').focus();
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
  $('chart-context-details').hidden = !$('chart-context-items').children.length;
}

function setPageDraft(context, scopeKey) {
  pageDraft = context ? {context, scopeKey} : null;
  $('page-context-draft').hidden = !context;
  $('page-context-details').open = false;
  if (!context) return;
  $('page-context-title').textContent = context.title;
  $('page-context-scope').textContent = context.symbols.length ? context.symbols.map(displayTicker).join(' · ') : '仅附带材料';
  $('page-context-text').textContent = context.text;
  $('page-context-details').hidden = !context.text;
}

function suggestQuestion(question) {
  const field = $('prompt');
  if (!field.value.trim() || field.value.trim() === suggestedQuestion) {
    field.value = question;
    suggestedQuestion = question;
  }
}

function preparePageDraft({kind, title, text = '', symbols, question, scopeKey = 'auto', prepare}) {
  const scope = [...new Set(symbols.filter((symbol) => typeof symbol === 'string').map(normalizeTicker).filter(Boolean))].slice(0, 6);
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
  setPageDraft({kind, title: title.trim().slice(0, 120), text: material, symbols: scope}, scopeKey);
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
  workspace.active = id;
  setChartDraft(null);
  setPageDraft(null);
  paper.clearLinkedFill();
  mindDraft = undefined;
  researchDetailSymbol = undefined;
  $('scope').value = 'auto';
  selectSkill(null);
  poolSector = poolView === 'watch' ? 'all' : 'PCB';
  persist();
  renderWorkspace();
  if (activeView !== 'paper') paper.refresh({quiet: true});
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
      workspace.activeThreads[workspace.active] = item.id;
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

function renderScope() {
  const select = $('scope');
  const prior = select.value;
  const watchScopes = el('optgroup');
  watchScopes.label = '自选股板块';
  watchScopes.append(option('watch-sector:', '自选 · 未分类'),
    ...Object.entries(sectorNames).map(([id, label]) => option('watch-sector:' + id, '自选 · ' + label)));
  replaceSelectOptions(select,
    option('auto', thread()?.symbols?.length ? '沿用会话范围' : '当前账户自选池'),
    ...(mindDraft ? [option('mind', '脑图 · ' + mindDraft.title)] : []),
    option('account', '所有自选股'),
    ...(paper.symbols().length ? [option('paper', '模拟持仓标的')] : []),
    ...(account().portfolios ?? []).filter((group) => group.stocks.length)
      .map((group) => option('portfolio:' + group.id, '组合 · ' + group.name)),
    watchScopes,
    ...(researchDetailSymbol && !account().stocks.some(({symbol}) => symbol === researchDetailSymbol)
      ? [option('stock:' + researchDetailSymbol, preferredName(researchDetailSymbol) + ' · ' + displayTicker(researchDetailSymbol))] : []),
    ...account().stocks.map((stock) => option('stock:' + stock.symbol, preferredName(stock.symbol) + ' · ' + displayTicker(stock.symbol))),
    ...Object.entries(sectorNames).map(([id, label]) => option('sector:' + id, label + '板块样本')),
  );
  if ([...select.options].some((item) => item.value === prior)) select.value = prior;
  updateScope();
}

function composerScope(value) {
  if (value === 'mind' && mindDraft) return mindDraft.scope;
  if (value === 'paper') return {symbols: paper.symbols()};
  return resolveScope(value, account(), thread(), catalog);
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
  $('dataset-clear').hidden = !attached;
  $('scope-summary').textContent = attached ? '研究范围由文件和问题决定' : pageDraft ? '研究范围已随页面材料带入' : label;
  updateMarket();
}

function refreshScreeningTools() {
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

function setupStationPrompts() {
  const presets = [
    ['account', '复核自选', 'scan-line', '比较当前账户自选股最近的量价变化，按证据列出待复核的问题。'],
    ['sector:PCB', 'PCB 板块横评', 'layers-3', '横评 PCB 板块的多周期趋势、放量突破和相对强弱。', screeningId],
    ['paper', '复核模拟持仓', 'wallet', '比较当前模拟持仓标的的近期量价变化，并列出各自需要复核的信号。'],
  ];
  for (const [scope, caption, glyph, question, skill] of presets) {
    const control = button(caption, 'suggestion', glyph, () => {
      setChartDraft(null);
      setPageDraft(null);
      selectSkill(skills.has(skill) ? skill : null);
      $('scope').value = scope;
      $('prompt').value = question;
      suggestedQuestion = question;
      updateScope();
      refreshScreeningTools();
      focusResearch();
    });
    control.dataset.stationScope = scope;
    control.hidden = scope === 'paper';
    $('station-prompts').append(control);
  }
}

function openMindStock(symbol, archived = false) {
  const current = account();
  if (!archived && !current.stocks.some((stock) => stock.symbol === symbol) && !current.mapStocks?.includes(symbol)) {
    current.mapStocks = [...(current.mapStocks ?? []), symbol];
    persist();
  }
  chooseView('mind', {nodeId: stockNode(symbol)});
}

function turnStatus(turn) {
  if (turn.status === 'running') return turn.stage === 'writing' ? '正在整理结论'
    : turn.datasetName ? '正在计算导入数据' : '正在读取腾讯财经';
  if (turn.status === 'interrupted') return '研究已中断';
  if (turn.status === 'stopped') return '已停止';
  if (turn.status === 'failed') return turn.error || '研究请求未完成';
  if (turn.status === 'done' && !turn.content) return '没有收到研究正文';
  return '';
}

function renderTurn(turn, index) {
  const node = el('article', 'turn');
  node.dataset.turn = turn.id;
  node.dataset.role = turn.role;
  const head = el('header');
  head.append(el('strong', '', turn.role === 'assistant' ? '吹哨人' : '你'));
  if (turn.role === 'assistant' && (turn.mode || turn.skill)) {
    const method = turn.skill ? turn.skill.name + (turn.skill.version ? ' · v' + turn.skill.version : '')
      : turn.mode === 'model' ? [turn.agent?.name, turn.model?.id || '模型研究'].filter(Boolean).join(' · ') : '规则研究';
    head.append(el('span', 'turn-mode', method));
  }
  if (turn.role === 'assistant' && turn.datasetName) head.append(el('span', 'turn-mode', '导入 · ' + turn.datasetName));
  const finished = turn.role === 'assistant' && turn.status === 'done' && turn.content;
  const body = el(finished ? 'div' : 'p', finished ? 'turn-content markdown-content' : 'turn-content', turn.content);
  body.hidden = !turn.content;
  if (finished) import('./markdown-view.js').then(({renderMarkdown}) => {
    if (body.isConnected) return renderMarkdown(body, reportSource(turn), {prefix: `reply-${turn.id}`, headerLevel: 3});
  }).catch(() => {});
  node.append(head, body);
  const status = turnStatus(turn);
  if (status) {
    const badge = el('div', 'turn-status', status);
    badge.dataset.error = String(turn.status === 'failed');
    node.append(badge);
  }
  if (turn.role !== 'assistant') return node;
  const controls = el('div', 'turn-tools');
  if (turn.status === 'done' && turn.content) {
    controls.append(button('查看研究成果', 'button', 'book-open', () =>
      chooseView('research', {runId: turn.id, focus: true})));
  }
  controls.append(button('在脑图定位', 'button', 'git-fork', () => chooseView('mind', {nodeId: runNode(turn.id)})));
  if (turn.records?.length) {
    controls.append(button('查看证据', 'button', 'database', () => {
      renderLedger(turn);
      revealEvidence();
    }));
  }
  const pool = turn.resolvedSymbols ?? [...new Set(turn.records?.map((record) => record.symbol))];
  const savedScope = turn.skill?.version && pool.length
    ? {symbols: pool, replay_version: turn.skill.version}
    : null;
  if (!turn.datasetName && ((turn.status === 'done' && savedScope) || ['failed', 'stopped', 'interrupted'].includes(turn.status))) {
    const label = savedScope ? '重跑原股票池' : '重新运行';
    const retry = button(label, 'button', 'rotate-ccw', () => {
      const question = thread()?.turns[index - 1]?.content;
      if (question) {
        startResearch(question, {
          skillId: turn.skill?.id ?? null,
          scope: savedScope ?? turn.requestedScope,
          screeningPlan: turn.artifact?.plan ?? turn.requestedPlan,
          mindParent: turn.mindParent,
          chartContext: turn.chartContext,
          pageContext: turn.pageContext,
          preserveDraft: true,
        });
        focusResearch('conversation');
      }
    }, savedScope ? '沿用原股票池和技能版本，按当前设置更新证据' : label);
    retry.dataset.replay = '';
    controls.append(retry);
  }
  if (controls.childElementCount) node.append(controls);
  return node;
}

function renderConversation({follow = false, resultId} = {}) {
  const current = thread();
  const container = $('conversation');
  const priorScroll = container.scrollTop;
  $('thread-title').textContent = current?.turns.length ? current.title : '新研究';
  container.replaceChildren();
  if (current?.turns.length) current.turns.forEach((turn, index) => container.append(renderTurn(turn, index)));
  else container.append(empty('输入问题，或从下方选择一个研究主题。'));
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
  renderIcons();
  updateRunChrome();
}

function updateStream(turn) {
  const parent = $('conversation');
  const node = [...parent.querySelectorAll('.turn')].find((item) => item.dataset.turn === turn.id);
  if (!node) return;
  const atBottom = parent.scrollHeight - parent.scrollTop - parent.clientHeight < 70;
  const body = node.querySelector('.turn-content');
  body.hidden = !turn.content;
  body.textContent = turn.content;
  if (atBottom) parent.scrollTop = parent.scrollHeight;
}

function updateRunChrome() {
  for (const retry of $('conversation').querySelectorAll('[data-replay]')) {
    retry.disabled = Boolean(activeResearch);
  }
  $('stop').hidden = !activeResearch;
  $('send').disabled = Boolean(activeResearch);
  const latest = lastRun();
  const runningHere = activeResearch && activeResearch.thread === thread();
  const mode = $('run-mode');
  mode.textContent = runningHere && latest?.skill ? latest.skill.name : engineLabel;
  $('composer-note').textContent = runningHere ? '研究进行中，可随时停止'
    : activeResearch ? '另一会话正在研究' : 'Enter 发送 · Shift + Enter 换行';
  updateScene();
}

function activeChannelLabel() {
  if (!workspace.sources.quotes) return '报价已停用';
  if (!connected) return quotes.size ? '离线缓存' : '等待行情';
  if (channelError) return quotes.size ? '上游暂不可用 · 缓存' : '上游暂不可用';
  const inAccount = account().stocks.map((stock) => quotes.get(stock.symbol)).filter(Boolean);
  if (!inAccount.length) return '等待行情';
  return inAccount.some((quote) => !quote.stale) ? '报价已更新' : '历史快照';
}

function updateScene() {
  const last = lastRun();
  const market = activeChannelLabel();
  const stage = last?.status === 'running' ? last.stage : last?.status;
  const phase = stage ?? (market === '报价已更新' || market === '历史快照' ? 'ready' : 'waiting');
  const labels = {
    waiting: ['等待行情', '吹哨人正在等待行情'],
    ready: ['观察中', '吹哨人正在观察远端行情'],
    observing: ['正在取证', last?.datasetName ? '吹哨人正在计算导入数据' : '吹哨人正在读取腾讯财经'],
    writing: ['正在整理', '吹哨人正在整理研究证据'],
    done: ['研究完成', '吹哨人已完成当前研究'],
    failed: ['研究未完成', '可重试当前研究'],
    stopped: ['研究已停止', '可继续发起研究'],
    interrupted: ['研究已中断', '可继续发起研究'],
  };
  const [label, caption] = labels[phase] ?? labels.waiting;
  if ($('phase').textContent !== label) $('phase').textContent = label;
  $('scene-note').textContent = caption;
  $('scene-provider').textContent = last?.datasetName ? '导入研究文件' : '腾讯财经';
  $('phase-dot').dataset.phase = phase;
  $('phase-dot').dataset.active = String(phase === 'ready' || phase === 'done');
  const sample = account().stocks.map((stock) => {
    const quote = quotes.get(stock.symbol);
    return quote ? {symbol: displayTicker(stock.symbol), price: priceText(quote), change: changeText(quote), sign: changeSign(quote)} : null;
  }).filter(Boolean);
  scene?.update({phase: ['observing', 'writing', 'done'].includes(phase) ? phase : phase === 'ready' ? 'ready' : 'waiting',
    quotes: sample, status: market});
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
    const quote = quotes.get(symbol);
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

function renderLedger(run = lastRun()) {
  ledgerRun = run;
  const container = $('ledger');
  container.replaceChildren();
  $('ledger-count').hidden = !run?.records?.length;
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
      const provider = imported ? '导入文件' : record.provider === 'yahoo' ? 'Yahoo Finance' : '腾讯财经';
      const host = imported && link ? new URL(link).hostname : '';
      const status = el('span', 'card-chip', record.status === 'available' ? imported ? '文件提供' : record.stale ? '缓存' : '已取得' : '未取得');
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
    return;
  }
  const data = el('div', 'ledger-data');
  const row = el('div');
  row.append(el('span', '', '行情供应商'), el('strong', '', '腾讯财经 · Yahoo Finance'));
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
  renderThreads();
  renderScope();
  renderConversation();
  renderLedger();
  stationBrief.refresh();
  if (activeView === 'overview') marketOverview.refresh();
  else if (activeView === 'detail') stockDetail.show(stockDetail.current());
  else if (activeView === 'research') {
    researchSpace.refresh();
    tracking.refresh();
  } else if (activeView === 'mind') mindMap.refresh();
  else if (activeView === 'paper') paper.refresh();
  renderPool();
}

function subscribedSymbols() {
  const symbols = account().stocks.map((stock) => stock.symbol);
  if (paper.tradeSymbol()) symbols.unshift(paper.tradeSymbol());
  if (activeView === 'overview') return new Set([...new Set([...symbols, ...paper.symbols(), ...marketOverview.symbols()])].slice(0, 64));
  if (activeView === 'detail') symbols.unshift(stockDetail.current());
  if (activeView === 'paper') return new Set([...new Set([...paper.symbols(), ...symbols])].slice(0, 30));
  if (activeView === 'stocks' && poolView === 'portfolio') symbols.push(...marketCatalog.symbols());
  if (activeView === 'stocks' && !catalogPool() && poolView !== 'watch') {
    symbols.push(...(catalog[poolSector] ?? []).map((stock) => stock.symbol));
  }
  return new Set(symbols);
}

function subscribe() {
  const symbols = subscribedSymbols();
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
      for (const quote of frame.quotes ?? []) {
        if (symbols.has(quote.symbol) && quote.source === 'tencent') quotes.set(quote.symbol, quote);
      }
    }
    updateMarket();
    if (activeView === 'paper' || paper.tradeSymbol()) paper.updateQuotes();
    if (activeView === 'overview') marketOverview.update();
    if (activeView === 'detail') stockDetail.update();
    if (activeView === 'stocks') renderPool();
  });
  socket.addEventListener('close', () => {
    if (tickSocket !== socket) return;
    connected = false;
    channelError = false;
    retries += 1;
    updateMarket();
    tickRetry = setTimeout(connectFeeds, Math.min(2 ** retries, 25) * 1000);
  });
}

function startResearch(raw, {skillId = selectedSkill, scope, preserveDraft = false, screeningPlan, mindParent,
  chartContext = preserveDraft ? null : chartDraft, pageContext = preserveDraft ? null : pageDraft?.context} = {}) {
  const question = raw.trim();
  if (!question || activeResearch) return;
  const skill = skills.get(skillId);
  const screening = screeningDraft(question, skillId, skills);
  if ((chartContext || pageContext) && (skill || screening || /^[/\$]/.test(question))) {
    notify('附带页面研究材料时，请以普通问题发起研究。');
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
  const expectedRuntime = usesRuntime ? currentResearchRuntime() : null;
  if (usesRuntime && !expectedRuntime) {
    notify('研究运行环境尚未读取，请稍后重试。');
    void refreshResearchRuntime();
    return;
  }
  const selection = $('scope').value;
  const origin = mindParent ?? (selection === 'mind' && !preserveDraft ? mindDraft?.id : undefined);
  const chosen = chartContext ? {symbols: [chartContext.symbol]} : pageContext ? {symbols: pageContext.symbols} : scope ?? composerScope(selection);
  const current = thread() ?? newThread();
  $('scope').value = selection;
  const history = current.turns.filter((turn) => !turn.datasetName && turn.content && (turn.role === 'user' || turn.status === 'done'))
    .slice(-8).map(({role, content}) => ({role, content: content.slice(0, 600)}));
  const imported = file ? {datasetName: file.name} : {};
  const prompt = {id: uuid(), role: 'user', content: question, ...imported};
  const response = {id: uuid(), role: 'assistant', content: '', status: 'running', stage: 'observing', records: [],
    requestedScope: chosen, ...imported,
    ...(origin ? {mindParent: origin} : {}),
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
      response.mode = 'rules';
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
    type: 'ask', id: response.id, message: question, locale: 'zh', history, events: true, artifacts: true,
    sources, skill: skillId, plan, ...chosen, ...(chartContext ? {chart_context: chartContext} : {}),
    ...(pageContext ? {page_context: pageContext} : {}),
    ...(expectedRuntime ? {expected_runtime: expectedRuntime} : {}),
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
          renderConversation({follow: true});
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
        if (!run.animation) run.animation = requestAnimationFrame(() => {
          run.animation = 0;
          if (thread() === current) updateStream(response);
        });
        break;
      case 'error':
        if (frame.code === 'runtime_changed') void refreshResearchRuntime();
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
  if (activeView === 'overview' && run.thread.account === workspace.active) marketOverview.refresh();
  if (activeView === 'research' && run.thread.account === workspace.active) researchSpace.refresh();
  if (activeView === 'mind' && run.thread.account === workspace.active) mindMap.refresh();
  if (thread() === run.thread) {
    const screening = status === 'done' && run.response.skill?.id === 'firewatcher-stock-screening';
    const conversation = $('conversation');
    const atBottom = conversation.scrollHeight - conversation.scrollTop - conversation.clientHeight < 70;
    renderConversation({follow: !screening, resultId: screening && atBottom ? run.response.id : undefined});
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
  persist();
  $('settings-dialog').close();
  subscribe();
  if (activeView === 'mind') mindMap.refresh();
  else renderLedger(ledgerRun);
  renderPool();
  requestRecommendations();
  notify('行情数据源设置已保存。');
}

function setPaused(paused) {
  workspace.paused = paused;
  const toggle = $('motion-toggle');
  const reduce = motionPreference.matches;
  const label = reduce ? '已遵循系统的减少动态效果设置' : paused ? '播放场景动效' : '暂停场景动效';
  toggle.disabled = reduce;
  toggle.title = label;
  toggle.setAttribute('aria-label', label);
  toggle.replaceChildren(icon(paused || reduce ? 'play' : 'pause'));
  renderIcons();
  scene?.pause(paused || reduce || activeView !== 'overview');
}

function openAccounts() {
  const form = $('account-form');
  form.reset();
  $('account-current').textContent = '当前账户 · ' + account().name;
  $('account-delete').disabled = workspace.accounts.length < 2;
  $('account-error').textContent = '';
  $('account-dialog').showModal();
}

function saveAccount(event) {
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

function confirmAccountDelete() {
  if (workspace.accounts.length < 2) return;
  selectedForRemoval = account().id;
  $('remove-copy').textContent = '将从本机删除“' + account().name + '”及其中的自选股、股票组合、K 线标注、脑图分支、研究会话、报告、跟踪任务与模拟盘记录。';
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
    notify('本地账户数据删除失败。恢复后端连接后可重试。');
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

function setPool(view) {
  poolView = view;
  if (!catalogPool() && view !== 'watch' && !Object.hasOwn(sectorNames, poolSector)) poolSector = 'PCB';
  for (const item of document.querySelectorAll('[data-pool]')) item.setAttribute('aria-pressed', String(item.dataset.pool === view));
  renderPool();
  subscribe();
  requestRecommendations();
}

function poolCandidates() {
  if (poolView === 'watch') {
    return {rows: account().stocks.filter((stock) => poolSector === 'all' || stock.sector === poolSector)};
  }
  if (poolView === 'recommended') {
    const data = recommendationCache.get(poolSector);
    return {rows: (data?.rows ?? []).map((entry) => ({...entry, sector: poolSector})), date: data?.date, status: data?.status};
  }
  return trendRows((catalog[poolSector] ?? []).map((entry) => ({...entry, sector: poolSector})), quotes);
}

function recommendationLabel(stock) {
  return stock.volume_confirmed ? '放量突破' : stock.close_breakout ? '收盘突破'
    : stock.strict_intervals >= 2 ? '多周期多头' : '观察';
}

function createStockRow(stock, index) {
  const row = el('article', 'stock-row');
  const headline = el('header', 'stock-row-head');
  const identity = el('div');
  const title = el('h2', 'stock-row-title');
  const ident = button('', 'stock-graph-link', null, () => openStockDetail(stock.symbol), '查看行情 ' + displayTicker(stock.symbol));
  title.append(ident);
  identity.append(title, el('small', 'market-number', displayTicker(stock.symbol)));
  const region = markets[marketFor(stock.symbol)][0];
  headline.append(identity, el('span', 'card-chip', region));
  const summary = el('div', 'stock-row-quote');
  const numbers = el('div', 'stock-price');
  const price = el('strong', 'market-number'), currency = el('span', 'card-meta');
  const change = el('span', 'market-number stock-change-badge');
  const timestamp = el('time', 'card-meta');
  numbers.append(price, currency, change);
  summary.append(numbers, timestamp);
  const footer = el('footer', 'stock-row-footer');
  const info = el('div', 'stock-signal');
  if (poolView === 'recommended') {
    const label = el('span', 'card-chip', recommendationLabel(stock));
    if (stock.volume_confirmed || stock.close_breakout || stock.strict_intervals >= 2) label.dataset.tone = 'accent';
    info.append(label);
    if (Number.isFinite(stock.relative_volume)) info.append(el('span', 'card-meta', `量比 ${stock.relative_volume.toFixed(2)}`));
  } else if (sectorNames[stock.sector]) info.append(el('span', 'card-chip', sectorNames[stock.sector]));
  if (poolView !== 'watch') info.append(el('span', 'card-meta stock-rank', `排名 ${index + 1}`));
  const actions = el('div', 'stock-actions');
  const follow = account().stocks.some((item) => item.symbol === stock.symbol);
  if (poolView === 'watch') {
    actions.append(
      button('', 'icon-button', 'pencil', () => openStockForm(stock), '调整板块'),
      button('', 'icon-button', 'trash-2', () => removeStock(stock.symbol), '移除自选'),
    );
  } else {
    const control = button('', 'icon-button' + (follow ? ' stock-added' : ''), follow ? 'bookmark-check' : 'bookmark-plus',
      () => addStock({symbol: stock.symbol, sector: stock.sector, name: preferredName(stock.symbol)}), follow ? '已加入自选' : '加入自选');
    control.disabled = follow;
    actions.append(control);
  }
  footer.append(info, actions);
  row.append(headline, summary, footer);
  stockNodes.set(stock.symbol, {ident, price, change, currency, timestamp});
  return row;
}

function renderPool() {
  $('pool-title').textContent = account().name;
  $('pool-count').textContent = account().stocks.length + ' 只自选股';
  $('overview-agent-research').disabled = !account().stocks.length;
  const alternate = catalogPool();
  for (const id of ['pool-sector-control', 'pool-context', 'stock-list']) $(id).hidden = alternate;
  marketCatalog.enter(activeView === 'stocks' && alternate ? poolView : null);
  if (alternate) {
    if (poolView === 'portfolio') marketCatalog.updateQuotes();
    return;
  }
  const selector = $('pool-sector');
  const sectorOptions = [
    ...(poolView === 'watch' ? [option('all', '全部板块'), option('', '未分类')] : []),
    ...Object.entries(sectorNames).map(([id, label]) => option(id, label)),
  ];
  const optionsKey = JSON.stringify(sectorOptions.map((item) => item.value));
  if (selector.dataset.options !== optionsKey) {
    replaceSelectOptions(selector, ...sectorOptions);
    selector.dataset.options = optionsKey;
  }
  selector.value = poolSector;
  const {rows, date, status} = poolCandidates();
  $('pool-agent-research').disabled = !rows.length;
  const description = poolView === 'watch' ? '自选股保存在当前账户。'
    : poolView === 'recommended' ? '同一交易日的板块样本按放量突破、周期趋势和相对强弱排序。'
      : '板块样本按最近可用交易日的涨跌幅绝对值排序。';
  $('pool-details').textContent = description + (date ? ' 交易日 ' + date : '');
  $('pool-screening').hidden = !skills.get(screeningId)?.workflows?.length;
  const key = JSON.stringify([workspace.active, poolView, poolSector, status, workspace.sources.daily, workspace.sources.quotes,
    account().stocks.map((item) => [item.symbol, item.sector]),
    rows.map((row) => [row.symbol, row.sector, row.relative_volume, row.volume_confirmed, row.close_breakout, row.strict_intervals])]);
  if (key !== poolKey) {
    poolKey = key;
    stockNodes.clear();
    const list = $('stock-list');
    list.replaceChildren(...rows.map(createStockRow));
    if (!rows.length) {
      const message = poolView === 'watch' ? '该范围暂无自选股。'
        : poolView === 'trending' ? workspace.sources.quotes ? '暂无日期一致的板块报价。' : '请在设置中启用报价快照。'
          : !workspace.sources.daily ? '请在设置中启用日 K 线。'
            : status === 'loading' ? '正在读取腾讯财经并计算板块信号…'
              : status === 'failed' ? '板块信号暂不可用。' : '暂无可对比的已完成日线。';
      list.append(empty(message));
      if (status === 'failed') list.append(button('重新读取', 'button', 'rotate-ccw', () => requestRecommendations(true)));
    }
    renderIcons();
  }
  for (const stock of rows) {
    const refs = stockNodes.get(stock.symbol);
    if (!refs) continue;
    const quote = quotes.get(stock.symbol);
    const name = preferredName(stock.symbol);
    refs.ident.textContent = name;
    refs.ident.setAttribute('aria-label', `查看 ${name} ${displayTicker(stock.symbol)} 行情`);
    refs.price.textContent = priceText(quote);
    refs.currency.textContent = quote?.quote_currency ?? quote?.currency ?? '';
    refs.change.textContent = changeText(quote);
    refs.change.dataset.sign = changeSign(quote);
    const stamp = marketStamp(quote);
    refs.timestamp.dateTime = stamp ? quote.as_of : '';
    refs.timestamp.textContent = stamp ? stamp + (quote.stale ? ' · 快照' : '') : '暂无报价';
  }
}

function requestRecommendations(force = false) {
  if (activeView !== 'stocks' || poolView !== 'recommended' || !workspace.sources.daily) return;
  const key = poolSector;
  const cached = recommendationCache.get(key);
  if (!force && cached && (cached.status !== 'done' || Date.now() - cached.at < 60000)) return;
  const request = {status: 'loading', rows: []};
  recommendationCache.set(key, request);
  renderPool();
  const socket = new WebSocket(wsUrl('/ws/chat'));
  const id = uuid();
  const sources = {...workspace.sources};
  function finish(status, frame) {
    if (request.status !== 'loading') return;
    clearTimeout(timer);
    Object.assign(request, {status, at: Date.now(), rows: frame?.rows ?? [], date: frame?.date});
    socket.close();
    if (recommendationCache.get(key) === request) renderPool();
  }
  const timer = setTimeout(() => finish('failed'), 25000);
  socket.addEventListener('open', () => socket.send(JSON.stringify({type: 'screen', id, sector: key, sources, locale: 'zh'})));
  socket.addEventListener('message', ({data}) => {
    let frame;
    try { frame = JSON.parse(data); } catch { finish('failed'); return; }
    if (frame.id === id) finish(frame.type === 'screen' ? 'done' : 'failed', frame);
  });
  socket.addEventListener('close', () => finish('failed'));
}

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
  replaceSelectOptions(selector, option('', '未分类'), ...Object.entries(sectorNames).map(([key, label]) => option(key, label)));
  selector.value = stock?.sector ?? (Object.hasOwn(sectorNames, poolSector) ? poolSector : '');
  $('stock-dialog').showModal();
  if (stock) selector.focus();
}

function addStock(stock) {
  const stocks = account().stocks;
  if (stocks.some((item) => item.symbol === stock.symbol)) return false;
  if (stocks.length >= 20) {
    notify('每个账户最多保存 20 只自选股。');
    return false;
  }
  stocks.push(stock);
  if (!persist()) {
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

function saveStock(event) {
  event.preventDefault();
  const {symbol, sector} = event.currentTarget.elements;
  if (stockBeingEdited) {
    stockBeingEdited.sector = sector.value;
    persist();
    renderPool();
    $('stock-dialog').close();
    return;
  }
  const key = resolveStock(symbol.value);
  if (!key || account().stocks.some((item) => item.symbol === key)) {
    $('stock-error').textContent = key ? '该股票已在当前账户的自选列表中。' : '请输入有效股票代码或板块股票名。';
    return;
  }
  if (addStock({symbol: key, sector: sector.value, name: preferredName(key)})) $('stock-dialog').close();
  else $('stock-error').textContent = '当前账户已达到 20 只自选股上限。';
}

function removeStock(symbol) {
  account().stocks = account().stocks.filter((item) => item.symbol !== symbol);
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

const tracking = createTracking({getAccount: () => workspace.active, isVisible: () => activeView === 'research',
  el, button, renderIcons,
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
        {id: runId, role: 'assistant', content: result.report, status: 'done', mode: 'rules',
          completedAt: new Date(run.finished_at).toISOString(), scope: result.scope, records: result.records,
          skill: result.skill, artifact: result.artifact, resolvedSymbols: task.symbols, channelConfig: task.sources,
          trackingState: trackingStatus(run.status)});
      persist();
      renderThreads();
    }
    chooseView('research', {runId, focus: true});
  },
});

const paper = createPaper({account, quotes, quotesEnabled: () => workspace.sources.quotes, preferredName, el, button, renderIcons,
  resubscribe: () => { if (['paper', 'detail', 'overview'].includes(activeView)) subscribe(); },
  openStock: openStockDetail,
  onSnapshot(owner, snapshot) {
    $('paper-agent-research').disabled = !snapshot?.positions.length;
    marketOverview.setPortfolio(owner, snapshot);
    if (activeView === 'detail') stockDetail.update();
    const key = JSON.stringify([owner, paper.symbols()]);
    if (key !== paperScopeKey) {
      paperScopeKey = key;
      renderScope();
      $('station-prompts').querySelector('[data-station-scope="paper"]').hidden = !paper.symbols().length;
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
    workspace.activeThreads[workspace.active] = run.thread.id;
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
  catalog, persist, el, option, button, renderIcons, showEvidence: renderLedger,
  openConversation,
  openRun: ({turn}) => chooseView('research', {runId: turn.id, focus: true}),
  openFollowup(node, scope) {
    const summary = node.kind === 'run' ? '继续复核：' + node.title : node.kind === 'stock'
      ? '分析 ' + displayTicker(node.symbol) + ' 的多周期趋势与放量突破' : '复核选股分支：' + node.title;
    const material = [node.note, node.run?.turn?.content].filter(Boolean).join('\n\n');
    preparePageDraft({kind: 'mind', title: node.title, text: material, symbols: scope.symbols, question: summary, scopeKey: 'mind',
      prepare() { mindDraft = {id: node.id, title: node.title, scope: {...scope, mind_pool: true}}; }});
  },
  openPaper(symbol, node) {
    chooseView('paper');
    paper.openFill(symbol, {id: node.id, title: node.title, symbol});
  },
});

function setRuntimeAgent(agent) {
  activeAgent = agent;
  const label = $('dock-agent-name');
  label.textContent = agent.name;
  label.title = agent.name + ' · 版本 ' + agent.revision;
}

function setRuntimeRoute(route, name) {
  activeRoute = route;
  engineLabel = route?.provider === 'rules' ? '本地规则研究' : route ? (route.model || name) : '研究模式不可用';
  const label = $('dock-model-name');
  label.textContent = !route?.base_url ? engineLabel : [name, new URL(route.base_url).host].join(' · ');
  label.title = route?.base_url ? route.base_url : label.textContent;
  stationBrief.setModel(route ? {id: route.provider, model: route.model, name} : null);
  updateRunChrome();
}

function currentResearchRuntime() {
  if (!activeRoute || (activeRoute.model && !activeAgent)) return null;
  return {...activeRoute, agent_revision: activeRoute.model ? activeAgent.revision : null};
}

async function refreshResearchRuntime() {
  try {
    const response = await fetch('/api/agent/runtime', {cache: 'no-store', signal: AbortSignal.timeout(7000)});
    if (!response.ok) return;
    const {agent, route, provider_name: providerName} = await response.json();
    setRuntimeAgent(agent);
    setRuntimeRoute(route, providerName);
  } catch { /* Preserve the last visible connection until the backend responds. */ }
}

const modelSettings = createModelSettings(option, (model) => {
  setRuntimeRoute(model ? {provider: model.id, model: model.model, base_url: model.saved_url} : null, model?.name);
});

const agentWorkbench = createAgentWorkbench({el, button, useSkill,
  onAgent({name, revision}) { setRuntimeAgent({name, revision}); },
  openSkills: () => chooseView('skills', {focus: true}),
  openImport() {
    chooseView('settings');
    $('skill-import-title').focus();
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

const stationBrief = createStationBrief({workspace, account, el, button, option, preferredName,
  openStock: openStockDetail, openMind: openMindStock, openFill: (fillId) => chooseView('paper', {fillId}),
  runtime: currentResearchRuntime, refreshRuntime: refreshResearchRuntime,
  openResearch(report, symbols) {
    const title = report.kind === 'pre' ? '盘前观察计划' : '盘后复盘';
    const day = report.session_day || report.generated_at.slice(0, 10);
    const conditions = report.kind === 'pre' ? report.conditions : report.comparison?.checks;
    const relevant = (conditions ?? []).filter(({symbol}) => symbols.includes(symbol)).slice(0, 18);
    const lines = relevant.map(({symbol, code, threshold, basis_day, status}) => [displayTicker(symbol),
      {upper: '价格上沿', lower: '价格下沿', volume: '放量阈值'}[code] ?? code, threshold,
      status ? {triggered: '已触发', pending: '待跟踪', unverified: '未核实'}[status] : basis_day].filter((value) => value != null).join(' · '));
    preparePageDraft({kind: 'station', title: `${day} ${title}`, text: lines.join('\n'), symbols,
      question: `复核这份${title}的观察条件，列出需要继续跟踪的证据。`});
  },
});

const marketOverview = createMarketOverview({workspace, account, quotes, catalog, preferredName, el, button,
  openStock: openStockDetail,
  openReport: (runId) => chooseView('research', {runId, focus: true}),
  openPool(sector) {
    poolSector = sector;
    setPool('trending');
    chooseView('stocks');
  },
});

const stockDetail = createStockDetail({workspace, account, quotes, catalog, preferredName, el, button, renderIcons,
  openReport: (runId) => chooseView('research', {runId, focus: true}), openMind: openMindStock, openResearch: researchStock,
  openChanResearch: (context) => researchStock(context.symbol, context),
  openTrade: (symbol, side) => paper.openFill(symbol, null, side, {fromStock: true}), paperPosition: paper.position,
  addWatch(symbol) {
    const sector = Object.keys(catalog).find((key) => catalog[key].some((stock) => stock.symbol === symbol)) ?? '';
    return addStock({symbol, sector, name: preferredName(symbol)});
  },
});

const marketCatalog = createMarketCatalog({account, el, option, button, persist, openStock: openStockDetail,
  quotes, priceText, changeText, changeSign,
  openPool: setPool,
  changed() { renderScope(); subscribe(); },
  research(group) {
    if (!group?.stocks.length) return;
    const scopeKey = 'portfolio:' + group.id;
    preparePageDraft({kind: 'portfolio', title: group.name, symbols: composerScope(scopeKey).symbols, scopeKey,
      question: `研究「${group.name}」中的标的，各市场按自身交易日和币种呈现，列出需要复核的条件。`});
  },
  researchCatalog({title, symbols, total}) {
    preparePageDraft({kind: 'catalog', title, symbols, text: `目录筛选共 ${total} 条，本次使用当前页样本。`,
      question: '比较这组证券最近可核实的走势，列出值得继续研究的条件。'});
  },
});

const researchSpace = createResearchSpace({workspace, catalog, el, option, persist, showEvidence: renderLedger, revealEvidence,
  reviewReport({title, text, symbols}) {
    preparePageDraft({kind: 'report', title, text, symbols,
      question: '复核附带报告中的论点、证据和待验证事项。'});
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

for (const item of document.querySelectorAll('[data-view]')) {
  item.addEventListener('click', () => chooseView(item.dataset.view, {focus: true}));
}
for (const item of document.querySelectorAll('[data-dock-pane]')) {
  item.addEventListener('click', () => showResearchPane(item.dataset.dockPane));
}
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
  symbols: composerScope('account').symbols, scopeKey: 'account', question: '比较当前自选股的近期量价并列出观察条件。'}));
$('pool-agent-research').addEventListener('click', () => preparePageDraft({kind: 'watchlist',
  title: (poolView === 'watch' ? '自选' : poolView === 'recommended' ? '推荐样本' : '热门样本') + (sectorNames[poolSector] ? ' · ' + sectorNames[poolSector] : ''),
  symbols: poolCandidates().rows.map(({symbol}) => symbol), question: '复核当前列表标的的量价与数据缺口。'}));
$('paper-agent-research').addEventListener('click', () => preparePageDraft({kind: 'paper', title: '模拟持仓标的',
  symbols: paper.symbols(), scopeKey: 'paper', text: '本次只包括持仓标的代码。', question: '复核这些模拟持仓的公开行情和待验证风险。'}));
$('detail-back').addEventListener('click', () => chooseView(detailReturn, {focus: true}));
$('overview-search').addEventListener('submit', (event) => {
  event.preventDefault();
  const input = $('overview-symbol');
  const symbol = resolveStock(input.value);
  $('overview-feedback').textContent = symbol ? '' : '请输入有效代码，或使用已知的自选股与板块股票名称。';
  if (symbol) openStockDetail(symbol);
});
$('settings-open').addEventListener('click', () => chooseView('settings', {focus: true}));
for (const [button, heading] of [['dock-agent-settings', 'agent-settings-title'], ['dock-model-settings', 'model-settings-title']]) {
  $(button).addEventListener('click', () => { chooseView('settings'); $(heading).focus(); });
}
for (const jump of document.querySelectorAll('[data-settings-jump]')) {
  jump.addEventListener('click', () => $(jump.dataset.settingsJump).focus());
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
  const selection = poolView !== 'watch' ? 'sector:' + poolSector
    : poolSector === 'all' ? 'account' : 'watch-sector:' + poolSector;
  openScreeningTemplates(selection);
});
$('skill-clear').addEventListener('click', () => {
  selectSkill(null);
  $('skills-dialog').close();
});
$('new-thread').addEventListener('click', () => {
  setChartDraft(null);
  setPageDraft(null);
  if (!thread() || thread().turns.length) newThread();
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
$('motion-toggle').addEventListener('click', () => { setPaused(!workspace.paused); persist(); });
motionPreference.addEventListener('change', () => setPaused(workspace.paused));

fetch('/api/catalog').then((response) => response.ok ? response.json() : null).then((data) => {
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
setupStationPrompts();
renderWorkspace();
if (location.hash === '#station-briefs') chooseView('briefs');
addEventListener('hashchange', () => {
  if (location.hash === '#station-briefs') chooseView('briefs', {focus: true});
  else if (activeView === 'briefs' && (history.state?.briefReturn || !location.hash)) {
    chooseView(history.state?.briefReturn || 'overview', {focus: true});
  }
});
paper.refresh({quiet: true});
modelSettings.refresh({automatic: false});
agentWorkbench.refreshSkills();
agentWorkbench.loadEditor();
if (activeView === 'overview') loadScene();
connectFeeds();
setPaused(workspace.paused);

function showSceneFailure(failed) {
  $('scene-fallback').hidden = !failed;
  $('motion-toggle').hidden = failed;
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
