// Research conversation rendering: chart/page context drafts, turn rendering,
// evidence ledger and the chat scroll wiring. Extracted from main.js unchanged
// in behavior. Scope selection lives in research-scope.js.
import {assistantExamples} from './assistant-context.js';
import {displayTicker, evidenceChannels, evidenceUrl, normalizeTicker, channelNames} from './state.js';
import {runTime} from './research-state.js';
import {stockNode, runNode} from './mind-state.js';
import {reportSource} from './report-format.js';
import {providerLabel} from './data-sources-view-model.js';
import {renderIcons} from './icons.js';
import {chanLayerNames} from './chart-chan.js';
import {slidingSelection} from './research-controls.js';
import {$, el, icon, button, empty} from './dom.js';
import {workspace, account, thread, lastRun, uuid, persist, preferredName} from './workspace-state.js';
import {chooseView, focusResearch, showResearchPane, renderWorkspace, renderThreads, activeView, mindDraft, researchDetailSymbol, selectedSkill, questionDrafts, ledgerRun, setLedgerRun, activeResearch, setResearchDetailSymbol, setMindDraft, workspaceModules, updateMarket} from './navigation.js';
import {updateRunChrome, startResearch} from './research-run.js';
import {openModelSettings, revealEvidence} from './navigation.js';
import {setMarket, marketFor} from './market-scope.js';
import {renderScope, updateScope, refreshScreeningTools, selectSkill, openScreeningTemplates, useSkill, openSkills, persistCatalog, pullAssistantPortfolios} from './research-scope.js';
export {renderScope, updateScope, refreshScreeningTools, selectSkill, openScreeningTemplates, useSkill, openSkills, persistCatalog, pullAssistantPortfolios};

export let suggestedQuestion = '';
export let chartDraft;
export let pageDraft;

export function setChartDraft(context) {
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

export function setPageDraft(context, scopeKey, sourceNode) {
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

export function suggestQuestion(question) {
  const field = $('prompt');
  if (!field.value.trim() || field.value.trim() === suggestedQuestion) {
    field.value = question;
    suggestedQuestion = question;
  }
}

// Returning to another chat or account should also return to its own question.
export function switchQuestionContext(change) {
  const key = () => JSON.stringify([workspace.active, thread()?.id ?? null]);
  const field = $('prompt');
  if (field.value) questionDrafts.set(key(), {text: field.value, suggestedQuestion});
  else questionDrafts.delete(key());
  change();
  const draft = questionDrafts.get(key());
  field.value = draft?.text ?? '';
  suggestedQuestion = draft?.suggestedQuestion ?? '';
}

export function preparePageDraft({kind, title, text = '', rows, symbols = rows?.map(row => row.symbol), question, scopeKey = 'auto', prepare, sourceNode, briefId}) {
  const scope = [...new Set(symbols.filter((symbol) => typeof symbol === 'string').map(normalizeTicker).filter(Boolean))].slice(0, rows ? 6 : 6);
  const material = text.trim().slice(0, 3000);
  if (!scope.length && !(['report', 'mind'].includes(kind) && material)) return;
  setChartDraft(null);
  setPageDraft(null);
  if (!thread() || thread().turns.length) newThread();
  setMindDraft(undefined);
  setResearchDetailSymbol(undefined);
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

export function researchStock(symbol, context) {
  if (!context) {
    preparePageDraft({kind: 'stock', title: preferredName(symbol) || displayTicker(symbol), symbols: [symbol],
      question: `分析 ${displayTicker(symbol)} 的行情、量价与需要复核的条件。`, scopeKey: 'stock:' + symbol,
      prepare() { setResearchDetailSymbol(symbol); }});
    return;
  }
  setChartDraft(null);
  setPageDraft(null);
  if (!thread() || thread().turns.length) newThread();
  setMindDraft(undefined);
  setResearchDetailSymbol(symbol);
  selectSkill(null);
  renderScope();
  $('scope').value = 'stock:' + symbol;
  suggestQuestion(`复核 ${displayTicker(symbol)} 的缠论识别结果，解释当前结构与待验证条件。`);
  setChartDraft(context);
  updateScope();
  refreshScreeningTools();
  focusResearch();
}

export function formatThread(name) {
  return name.replace(/\s+/g, ' ').slice(0, 48);
}

export function newThread() {
  setChartDraft(null);
  setPageDraft(null);
  const next = {id: uuid(), account: workspace.active, title: '新研究', turns: [], symbols: []};
  workspace.threads.unshift(next);
  workspace.activeThreads[workspace.active] = next.id;
  setMindDraft(undefined);
  setResearchDetailSymbol(undefined);
  persist();
  $('scope').value = 'auto';
  renderThreads();
  renderConversation({follow: true});
  renderLedger(null);
  return next;
}

export function openMindStock(symbol) {
  setMarket(marketFor(symbol));
  chooseView('mind', {nodeId: stockNode(symbol)});
}

export function turnStatus(turn) {
  if (turn.status === 'running') return turn.stage === 'writing' ? '正在整理结论'
    : turn.datasetName ? '正在计算导入数据' : turn.pageContext?.kind === 'ranked' ? '正在核对排名与财报' : '正在读取腾讯财经';
  if (turn.status === 'interrupted') return '研究已中断';
  if (turn.status === 'stopped') return '已停止';
  if (turn.status === 'failed') return turn.error || '研究请求未完成';
  if (turn.status === 'done' && !turn.content) return '没有收到研究正文';
  return '';
}

// Lucian UX/UI Prompt #453/#454 · MIT © 2026 Seokwoooo · https://lucianlabs.dev/uxui-prompt/
export function researchProgress(turn, status, open) {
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

export function renderTurn(turn, index, progressOpen) {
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

export function renderConversation({follow = followingLatest, resultId} = {}) {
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

export function updateStream(turn) {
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

const evidenceFilters = $('evidence-filters');
const evidenceOptions = [...evidenceFilters.querySelectorAll('button')];
const syncEvidenceIndicator = slidingSelection(evidenceFilters, '[aria-pressed="true"]');
let evidenceKind = 'all';
export function setEvidenceFilter(next) {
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

export function renderLedger(run = lastRun()) {
  if (run?.id !== ledgerRun?.id) evidenceKind = 'all';
  setLedgerRun(run);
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

export function openConversation(run) {
  if (run) {
    setChartDraft(null);
    setPageDraft(null);
    switchQuestionContext(() => { workspace.activeThreads[workspace.active] = run.thread.id; });
    setMindDraft(undefined);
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