// Research run lifecycle: sending a question over the chat websocket, handling
// streamed stages/evidence/deltas, finishing runs and keeping the composer chrome
// in sync. Extracted from main.js unchanged in behavior.
import {researchHeaders} from './identity.js';
import {channelNames} from './state.js';
import {$} from './dom.js';
import {workspace, uuid, persist, notify, wsUrl, scopeAccount} from './workspace-state.js';
import {activeView, activeResearch, setActiveResearch, mindDraft, selectedSkill, chartDraft, pageDraft, suggestedQuestion, setSuggestedQuestion, ledgerRun, renderScope, renderConversation, renderLedger, updateStream, refreshScreeningTools, updateScope, formatThread, newThread, showResearchPane, openModelSettings, workspaceModules, updateScene} from './navigation.js';

export let activeRoute;
export let activeAgent;
export function setActiveAgent(agent) { activeAgent = agent; }

export function setRuntimeRoute(route, name) {
  activeRoute = route;
  workspaceModules.stationBrief.setModel(route ? {id: route.provider, model: route.model, name} : null);
  updateRunChrome();
}

export function currentResearchRuntime() {
  if (!activeRoute || (activeRoute.model && !activeAgent)) return null;
  return {...activeRoute, agent_revision: activeRoute.model ? activeAgent.revision : null};
}

export async function refreshResearchRuntime() {
  try {
    const response = await fetch('/api/agent/runtime', {headers: researchHeaders(), cache: 'no-store', signal: AbortSignal.timeout(7000)});
    if (!response.ok) return;
    const {agent, route, provider_name: providerName} = await response.json();
    activeAgent = agent;
    setRuntimeRoute(route, providerName);
  } catch { /* Preserve the last visible connection until the backend responds. */ }
}

export function updateRunChrome() {
  for (const retry of $('conversation').querySelectorAll('[data-replay]')) {
    retry.disabled = Boolean(activeResearch);
  }
  $('stop').hidden = !activeResearch;
  $('send').disabled = Boolean(activeResearch) || !$('prompt').value.trim();
  const runningHere = activeResearch && activeResearch.thread === workspaceModules.thread();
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

export function startResearch(raw, {skillId = selectedSkill, scope, preserveDraft = false, screeningPlan, mindParent,
  chartContext = preserveDraft ? null : chartDraft, pageContext = preserveDraft ? null : pageDraft?.context,
  briefId = preserveDraft ? null : pageDraft?.briefId} = {}) {
  const question = raw.trim();
  if (!question || activeResearch) return;
  const skill = workspaceModules.skills.get(skillId);
  const screening = workspaceModules.screeningDraft($('prompt').value, skillId, workspaceModules.skills);
  if ((chartContext || pageContext) && (skill || screening || /^[/\$]/.test(question))) {
    $('composer-alert').textContent = '附带页面材料时，请使用普通问题，或先移除材料。';
    return;
  }
  const plan = screening ? screeningPlan ?? (preserveDraft ? workspaceModules.defaultPlan : workspaceModules.planEditor.value()) : null;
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
  const chosen = chartContext ? {symbols: [chartContext.symbol]} : pageContext ? {symbols: pageContext.symbols} : scope ?? workspaceModules.composerScope(selection);
  const current = workspaceModules.thread() ?? newThread();
  $('scope').value = selection;
  const history = current.turns.filter((turn) => !turn.datasetName && turn.content && (turn.role === 'user' || turn.status === 'done'))
    .slice(-8).map(({role, content}) => ({role, content: content.slice(0, 600)}));
  const imported = file ? {datasetName: file.name} : {};
  const prompt = {id: uuid(), role: 'user', content: question, ...imported};
  const response = {id: uuid(), market: workspaceModules.selectedMarket, role: 'assistant', content: '', status: 'running', stage: 'observing', records: [],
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
    workspaceModules.setChartDraft(null);
    workspaceModules.setPageDraft(null);
    $('prompt').value = '';
    setSuggestedQuestion('');
    refreshScreeningTools();
    if (pageContext) updateScope();
    workspaceModules.planEditor.reset();
  }
  const socket = file ? null : new WebSocket(wsUrl('/ws/chat'));
  const controller = file ? new AbortController() : null;
  const run = {close: () => { controller?.abort(); socket?.close(); },
    response, thread: current, timer: null, animation: 0};
  setActiveResearch(run);
  persist();
  if (activeView === 'mind') workspaceModules.mindMap.refresh();
  workspaceModules.renderThreads();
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
      if (workspaceModules.thread() === current && !$('prompt').value) {
        $('prompt').value = question;
        refreshScreeningTools();
        if (plan) workspaceModules.planEditor.reset(plan);
      }
      const message = error instanceof TypeError || error instanceof SyntaxError ? '无法读取研究结果。请检查本地连接后重试。' : error.message;
      finishResearch(run, 'failed', message);
    });
    return;
  }
  const sources = {...workspace.sources};
  socket.addEventListener('open', () => socket.send(JSON.stringify({
    type: 'ask', id: response.id, viewer: workspaceModules.researchViewer(), message: question, locale: 'zh', history, events: true, artifacts: true,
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
        if (workspaceModules.thread() === current) {
          renderScope();
          renderConversation();
        }
        persist();
        break;
      case 'evidence':
        response.records = Array.isArray(frame.records) ? frame.records : [];
        if (workspaceModules.thread() === current && ledgerRun === response) renderLedger(response);
        persist();
        break;
      case 'artifact':
        response.artifact = frame.artifact;
        break;
      case 'delta':
        response.content += frame.text ?? '';
        if (response.content && response.stage !== 'writing') {
          response.stage = 'writing';
          if (workspaceModules.thread() === current) renderConversation();
        }
        if (!run.animation) run.animation = requestAnimationFrame(() => {
          run.animation = 0;
          if (workspaceModules.thread() === current) updateStream(response);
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

export function finishResearch(run, status, error) {
  if (activeResearch !== run) return;
  setActiveResearch(undefined);
  clearTimeout(run.timer);
  cancelAnimationFrame(run.animation);
  run.close();
  run.response.status = status;
  run.response.error = error;
  if (status === 'done') run.response.completedAt = new Date().toISOString();
  persist();
  if (run.thread.account === workspace.active) {
    if (activeView === 'overview') workspaceModules.marketOverview.refresh();
    if (activeView === 'research') workspaceModules.researchSpace.refresh();
    if (activeView === 'mind') workspaceModules.mindMap.refresh();
  }
  // Re-render the conversation whenever the finished run belongs to the thread now on screen,
  // even when the user switched threads mid-stream: the final assistant turn then re-renders
  // through renderTurn, which mounts the markdown-content node and triggers renderMarkdown.
  if (workspaceModules.thread()?.turns.includes(run.response)) {
    const screening = status === 'done' && run.response.skill?.id === 'firewatcher-stock-screening';
    renderConversation({follow: workspaceModules.followingLatest, resultId: screening && workspaceModules.followingLatest ? run.response.id : undefined});
    if (ledgerRun === run.response) renderLedger(run.response);
  }
  updateRunChrome();
}