// Workspace document sync against the FastAPI backend (/api/workspace-docs).
// The backend is the authoritative source; localStorage is demoted to an
// instant local cache. Every remote call is fire-and-forget from the UI's
// perspective: failures stay silent, never clear local state, and retry on the
// next persist() or session sync. This module must not import main.js,
// bootstrap.js or workspace-state.js — dependencies arrive via injection.
import {storageKey, loadWorkspace} from './state.js';
import {researchHeaders, workspaceKey} from './identity.js';

const DOC_KEY = 'web-workbench';
const ACCOUNT = 'default';
const BASE = '/api/workspace-docs';
const ANNOTATION_PREFIX = 'firewatch.chart-annotations.v1:';

let syncEpoch = 0;
let dirty = false;
let pushVersion = 0;
let lastPushedSnapshot = null;
let pushTimer = null;
let pushChain = Promise.resolve();
const annotationPushTimers = new Map();

function docUrl(docKey, account) {
  return `${BASE}/${encodeURIComponent(docKey)}?account=${encodeURIComponent(account)}`;
}

async function workspaceRequest(method, value) {
  const headers = {...researchHeaders()};
  if (value !== undefined) headers['Content-Type'] = 'application/json';
  const response = await fetch(docUrl(DOC_KEY, ACCOUNT), {
    method, headers, cache: 'no-store',
    body: value === undefined ? undefined : JSON.stringify({value}),
    signal: AbortSignal.timeout(10000),
  });
  if (!response.ok) throw new Error('workspace sync failed: ' + response.status);
  return response.json();
}

export function markWorkspaceDirty() {
  dirty = true;
  pushVersion += 1;
}

export function scheduleWorkspacePush(getSnapshot) {
  markWorkspaceDirty();
  if (pushTimer) clearTimeout(pushTimer);
  pushTimer = setTimeout(() => {
    pushTimer = null;
    pushChain = pushChain.then(async () => {
      const versionAtStart = pushVersion;
      const snapshot = JSON.parse(JSON.stringify(getSnapshot()));
      const serialized = JSON.stringify(snapshot);
      if (serialized === lastPushedSnapshot) {
        if (versionAtStart === pushVersion) dirty = false;
        return;
      }
      try {
        const result = await workspaceRequest('PUT', snapshot);
        if (typeof result?.revision === 'number') lastPushedSnapshot = serialized;
        if (versionAtStart === pushVersion) dirty = false;
      } catch {
        // Remote push failure stays silent; the next persist() retries naturally.
      }
    }).catch(() => {});
  }, 400);
  pushTimer?.unref?.();
}

export async function syncWorkspaceFromServer({getSnapshot, onApplied} = {}) {
  const token = ++syncEpoch;
  let data;
  try {
    const response = await fetch(docUrl(DOC_KEY, ACCOUNT), {
      headers: researchHeaders(), cache: 'no-store', signal: AbortSignal.timeout(10000),
    });
    if (!response.ok) return;
    data = await response.json();
  } catch {
    return; // Backend unreachable: keep the local cache, retry next session.
  }
  if (token !== syncEpoch) return; // Stale response from a previous identity/session.
  if (!data || typeof data.revision !== 'number') return; // Non-document stub payload.
  if (data.revision > 0 && data.value && typeof data.value === 'object') {
    if (dirty) return; // Local has unpushed edits — do not clobber them.
    const snapshot = loadWorkspace({getItem: key => key === storageKey ? JSON.stringify(data.value) : null});
    lastPushedSnapshot = JSON.stringify(snapshot);
    dirty = false;
    onApplied?.(snapshot);
    return;
  }
  // No remote document yet: migrate the local workspace up once.
  const current = getSnapshot?.();
  if (!current) return;
  const serialized = JSON.stringify(current);
  if (serialized === lastPushedSnapshot) return;
  const localHasContent = localStorage.getItem(workspaceKey()) !== null
    || current.threads.length > 0 || current.reportFiles.length > 0 || current.stationBriefs.length > 0
    || current.accounts.length > 1;
  if (!localHasContent) return;
  try {
    await workspaceRequest('PUT', JSON.parse(serialized));
    lastPushedSnapshot = serialized;
    dirty = false;
  } catch { /* Silent: the next persist() retries. */ }
}

export function annotationDocKey(localKey) {
  const hex = [...new TextEncoder().encode(localKey)].map(byte => byte.toString(16).padStart(2, '0')).join('');
  return 'web-annot-' + hex;
}

export async function pullAnnotation(localKey, account) {
  try {
    const response = await fetch(docUrl(annotationDocKey(localKey), account), {
      headers: researchHeaders(), cache: 'no-store', signal: AbortSignal.timeout(10000),
    });
    if (!response.ok) return null;
    const data = await response.json();
    if (!data || typeof data.revision !== 'number') return null;
    return data.revision > 0 && Array.isArray(data.value) ? data.value : null;
  } catch {
    return null;
  }
}

export function scheduleAnnotationPush(localKey, account, shapes) {
  const prior = annotationPushTimers.get(localKey);
  if (prior) clearTimeout(prior);
  const timer = setTimeout(() => {
    annotationPushTimers.delete(localKey);
    fetch(docUrl(annotationDocKey(localKey), account), {
      method: 'PUT', headers: {...researchHeaders(), 'Content-Type': 'application/json'},
      cache: 'no-store', body: JSON.stringify({value: shapes}), signal: AbortSignal.timeout(10000),
    }).catch(() => {});
  }, 400);
  timer?.unref?.();
  annotationPushTimers.set(localKey, timer);
}

export function deleteAnnotationsForAccount(account) {
  try {
    const prefix = ANNOTATION_PREFIX + '[' + JSON.stringify(account) + ',';
    for (let index = 0; index < localStorage.length; index += 1) {
      const key = localStorage.key(index);
      if (!key?.startsWith(prefix)) continue;
      fetch(docUrl(annotationDocKey(key), account), {
        method: 'DELETE', headers: researchHeaders(), cache: 'no-store', signal: AbortSignal.timeout(10000),
      }).catch(() => {});
    }
  } catch { /* Local enumeration failure must not block account removal. */ }
}