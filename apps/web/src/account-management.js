// Account dialog management: open/save/rename/delete accounts and the in-place
// fees panel. Extracted from navigation.js unchanged in behavior.
import {identity, identityRequest} from './identity.js';
import {$} from './dom.js';
import {workspace, account, uuid, persist, notify, openPanel, closePanel} from './workspace-state.js';
import {activeResearch, finishResearch, workspaceModules, renderWorkspace, selectAccount, setSelectedForRemoval} from './navigation.js';
import {removeChartAnnotations} from './chart-annotations.js';
import {removeAccountData} from './paper.js';

export function openAccounts() {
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
  workspaceModules.workspaceShell.showMenuDialog($('account-dialog'));
}

export async function saveAccount(event) {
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

export function confirmAccountDelete() {
  if (workspace.accounts.length < 2) return;
  setSelectedForRemoval(account().id);
  $('remove-copy').textContent = '将从本机删除“' + account().name + '”及其中的自选股、股票组合、K 线标注、脑图分支、研究会话、报告、跟踪任务与模拟盘记录。';
  $('remove-error').textContent = '';
  $('account-dialog').close();
  $('remove-dialog').showModal();
}

export async function removeAccount() {
  const confirm = $('remove-dialog');
  const result = confirm.returnValue;
  confirm.returnValue = '';
  if (result !== 'delete' || !selectedForRemoval || workspace.accounts.length < 2) return;
  const target = selectedForRemoval;
  setSelectedForRemoval(undefined);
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

export function bindFeesPanel() {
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
}