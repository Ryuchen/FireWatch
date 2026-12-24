// Shared mutable workspace state and small primitives used across the split
// modules. Kept dependency-free so navigation, research and shell modules can
// all import it without cycles.
import {displayTicker} from './state.js';
import {identityRequest, userWorkspace, workspaceKey} from './identity.js';
import {createAccountReference} from './account-reference.js';
import {scheduleWorkspacePush} from './workspace-sync.js';
import {$} from './dom.js';

export const workspace = userWorkspace();
export const quotes = new Map();
export const watchQuotes = new Map();
export const catalog = {};
export const skills = new Map();
export const marketNodes = new Map();
export const recommendationCache = new Map();
export const motionPreference = matchMedia('(prefers-reduced-motion: reduce)');
export const account = () => workspace.accounts.find((item) => item.id === workspace.active);
export const accountReference = createAccountReference({account, request: identityRequest});
export const thread = () => workspace.threads.find((item) => item.id === workspace.activeThreads[workspace.active]);
export const lastRun = () => thread()?.turns.findLast((turn) => turn.role === 'assistant');

export function uuid() {
  return crypto.randomUUID();
}

export function persist() {
  try {
    localStorage.setItem(workspaceKey(), JSON.stringify(workspace));
    $('storage-alert').hidden = true;
    try { scheduleWorkspacePush(() => workspace); } catch { /* Remote sync must never break local persistence. */ }
    return true;
  } catch {
    // A persistence failure stays visible next to the workspace, not only in a toast.
    $('storage-alert').hidden = false;
    return false;
  }
}

// Applies a normalized remote workspace snapshot in place, then persists it so
// the local cache and the backend stay aligned.
export function applyWorkspaceSnapshot(snapshot) {
  Object.assign(workspace, snapshot);
  persist();
}

let notifyTimer;
export function notify(message) {
  const notice = $('notice');
  notice.hidden = false;
  notice.textContent = message;
  clearTimeout(notifyTimer);
  notifyTimer = setTimeout(() => { notice.hidden = true; }, 4500);
}

// 账户面板里的就地展开区：不是第二个模态框，收起后焦点回到触发按钮。
export function openPanel(panelId, triggerId) {
  const panel = $(panelId);
  panel.hidden = false;
  $(triggerId).setAttribute('aria-expanded', 'true');
  panel.querySelector('input')?.focus();
}

export function closePanel(panelId, triggerId) {
  const panel = $(panelId);
  panel.hidden = true;
  $(triggerId).setAttribute('aria-expanded', 'false');
  $(triggerId).focus();
}

export function preferredName(symbol) {
  return quotes.get(symbol)?.name
    || Object.values(catalog).flat().find((item) => item.symbol === symbol)?.name
    || account().stocks.find((item) => item.symbol === symbol)?.name
    || displayTicker(symbol);
}

export function wsUrl(path) {
  const url = new URL(path, location.href);
  url.protocol = url.protocol === 'https:' ? 'wss:' : 'ws:';
  return url;
}

export let composerAccountId = '';
export function setComposerAccountId(id) { composerAccountId = id; }
export function scopeAccount() {
  return workspace.accounts.find(item => item.id === composerAccountId) || account();
}