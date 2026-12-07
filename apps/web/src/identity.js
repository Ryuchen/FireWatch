import {loadWorkspace, storageKey} from './state.js';

export let identity = null;
let savedAccounts = [];
export const researchViewer = () => identity ? 'user:' + identity.id : 'local-workspace';
export const researchHeaders = () => ({'X-FireWatch-Client': researchViewer()});

export async function identityRequest(path, method = 'GET', body) {
  const headers = {};
  if (body) headers['Content-Type'] = 'application/json';
  if (identity) headers['X-FireWatch-Client'] = 'user:' + identity.id;
  const response = await fetch('/api/identity/' + path, {method, headers, cache: 'no-store',
    body: body && JSON.stringify(body), signal: AbortSignal.timeout(12000)});
  let result;
  try { result = await response.json(); } catch { throw new Error('账户服务不可用，请检查本地后端。'); }
  if (!response.ok) {
    if (identity && response.status === 401) location.reload();
    throw new Error(result.detail || '账户操作失败。');
  }
  return result;
}

export async function restoreSession() {
  const data = await identityRequest('session');
  identity = data.user;
  savedAccounts = data.accounts;
}

export const workspaceKey = () => identity ? storageKey + ':' + identity.id : storageKey;

export function userWorkspace() {
  if (!identity) return loadWorkspace(localStorage);
  const workspace = loadWorkspace({getItem: key => key === storageKey ? localStorage.getItem(workspaceKey()) : null});
  workspace.accounts = savedAccounts.map(account => ({
    ...workspace.accounts.find(item => item.id === account.id), ...account,
  }));
  if (!workspace.accounts.some(item => item.id === workspace.active)) workspace.active = workspace.accounts[0].id;
  return workspace;
}
