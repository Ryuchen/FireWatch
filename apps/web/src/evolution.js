import { $, el, icon, button, option } from './dom.js';
import {renderIcons} from './icons.js';
import {clientId} from './tracking.js';
import {createStockCapsulePicker, symbolResolve, symbolSearch} from './stock-capsules.js';
import {universeCapsuleItems} from './stock-capsule-model.js';
import {
  campaignProgress, campaignStatusMeta, failureModeLabel, formatNumber, formatPct, gateSummary,
  generatorLabel, groupByGeneration, hypothesisStatusMeta, modeMeta, roleTraceLabel, specChips, stageLabel,
  traceKindLabel, traceSummaryLabel,
} from './evolution-view-model.js';

const GATE_INPUTS = [
  ['min_oos_trades', '最少样本外平仓笔数', 'number', 0, 1000, 1],
  ['min_oos_return_pct', '最低样本外收益%', 'number', -100, 100, 0.5],
  ['min_oos_sharpe', '最低样本外 Sharpe', 'number', -5, 10, 0.1],
  ['max_oos_drawdown_pct', '最大样本外回撤%', 'number', 1, 100, 0.5],
  ['min_robust_positive_ratio', '邻域正收益占比(0~1)', 'number', 0, 1, 0.05],
  ['min_stress_return_pct', '双倍成本后最低收益%', 'number', -100, 100, 0.5],
  ['shadow_min_return_pct', '留出影子窗最低收益%', 'number', -100, 100, 0.5],
];

export function createEvolution({getAccount, accountStocks, isVisible, openBacktest, openPaper}) {
  const view = $('evolution-view');
  const feedback = $('evolution-feedback');
  const listNode = $('evolution-campaigns');
  const detailNode = $('evolution-detail');
  const createPanel = $('evolution-create-panel');
  const form = $('evolution-form');
  let campaigns = [];
  let defaults = null;
  let roles = [];
  let selectedId = null;
  let detail = null;
  let loading = false;
  let detailLoading = false;
  let creating = false;
  let deleteBusy = false;
  const traceCache = new Map();
  const openTraceIds = new Set();

  function announce(message, error = false) {
    feedback.textContent = message || '';
    feedback.dataset.error = String(Boolean(error));
  }

  async function apiFetch(url, {method = 'GET', body, timeout = 180000, offlineMessage}) {
    const client = clientId(true);
    const headers = {};
    if (client) headers['X-FireWatch-Client'] = client;
    if (body !== undefined) headers['Content-Type'] = 'application/json';
    let response, data;
    try {
      response = await fetch(url, {
        method, headers, body: body !== undefined ? JSON.stringify(body) : undefined,
        cache: 'no-store', signal: AbortSignal.timeout(timeout),
      });
      data = await response.json().catch(() => ({}));
    } catch {
      throw new Error(offlineMessage || '无法连接进化实验服务，请确认本地后端已更新并启动。');
    }
    if (!response.ok) throw new Error(typeof data.detail === 'string' ? data.detail : '请求未完成。');
    return data;
  }

  async function request(path = '/overview', {method = 'GET', body} = {}) {
    const params = new URLSearchParams({account: getAccount()});
    return apiFetch('/api/evolution' + path + '?' + params, {method, body});
  }

  function badge(text, tone = 'muted') {
    const node = el('span', 'evo-badge', text);
    node.dataset.tone = tone;
    return node;
  }

  function emptyBox(text) {
    return el('p', 'evo-empty', text);
  }

  function renderRoles() {
    const wrap = $('evolution-roles');
    const modelBox = $('evolution-model-status');
    const configured = roles.every(role => role.effective_mode === 'react_ai');
    modelBox.textContent = configured
      ? '5 个角色全部为 AI 驱动 ReAct · 模型已配置'
      : '全部角色均为 AI 驱动 ReAct · 未配置模型前无法启动（不会用代码模拟冒充 AI）';
    modelBox.dataset.mode = configured ? 'model' : 'fallback';
    const cards = roles.map(role => {
      const card = el('div', 'evo-role-card');
      const head = el('div', 'evo-role-head');
      const mm = modeMeta(role.effective_mode);
      head.append(el('strong', '', role.name), badge(mm.label, mm.tone));
      const controls = el('div', 'evo-role-controls');
      const effortTag = el('span', 'evo-muted', '推理强度');
      const select = el('select', 'evo-role-effort');
      select.setAttribute('aria-label', role.name + '推理强度');
      for (const [value, text] of [['high', 'high'], ['medium', 'medium'], ['low', 'low']]) {
        const opt = option(value, text);
        if (value === role.reasoning_effort) opt.selected = true;
        select.append(opt);
      }
      select.addEventListener('change', () => saveRole(role.id, {reasoning_effort: select.value, use_model: true}));
      controls.append(effortTag, select);
      card.append(head, el('p', 'evo-role-desc', role.description), controls);
      return card;
    });
    wrap.replaceChildren(...cards);
  }

  async function saveRole(roleId, payload) {
    try {
      const data = await request(`/roles/${encodeURIComponent(roleId)}`, {method: 'PUT', body: payload});
      roles = data.roles ?? roles;
      renderRoles();
      announce('角色推理强度已保存。');
    } catch (error) {
      announce(error.message, true);
      await loadOverview({quiet: true});
    }
  }

  function renderCampaignList() {
    if (!campaigns.length) {
      listNode.replaceChildren(emptyBox('还没有进化计划。点击「新建进化」设定研究目标与股票池。'));
      return;
    }
    const nodes = campaigns.map(camp => {
      const meta = campaignStatusMeta(camp.status);
      const btn = button('', 'evo-campaign-item' + (camp.id === selectedId ? ' is-active' : ''), null, () => selectCampaign(camp.id));
      const top = el('div', 'evo-campaign-top');
      top.append(el('span', 'evo-campaign-goal', camp.goal), badge(meta.label, meta.tone));
      const sub = el('small', '', `第 ${camp.completed_generations}/${camp.config.max_generations} 代 · ${camp.start} → ${camp.end}`);
      btn.append(top, sub);
      btn.setAttribute('aria-pressed', String(camp.id === selectedId));
      btn.setAttribute('aria-label', camp.goal);
      return btn;
    });
    listNode.replaceChildren(...nodes);
  }

  function renderKpis() {
    const counts = detail?.summary_counts;
    $('evo-kpi-total').textContent = detail ? String(counts.total) : '—';
    $('evo-kpi-passed').textContent = detail ? `${counts.gate_passed}/${counts.total}` : '—';
    $('evo-kpi-deployed').textContent = detail ? String(counts.deployed) : '—';
    const hyps = detail?.hypotheses ?? [];
    const champ = hyps.find(h => h.is_champion);
    $('evo-kpi-champion').textContent = champ?.run?.gate ? String(champ.run.gate.score) : '—';
  }

  function traceItemNode(t, campaignId) {
    const tid = t.id;
    const details = el('details', 'react-trace-details');
    details.dataset.traceId = tid;
    const summary = el('summary', 'react-trace-summary', traceSummaryLabel(t) + ` · ${t.model?.model || '未知模型'}`);
    const body = el('div', 'react-trace-body');
    details.append(summary, body);

    const fillBody = () => {
      body.replaceChildren();
      const full = traceCache.get(tid);
      if (!full) {
        body.append(el('p', 'react-step-thought', '正在加载完整 ReAct 轨迹…'));
        return;
      }
      if (full.error) body.append(el('p', 'react-step-err', full.error));
      for (const step of full.trace || []) {
        const item = el('div', 'react-step');
        item.append(el('div', 'react-step-head', `步骤 ${step.step} · ${traceKindLabel(step.kind)}${step.action ? ' ' + step.action : ''}（${step.ms ?? 0}ms）`));
        if (step.thought) item.append(el('p', 'react-step-thought', '思考：' + step.thought));
        if (step.arguments && Object.keys(step.arguments).length) item.append(el('p', 'react-step-code', '参数：' + JSON.stringify(step.arguments).slice(0, 360)));
        if (step.observation_preview) item.append(el('p', 'react-step-obs', '观察：' + step.observation_preview));
        if (step.error) item.append(el('p', 'react-step-err', '错误：' + step.error));
        body.append(item);
      }
    };

    details.addEventListener('toggle', () => {
      if (details.open) {
        openTraceIds.add(tid);
        if (!traceCache.has(tid)) {
          fillBody();
          request(`/campaigns/${encodeURIComponent(campaignId)}/traces/${encodeURIComponent(tid)}`)
            .then(full => { traceCache.set(tid, full); if (details.isConnected) fillBody(); })
            .catch(error => { if (details.isConnected) { body.replaceChildren(el('p', 'react-step-err', error.message)); } });
        } else {
          fillBody();
        }
      } else {
        openTraceIds.delete(tid);
      }
    });
    if (openTraceIds.has(tid)) {
      details.open = true;
      fillBody();
    }
    return details;
  }

  function buildHypothesisCard(hyp, genById) {
    const card = el('article', 'evo-node');
    card.dataset.hypothesisId = hyp.id;
    if (hyp.is_champion) card.dataset.champion = 'true';
    const st = hypothesisStatusMeta(hyp);
    const head = el('div', 'evo-node-head');
    head.append(el('strong', '', `G${hyp.generation} · #${hyp.seq}`), badge(st.label, st.tone));
    if (hyp.is_champion) head.append(badge('当前冠军', 'accent'));
    const parentLine = el('div', 'evo-node-parent');
    if (hyp.parent_id && genById.get(hyp.parent_id)) {
      const parent = genById.get(hyp.parent_id);
      const link = button(`父代 G${parent.generation} · #${parent.seq}`, 'evo-link-btn', null, () => {
        const target = detailNode.querySelector(`[data-hypothesis-id="${parent.id}"]`);
        if (target) {
          target.scrollIntoView({behavior: 'smooth', block: 'nearest'});
          target.dataset.flash = 'true';
          setTimeout(() => delete target.dataset.flash, 1400);
        }
      });
      parentLine.append(document.createTextNode('来源 '), link, document.createTextNode(` · ${generatorLabel(hyp)}`));
    } else {
      parentLine.textContent = `根假设 · ${generatorLabel(hyp)}`;
    }
    const chips = el('div', 'evo-chips');
    for (const chip of specChips(hyp.spec)) chips.append(el('span', 'evo-chip', chip));
    const thesis = el('p', 'evo-node-thesis', hyp.thesis);

    card.append(head, parentLine, thesis, chips);
    if (hyp.critic && (hyp.critic.verdict === 'reject' || hyp.critic.warnings?.length)) {
      const criticBox = el('div', 'evo-critic-box');
      if (hyp.critic.verdict === 'reject') criticBox.append(el('strong', '', '红队否决：'), el('span', '', (hyp.critic.veto_reasons ?? []).join('；')));
      else if (hyp.critic.warnings?.length) criticBox.append(el('span', '', '提示：' + hyp.critic.warnings[0]));
      card.append(criticBox);
    }

    if (hyp.run) {
      const metrics = hyp.run.metrics ?? {};
      const oos = metrics.oos?.stats, shadow = metrics.shadow?.stats;
      const statsLine = el('p', 'evo-node-stats');
      if (oos) statsLine.textContent = `样本外 ${formatPct(oos.return_pct)} · 回撤 ${formatPct(oos.drawdown_pct)} · 平仓 ${formatNumber(oos.sells)} 笔 · 留出 ${formatPct(shadow?.return_pct)}`;
      else statsLine.textContent = gateSummary(hyp.run);
      card.append(statsLine);
      if (hyp.run.gate) card.append(el('small', 'evo-gate-note', gateSummary(hyp.run)));
    }

    const hTraces = (detail?.traces ?? []).filter(t => t.hypothesis_id === hyp.id);
    if (hTraces.length) {
      const traceWrap = el('div', 'react-hyp-traces');
      for (const t of hTraces) traceWrap.append(traceItemNode(t, detail.campaign.id));
      card.append(traceWrap);
    }

    const actions = el('div', 'evo-node-actions');
    if (hyp.backtest_run_id) {
      actions.append(button('查看回测', 'button', 'activity', () => openBacktest(hyp.backtest_run_id)));
    }
    if (hyp.status === 'gate_passed' && !hyp.paper_strategy_id) {
      actions.append(button('确认晋级模拟盘', 'button button-accent', null, () => promoteHypothesis(hyp.id)));
    }
    if (hyp.paper_strategy_id) {
      actions.append(button('去模拟盘查看', 'button', null, openPaper));
    }
    if (actions.childNodes.length) card.append(actions);
    return card;
  }

  function renderDetail() {
    renderKpis();
    if (!detail) {
      detailNode.replaceChildren(emptyBox('从左侧选择进化计划，或点击「新建进化」开始一轮假设自我迭代。'));
      return;
    }
    const {campaign} = detail;
    const meta = campaignStatusMeta(campaign.status);
    const prog = campaignProgress(campaign);
    const frag = document.createDocumentFragment();

    const header = el('section', 'evo-panel');
    const top = el('div', 'evo-detail-top');
    const titleBox = el('div', '');
    titleBox.append(el('h2', '', campaign.goal));
    titleBox.append(el('p', 'evo-muted', `区间 ${campaign.start} → ${campaign.end} · ${campaign.symbols.length} 只 A 股 · 已完成 ${prog.done}/${prog.max} 代 · ${stageLabel(campaign.stage)}`));
    const universeItems = universeCapsuleItems(campaign);
    const capsuleRow = el('div', 'stock-capsule-row');
    capsuleRow.title = '股票池（大写代码）';
    for (const item of universeItems) {
      const chip = el('span', 'stock-capsule stock-capsule-static');
      chip.append(el('span', 'stock-capsule-text', item.name), el('small', 'stock-capsule-code', item.code));
      capsuleRow.append(chip);
    }
    titleBox.append(el('p', 'evo-muted', '股票池（胶囊）'), capsuleRow);
    const badges = el('div', 'evo-detail-badges');
    badges.append(badge(meta.label, meta.tone));
    badges.append(badge(campaign.config.auto_deploy ? '自动晋级模拟' : '人工确认晋级', campaign.config.auto_deploy ? 'accent' : 'muted'));
    top.append(titleBox, badges);
    const barTrack = el('div', 'evo-progress-track');
    const fill = el('div', 'evo-progress-fill');
    fill.style.width = `${Math.round(prog.ratio * 100)}%`;
    barTrack.append(fill);
    const controls = el('div', 'evo-panel-actions');
    const running = campaign.status === 'running' || campaign.status === 'pause_requested';
    const startBtn = button(running ? '进化运行中' : (prog.done > 0 && prog.done < prog.max ? '继续进化' : '启动进化'),
      'button button-accent', 'play', startCampaign);
    startBtn.disabled = running || campaign.status === 'completed';
    const pauseBtn = button('暂停', 'button', 'pause', pauseCampaign);
    pauseBtn.disabled = !running;
    const syncBtn = button('同步模拟盘复盘', 'button', 'rotate-ccw', syncPaper);
    syncBtn.disabled = detail.summary_counts.deployed === 0;
    const delBtn = button('删除计划', 'button evo-delete-btn', 'trash-2', () => {
      if (deleteBusy) return;
      if (delBtn.dataset.armed !== 'true') {
        delBtn.dataset.armed = 'true';
        delBtn.textContent = '再次点击确认删除';
        setTimeout(() => {
          if (!delBtn.isConnected || delBtn.dataset.armed !== 'true' || deleteBusy) return;
          delBtn.dataset.armed = 'false';
          delBtn.replaceChildren(icon('trash-2'), document.createTextNode('删除计划'));
        }, 5000);
        return;
      }
      void deleteCampaign(delBtn);
    });
    delBtn.dataset.armed = 'false';
    controls.append(startBtn, pauseBtn, syncBtn, delBtn);
    header.append(top, barTrack, controls);
    if (campaign.summary) header.append(el('p', 'evo-summary', campaign.summary));
    if (campaign.error) header.append(el('p', 'evo-error-text', campaign.error));
    frag.append(header);

    const cioTraces = (detail.traces ?? []).filter(t => t.role === 'cio');
    if (cioTraces.length) {
      const cioPanel = el('section', 'evo-panel');
      const ch = el('div', 'evo-panel-head');
      ch.append(el('h3', '', 'CIO ReAct 决策'), el('span', '', 'AI 驱动方向与风险取向'));
      cioPanel.append(ch);
      const list = el('div', 'react-trace-panel-list');
      for (const t of cioTraces) {
        if (t.final?.focus_brief) list.append(el('p', 'react-cio-brief', `G${t.generation} 方向：${t.final.focus_brief}`));
        list.append(traceItemNode(t, campaign.id));
      }
      cioPanel.append(list);
      frag.append(cioPanel);
    }

    const lineagePanel = el('section', 'evo-panel');
    const lhead = el('div', 'evo-panel-head');
    lhead.append(el('h3', '', '假设血统树'), el('span', '', `红队否决 ${detail.summary_counts.critic_rejected} · 异常 ${detail.summary_counts.failed}`));
    lineagePanel.append(lhead);
    if (!detail.hypotheses.length) {
      lineagePanel.append(emptyBox('暂无假设，点击「启动进化」生成第一代。'));
    } else {
      const tree = el('div', 'evo-tree');
      const genById = new Map(detail.hypotheses.map(h => [h.id, h]));
      for (const group of groupByGeneration(detail.hypotheses)) {
        const col = el('div', 'evo-gen-col');
        col.append(el('h4', '', `第 ${group.generation} 代`));
        for (const hyp of group.items) col.append(buildHypothesisCard(hyp, genById));
        tree.append(col);
      }
      lineagePanel.append(tree);
    }
    frag.append(lineagePanel);

    const memPanel = el('section', 'evo-panel');
    const mhead = el('div', 'evo-panel-head');
    mhead.append(el('h3', '', '归因复盘与经验记忆'), el('span', '', '回流至下一轮 Alpha 研究员 · 30 天后自动过期'));
    memPanel.append(mhead);
    if (!detail.memories.length) {
      memPanel.append(emptyBox('验证完成后，这里会沉淀成功与失败的经验卡。'));
    } else {
      const list = el('div', 'evo-mem-list');
      for (const m of detail.memories.slice(0, 8)) {
        const card = el('div', 'evo-mem-card');
        const mh = el('div', 'evo-mem-head');
        mh.append(el('strong', '', failureModeLabel(m.failure_mode)), badge(m.outcome === 'success' ? '成功记忆' : '避坑记忆', m.outcome === 'success' ? 'down' : 'warning'));
        card.append(mh, el('p', 'evo-mem-text', m.summary));
        if (m.note) card.append(el('p', 'evo-mem-note', '分析师补充：' + m.note));
        card.append(el('small', 'evo-muted', `置信度 ${Math.round(m.confidence * 100)}% · 样本 ${m.sample_count} · ${(m.created_at || '').slice(0, 16).replace('T', ' ')}`));
        list.append(card);
      }
      memPanel.append(list);
    }
    frag.append(memPanel);
    detailNode.replaceChildren(frag);
    renderIcons(view);
  }

  function renderAll() {
    renderRoles();
    renderCampaignList();
    renderDetail();
  }

  async function loadOverview({selectFirst = false, quiet = false} = {}) {
    if (loading) return;
    loading = true;
    try {
      const data = await request('/overview');
      defaults = data.defaults ?? defaults;
      roles = data.roles ?? roles;
      campaigns = data.campaigns ?? [];
      if (!selectedId || !campaigns.some(c => c.id === selectedId)) {
        selectedId = campaigns[0]?.id ?? null;
      }
      renderRoles();
      renderCampaignList();
      if (selectedId) await loadDetail({quiet: true});
      else { detail = null; renderKpis(); renderDetail(); }
      if (!quiet && !data.model?.configured) announce('未检测到可用模型连接：当前以启发式生成 + 纯代码硬门控运行闭环。');
      if (selectFirst) createPanel.hidden = true;
    } catch (error) {
      announce(error.message, true);
    } finally {
      loading = false;
    }
  }

  async function loadDetail({quiet = true} = {}) {
    if (!selectedId || detailLoading) return;
    detailLoading = true;
    try {
      detail = await request(`/campaigns/${encodeURIComponent(selectedId)}`);
      renderKpis();
      renderDetail();
    } catch (error) {
      console.error('evolution detail load/render failed', error);
      if (!quiet) announce(error.message, true);
    } finally {
      detailLoading = false;
    }
  }

  async function selectCampaign(id) {
    selectedId = id;
    detail = null;
    renderCampaignList();
    await loadDetail({quiet: false});
    const camp = campaigns.find(c => c.id === id);
    if (camp?.status === 'running') ensurePolling();
  }

  function fillGateDefaults(gateValues) {
    const wrap = $('evolution-gate-fields');
    wrap.replaceChildren();
    for (const [key, label, type, min, max, step] of GATE_INPUTS) {
      const row = el('label', 'field');
      row.append(document.createTextNode(label));
      const input = el('input');
      input.type = type;
      input.name = key;
      input.min = String(min);
      input.max = String(max);
      input.step = String(step);
      input.value = String(gateValues[key]);
      input.required = true;
      row.append(input);
      wrap.append(row);
    }
  }

  async function openCreatePanel() {
    if (!defaults) await loadOverview({quiet: true});
    if (defaults) {
      if (!$('evolution-max-gen').value) $('evolution-max-gen').value = String(defaults.max_generations);
      if (!$('evolution-per-gen').value) $('evolution-per-gen').value = String(defaults.per_generation);
      fillGateDefaults(defaults.gate);
    }
    createPanel.hidden = false;
    form.elements.goal.focus();
  }

  const stockPicker = createStockCapsulePicker({
    box: $('evolution-symbols-box'), input: $('evolution-symbols-input'),
    hiddenInput: $('evolution-symbols-value'), suggestBox: $('evolution-suggest-list'),
    search: q => symbolSearch(getAccount(), q),
    resolve: text => symbolResolve(getAccount(), text),
    defaultHint: '点选候选胶囊加入，或输入名称后按回车；点击 × 移除',
  });

  async function submitForm(event) {
    event.preventDefault();
    if (creating) return;
    creating = true;
    const submit = $('evolution-submit');
    submit.disabled = true;
    try {
      const fd = new FormData(form);
      const symbols = String(fd.get('symbols') || '').split(/[\s,，、]+/).map(s => s.trim()).filter(Boolean);
      if (!symbols.length) throw new Error('请通过搜索点选或回车添加至少一个股票胶囊。');
      const gate = {};
      for (const [key] of GATE_INPUTS) gate[key] = Number(fd.get(key));
      const config = {
        max_generations: Number(fd.get('max_generations')),
        per_generation: Number(fd.get('per_generation')),
        training_sessions: Number(defaults?.training_sessions ?? 50),
        shadow_sessions: Number(defaults?.shadow_sessions ?? 15),
        auto_deploy: fd.get('auto_deploy') === 'on',
        gate,
      };
      const payload = {goal: String(fd.get('goal') || '').trim(), symbols, config, auto_start: true};
      const start = String(fd.get('start') || '').trim();
      const end = String(fd.get('end') || '').trim();
      if (start && end) { payload.start = start; payload.end = end; }
      const data = await request('/campaigns', {method: 'POST', body: payload});
      detail = data;
      selectedId = data.campaign.id;
      createPanel.hidden = true;
      stockPicker.clear();
      announce('进化计划已创建并开始运行。');
      await loadOverview({quiet: true});
      selectedId = data.campaign.id;
      await loadDetail({quiet: false});
      ensurePolling();
    } catch (error) {
      announce(error.message, true);
    } finally {
      creating = false;
      submit.disabled = false;
    }
  }

  async function startCampaign() {
    if (!selectedId) return;
    try {
      await request(`/campaigns/${encodeURIComponent(selectedId)}/start`, {method: 'POST', body: {wait: false}});
      announce('已启动进化，可随时暂停。');
      await loadOverview({quiet: true});
      await loadDetail({quiet: true});
      ensurePolling();
    } catch (error) {
      announce(error.message, true);
    }
  }

  async function pauseCampaign() {
    if (!selectedId) return;
    try {
      await request(`/campaigns/${encodeURIComponent(selectedId)}/pause`, {method: 'POST', body: {}});
      announce('已请求在当前候选完成后暂停。');
      await loadDetail({quiet: true});
    } catch (error) {
      announce(error.message, true);
    }
  }

  async function promoteHypothesis(hypothesisId) {
    if (!selectedId) return;
    try {
      const data = await request(`/campaigns/${encodeURIComponent(selectedId)}/promote`,
        {method: 'POST', body: {hypothesis_id: hypothesisId}});
      detail = data.detail ?? detail;
      announce('候选策略已发布版本并部署到模拟策略列表（模拟盘交易，不接真实委托）。');
      renderDetail();
      await loadOverview({quiet: true});
    } catch (error) {
      announce(error.message, true);
    }
  }

  async function deleteCampaign(btn) {
    if (!selectedId || deleteBusy) return;
    deleteBusy = true;
    btn.disabled = true;
    try {
      await request(`/campaigns/${encodeURIComponent(selectedId)}`, {method: 'DELETE'});
      selectedId = null;
      detail = null;
      announce('进化实验记录已删除（已发布的策略版本与已部署的模拟策略保留）。');
      await loadOverview({quiet: true});
    } catch (error) {
      btn.disabled = false;
      announce(error.message, true);
    } finally {
      deleteBusy = false;
    }
  }

  async function syncPaper() {
    if (!selectedId) return;
    try {
      const data = await request(`/campaigns/${encodeURIComponent(selectedId)}/sync-paper`, {method: 'POST', body: {}});
      detail = data.detail ?? detail;
      announce(`已同步 ${data.strategies} 个模拟策略的最新前向复盘，新增 ${data.memories_added} 条记忆卡。`);
      renderDetail();
    } catch (error) {
      announce(error.message, true);
    }
  }

  let timer = null;
  function ensurePolling() {
    if (timer) return;
    timer = setInterval(async () => {
      if (!isVisible() || document.hidden) return;
      const status = detail?.campaign?.status;
      if (status === 'running' || status === 'pause_requested') {
        await loadDetail({quiet: true});
        await loadOverview({quiet: true});
      } else if (timer) {
        clearInterval(timer);
        timer = null;
      }
    }, 3000);
  }

  $('evolution-new').addEventListener('click', () => openCreatePanel().catch(error => announce(error.message, true)));
  $('evolution-cancel-create').addEventListener('click', () => { createPanel.hidden = true; });
  $('evolution-use-watch').addEventListener('click', () => {
    const items = (accountStocks?.() ?? []).filter(s => /^(sh|sz|bj)\d{6}$/.test(s?.symbol || ''))
      .map(s => ({symbol: s.symbol, name: s.name || s.symbol}));
    if (!items.length) { announce('当前账户自选没有可用的 A 股标的，请手动搜索名称。', true); return; }
    stockPicker.addStocks(items);
  });
  $('evolution-refresh').addEventListener('click', () => loadOverview({quiet: false}));
  form.addEventListener('submit', submitForm);
  fillGateDefaults({min_oos_trades: 3, min_oos_return_pct: 0, min_oos_sharpe: 0, max_oos_drawdown_pct: 15,
    min_robust_positive_ratio: 0.4, min_stress_return_pct: -2, shadow_min_return_pct: -3});
  $('evolution-max-gen').value = '3';
  $('evolution-per-gen').value = '2';

  return {
    refresh() {
      return loadOverview({quiet: true}).then(() => {
        if (detail?.campaign?.status === 'running') ensurePolling();
      });
    },
    leave() {
      if (timer) { clearInterval(timer); timer = null; }
    },
  };
}
