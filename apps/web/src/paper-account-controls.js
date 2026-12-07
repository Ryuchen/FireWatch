import {runTime} from './research-state.js';

const $ = id => document.getElementById('paper-control-' + id);
const labels = {pause: '暂停策略开仓', resume: '恢复策略开仓', cancel_pending: '批量撤单'};

export function createAccountControls({el, request, context, changed}) {
  const section = document.getElementById('paper-account-controls');
  const dialog = $('dialog'), form = $('form'), toggle = $('toggle'), cancel = $('cancel');
  const events = $('events'), older = $('older'), mode = $('mode'), submit = $('submit');
  let owner, snapshot, nextBefore, generation = 0, attempt;
  const currentId = () => context()?.id ?? null;

  function notice(message, error = false) {
    const node = $('notice');
    node.textContent = message;
    node.dataset.error = String(error);
    node.hidden = !message;
  }

  function appendEvents(rows) {
    for (const row of rows) {
      const item = el('li');
      item.append(el('strong', '', labels[row.action]), el('span', 'market-caption',
        runTime(row.at) + ' · 操作 #' + row.seq + (row.action === 'cancel_pending' ? ' · 撤回 ' + row.orders + ' 笔' : '')));
      if (row.reason) item.append(el('p', '', row.reason));
      events.append(item);
    }
    $('empty').hidden = events.childElementCount > 0;
  }

  async function refresh() {
    const selected = currentId(), token = ++generation;
    if (owner !== selected) {
      if (dialog.open) dialog.close();
      owner = selected;
      snapshot = attempt = null;
      notice('');
      events.replaceChildren();
      $('empty').hidden = true;
      older.hidden = true;
      $('scope').textContent = '';
      mode.textContent = '';
    }
    section.hidden = !selected;
    if (!selected) return;
    toggle.disabled = cancel.disabled = older.disabled = true;
    if (!snapshot) mode.textContent = '正在读取…';
    try {
      const data = await request(selected, '/controls');
      if (token !== generation || currentId() !== selected) return;
      snapshot = data;
      mode.textContent = data.paused_by ? '已暂停开仓' : '允许开仓';
      mode.dataset.paused = String(Boolean(data.paused_by));
      $('scope').textContent = context().name + ' · A 股模拟策略 · ' + data.plans + ' 个待执行计划 · ' + data.orders + ' 笔委托';
      toggle.textContent = data.paused_by ? '恢复开仓' : '暂停开仓';
      toggle.disabled = false;
      cancel.disabled = !data.orders;
      events.replaceChildren();
      appendEvents(data.events);
      nextBefore = data.next_before;
      older.disabled = false;
      older.hidden = nextBefore == null;
    } catch (error) {
      if (token === generation && currentId() === selected) {
        mode.textContent = '状态待核对';
        snapshot = null;
        notice(error.message, true);
      }
    }
  }

  older.addEventListener('click', async () => {
    const selected = owner, token = generation;
    older.disabled = true;
    try {
      const page = await request(selected, '/controls', undefined, {before: nextBefore});
      if (token !== generation || currentId() !== selected) return;
      appendEvents(page.events);
      nextBefore = page.next_before;
      older.hidden = nextBefore == null;
    } catch (error) {
      if (token === generation && currentId() === selected) notice(error.message, true);
    } finally { if (token === generation) older.disabled = false; }
  });

  function confirmAction(action) {
    if (!snapshot || currentId() !== owner) return;
    const body = {action, request_id: crypto.randomUUID(), revision: snapshot.revision};
    if (action === 'cancel_pending') body.pending_key = snapshot.pending_key;
    attempt = {owner, body};
    form.reset();
    $('title').textContent = labels[action];
    const name = '「' + context().name + '」';
    const descriptions = {
      pause: name + '暂停开仓后，确认计划时将拦截买入委托，卖出仍可撮合。',
      resume: name + '恢复开仓后，可在开盘窗口确认仍待执行的买入委托。',
      cancel_pending: '将撤回' + name + '的 ' + snapshot.plans + ' 个计划中的全部 ' + snapshot.orders + ' 笔待执行买卖委托。',
    };
    $('description').textContent = descriptions[action];
    $('error').textContent = '';
    submit.textContent = '确认' + labels[action];
    submit.className = action === 'cancel_pending' ? 'button danger' : 'button button-accent';
    submit.disabled = false;
    dialog.showModal();
  }

  form.addEventListener('submit', async event => {
    event.preventDefault();
    const target = attempt;
    if (!target || target.owner !== currentId() || submit.disabled) return;
    const current = () => attempt === target && currentId() === target.owner;
    submit.disabled = true;
    try {
      const receipt = await request(target.owner, '/controls', {...target.body, reason: form.elements.reason.value.trim()});
      if (!current()) return;
      if (dialog.open) dialog.close();
      await changed();
      if (current()) notice(receipt.action === 'cancel_pending' ? '已撤回 ' + receipt.orders + ' 笔委托。' : '已' + labels[receipt.action] + '。');
    } catch (error) {
      if (!current()) return;
      if (error.status === 409) {
        if (dialog.open) dialog.close();
        await changed();
        if (current()) notice(error.message, true);
      } else $('error').textContent = error.message;
    } finally { if (current()) submit.disabled = false; }
  });
  toggle.addEventListener('click', () => confirmAction(snapshot.paused_by ? 'resume' : 'pause'));
  cancel.addEventListener('click', () => confirmAction('cancel_pending'));
  $('reload').addEventListener('click', () => { notice(''); changed(); });
  return {refresh};
}
