import {identity} from './identity.js';
import {inMarket, selectedMarket} from './market-scope.js';
import {channelNames, displayTicker} from './state.js';
import {runTime, screeningResult} from './research-state.js';
import {planLabels} from './research-plan.js';
import { $, el, button } from './dom.js';

const clientKey = 'firewatcher_tracking_client_v1';
const statusLabels = {queued: '排队中', running: '取数中', done: '完成', partial: '部分完成',
  stale: '无新日线', failed: '失败', interrupted: '中断'};
const week = ['周一', '周二', '周三', '周四', '周五'];

export function trackingStatus(status) {
  return statusLabels[status] ?? status;
}

export function clientId(create = false) {
  if (identity) return 'user:' + identity.id;
  const previous = localStorage.getItem(clientKey);
  if (previous || !create) return previous;
  const next = crypto.randomUUID();
  localStorage.setItem(clientKey, next);
  return next;
}

async function trackingRequest(account, path = '/tasks', {method = 'GET', body, create = false, before} = {}) {
  const client = clientId(create);
  if (!client) return [];
  const params = new URLSearchParams({account});
  if (before != null) params.set('before', String(before));
  const headers = {'X-FireWatch-Client': client};
  if (body) headers['Content-Type'] = 'application/json';
  let response, data;
  try {
    response = await fetch('/api/tracking' + path + '?' + params, {
      method, headers, body: body ? JSON.stringify(body) : undefined, signal: AbortSignal.timeout(12000),
    });
    data = await response.json();
  } catch {
    throw new Error('跟踪服务暂不可用，请检查本地后端连接。');
  }
  if (!response.ok) throw new Error(typeof data.detail === 'string' ? data.detail : '跟踪请求未完成。');
  return data;
}

export function createTracking({getAccount, isVisible, renderIcons, openResult}) {
  let source;
  let editing;
  let saving = false;
  let account;
  let tasks = [], taskMarket;
  let loaded = false;
  let version = 0;
  let history;
  const panel = $('tracking-panel');
  const dialog = $('tracking-dialog');
  const form = $('tracking-form');

  function announce(message, error = false) {
    const box = $('tracking-feedback');
    box.textContent = message;
    box.dataset.error = String(error);
  }

  function available(run) {
    const result = run && screeningResult(run.turn);
    const symbols = run?.turn.resolvedSymbols;
    return result?.provider === 'tencent' && result.trading_date && symbols?.length > 0
      && symbols.every((symbol) => /^(sh|sz|bj)\d{6}$/.test(symbol));
  }

  function setSource(run) {
    source = available(run) ? run : null;
    $('tracking-add').hidden = !source;
  }

  function setAccount() {
    const next = getAccount();
    if (next === account) return;
    account = next;
    version++;
    tasks = [];
    loaded = false;
    history = null;
    $('tracking-history').hidden = true;
    announce('');
    renderTasks();
  }

  function taskAction(text, glyph, task, key, handler) {
    const control = button(text, 'button', glyph, handler);
    control.dataset.trackingFocus = task.id + '-' + key;
    return control;
  }

  function renderTasks() {
    const visible = tasks.filter(task => task.symbols.some(inMarket));
    const active = document.activeElement?.dataset.trackingFocus;
    const list = $('tracking-tasks');
    $('tracking-count').textContent = loaded ? `${visible.filter((task) => task.enabled).length}/${visible.length} 已开启` : '按账户';
    if (!loaded || !visible.length) {
      list.replaceChildren(loaded ? el('p', 'tracking-empty', '暂无跟踪任务。可从已完成的在线选股研究建立跟踪。') : '');
      return;
    }
    const items = visible.map((task) => {
      const row = el('article', 'tracking-task');
      const header = el('header', 'tracking-task-heading');
      const frequency = task.schedule.frequency === 'weekdays' ? '工作日' : '每' + week[task.schedule.weekday];
      const next = task.next_at ? '下次 ' + runTime(task.next_at) : '已暂停';
      header.append(el('h3', '', task.title), el('p', '', `${task.symbols.length} 只 · ${frequency} ${task.schedule.time}`), el('p', 'card-meta', next));
      const criteria = task.plan ? el('p', 'tracking-criteria', planLabels(task.plan).join(' · ')) : null;
      if (task.last_run) header.append(makeStatus(task.last_run.status));
      const actions = el('footer', 'tracking-actions');
      const run = taskAction('立即运行', 'play', task, 'run', () => mutate(task, '/runs', 'POST', {}, '已提交运行'));
      run.disabled = ['queued', 'running'].includes(task.last_run?.status);
      const toggle = taskAction(task.enabled ? '暂停' : '恢复', task.enabled ? 'pause' : 'play', task, 'toggle',
        () => mutate(task, '', 'PATCH', {enabled: !task.enabled}, task.enabled ? '已暂停跟踪' : '已恢复跟踪'));
      const edit = taskAction('改期', 'pencil', task, 'edit', () => openDialog(task));
      const view = taskAction('运行记录', 'file-text', task, 'history', () => {
        history = {id: task.id, runs: [], before: null};
        $('tracking-history').hidden = false;
        $('tracking-history-title').textContent = '运行记录 · ' + task.title;
        renderHistory();
        $('tracking-history-title').focus({preventScroll: true});
        loadHistory();
      });
      actions.append(run, toggle, edit, view);
      row.append(header);
      if (criteria) row.append(criteria);
      row.append(actions);
      return row;
    });
    list.replaceChildren(...items);
    if (active) list.querySelector(`[data-tracking-focus="${active}"]:enabled`)?.focus({preventScroll: true});
    renderIcons();
  }

  function makeStatus(state) {
    const tag = el('span', 'tracking-state', trackingStatus(state));
    tag.dataset.state = state;
    return tag;
  }

  function renderHistory() {
    if (!history) return;
    $('tracking-runs').replaceChildren(...(history.runs.length ? history.runs.map((run) => {
      const li = el('li');
      const details = el('div');
      const main = el('strong', '', [run.trigger === 'scheduled' ? '定时' : '手动', runTime(run.due_at)].join(' · '));
      details.append(main, makeStatus(run.status));
      const timing = [run.started_at ? '开始 ' + runTime(run.started_at) : '',
        run.finished_at ? '结束 ' + runTime(run.finished_at) : '',
        run.trading_date ? '日线 ' + run.trading_date : '', run.error].filter(Boolean).join(' · ');
      if (timing) details.append(el('small', '', timing));
      li.append(details);
      if (run.has_result) li.append(button('查看结果', 'button', 'book-open', async () => {
        const owner = account, id = history?.id;
        try {
          const output = await trackingRequest(owner, `/tasks/${id}/runs/${run.id}`);
          if (owner === account && id === history?.id && output.result) {
            panel.open = false;
            openResult(owner, output);
          }
        } catch (error) { if (owner === account) announce(error.message, true); }
      }));
      return li;
    }) : [el('li', 'tracking-empty', '暂无运行记录。')]));
    $('tracking-more').hidden = history.before === null;
    renderIcons();
  }

  async function loadHistory(older = false) {
    const request = history, owner = account;
    if (!request) return;
    try {
      const result = await trackingRequest(owner, `/tasks/${request.id}/runs`, {before: older ? request.before : null});
      if (history !== request || owner !== account) return;
      const distinct = new Map(request.runs.map((run) => [run.id, run]));
      for (const run of result.runs) distinct.set(run.id, run);
      const runs = [...distinct.values()].sort((a, b) => b.id - a.id);
      if (older || !request.runs.length || !request.expanded) request.before = result.before;
      if (older) request.expanded = true;
      if (JSON.stringify(runs) !== JSON.stringify(request.runs)) {
        request.runs = runs;
        renderHistory();
      }
    } catch (error) { if (owner === account && history === request) announce(error.message, true); }
  }

  async function refresh() {
    setAccount();
    if (taskMarket !== selectedMarket) {
      taskMarket = selectedMarket;
      history = null; $('tracking-history').hidden = true;
      renderTasks();
    }
    if (!panel.open) return;
    const owner = account, ticket = ++version;
    try {
      const result = await trackingRequest(owner);
      if (owner !== account || ticket !== version) return;
      if (!loaded || JSON.stringify(result) !== JSON.stringify(tasks)) {
        tasks = result;
        loaded = true;
        renderTasks();
        if (history) await loadHistory();
      }
    } catch (error) { if (owner === account && ticket === version) announce(error.message, true); }
  }

  async function mutate(task, suffix, method, body, message) {
    const owner = account, pending = document.activeElement;
    if (pending instanceof HTMLButtonElement) pending.disabled = true;
    try {
      await trackingRequest(owner, `/tasks/${task.id}${suffix}`, {method, body});
      if (owner !== account) return;
      announce(message);
      await refresh();
    } catch (error) { if (owner === account) announce(error.message, true); }
    finally { if (pending instanceof HTMLButtonElement) pending.disabled = false; }
  }

  function updateFields() {
    const weekly = form.elements.frequency.value === 'weekly';
    $('tracking-weekday-field').hidden = !weekly;
    form.elements.weekday.disabled = !weekly;
  }

  function openDialog(task) {
    if (!task && !source) return;
    const turn = source?.turn;
    const config = task ?? {symbols: turn.resolvedSymbols.filter(inMarket), sources: turn.channelConfig ?? {
      provider: 'tencent',
      ...Object.fromEntries(Object.keys(channelNames).map((key) => [key, turn.records?.some((item) => item.channel === key) ?? false])),
    }};
    editing = {account: getAccount(), task, run: source, config, requestId: crypto.randomUUID()};
    $('tracking-title').textContent = task ? '调整跟踪时间' : '建立跟踪';
    $('tracking-save').textContent = task ? '保存时间' : '建立跟踪';
    const channels = Object.entries(channelNames).filter(([key]) => config.sources[key]).map(([, label]) => label);
    const labels = planLabels(task?.plan ?? turn?.artifact?.plan);
    $('tracking-scope').textContent = [config.symbols.map(displayTicker).join('、'), channels.join('、'), ...labels].join(' · ');
    form.elements.frequency.value = task?.schedule.frequency ?? 'weekdays';
    form.elements.weekday.value = String(task?.schedule.weekday ?? 4);
    form.elements.time.value = task?.schedule.time ?? '15:30';
    $('tracking-form-error').textContent = '';
    updateFields();
    dialog.showModal();
  }

  function closeDialog() { if (!saving) dialog.close(); }
  $('tracking-add').addEventListener('click', () => openDialog());
  $('tracking-cancel').addEventListener('click', closeDialog);
  $('tracking-dialog-close').addEventListener('click', closeDialog);
  dialog.addEventListener('cancel', (event) => { if (saving) event.preventDefault(); });
  form.addEventListener('change', updateFields);
  form.addEventListener('submit', async (event) => {
    event.preventDefault();
    if (saving || !editing) return;
    const {account: owner, task, run, config, requestId} = editing;
    const body = {frequency: form.elements.frequency.value, time: form.elements.time.value,
      weekday: Number(form.elements.weekday.value)};
    if (!task) Object.assign(body, {request_id: requestId, question: run.question, symbols: config.symbols,
      sources: config.sources, skill_version: run.turn.skill.version, trading_date: run.turn.artifact.trading_date,
      plan: run.turn.artifact.plan});
    saving = true;
    const label = $('tracking-save').textContent;
    $('tracking-save').textContent = '正在保存…';
    $('tracking-save').disabled = true;
    $('tracking-form-error').textContent = '';
    try {
      await trackingRequest(owner, task ? '/tasks/' + task.id : '/tasks',
        {method: task ? 'PATCH' : 'POST', body, create: true});
      dialog.close();
      if (owner === getAccount()) {
        panel.open = true;
        announce(task ? '已调整跟踪时间' : '已建立跟踪任务');
        await refresh();
      }
    } catch (error) { $('tracking-form-error').textContent = error.message; }
    finally {
      saving = false;
      $('tracking-save').disabled = false;
      $('tracking-save').textContent = label;
    }
  });
  $('tracking-history-close').addEventListener('click', () => {
    const id = history?.id;
    history = null;
    $('tracking-history').hidden = true;
    $('tracking-tasks').querySelector(`[data-tracking-focus="${id}-history"]`)?.focus({preventScroll: true});
  });
  $('tracking-more').addEventListener('click', () => loadHistory(true));
  panel.addEventListener('toggle', () => { if (panel.open) refresh(); });
  const pollTimer = setInterval(() => { if (isVisible() && panel.open && !document.hidden) refresh(); }, 3500);
  pollTimer?.unref?.();
  return {refresh, setSource};
}
