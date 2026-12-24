// Workspace document sync contracts: backend-authoritative pull/push with
// dirty protection, echo prevention, silent failure handling, and the
// chart-annotation doc-key rule. Runs without a DOM — workspace-sync.js only
// imports the pure state.js and identity.js modules.
import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {syncWorkspaceFromServer, scheduleWorkspacePush, markWorkspaceDirty,
  annotationDocKey, pullAnnotation, scheduleAnnotationPush, deleteAnnotationsForAccount} from '../src/workspace-sync.js';

const WORKSPACE_URL = '/api/workspace-docs/web-workbench?account=default';

function installLocalStorage(entries = {}) {
  const store = new Map(Object.entries(entries));
  globalThis.localStorage = {
    getItem: key => store.get(key) ?? null,
    setItem: (key, value) => store.set(key, String(value)),
    removeItem: key => store.delete(key),
    clear: () => store.clear(),
    key: index => [...store.keys()][index] ?? null,
    get length() { return store.size; },
  };
}

function workspaceStub(overrides = {}) {
  return {accounts: [{id: 'default', name: '我的研究', stocks: [{symbol: 'sz002815', name: '崇达技术'}]}],
    active: 'default', threads: [], activeThreads: {}, reportFiles: [], stationBriefs: [],
    market: 'CN', sources: {provider: 'tencent', quotes: true, daily: true, intraday: true, interval: 1},
    paused: false, ...overrides};
}

test('migrates the local workspace to the backend when no remote document exists', async () => {
  installLocalStorage();
  const calls = [];
  globalThis.fetch = async (url, init = {}) => {
    calls.push({url, method: init.method ?? 'GET', headers: init.headers, body: init.body});
    if (init.method === 'PUT') return {ok: true, json: async () => ({key: 'web-workbench', value: null, revision: 1, updated_at: null})};
    return {ok: true, json: async () => ({key: 'web-workbench', value: null, revision: 0, updated_at: null})};
  };
  await syncWorkspaceFromServer({getSnapshot: () => workspaceStub({threads: [{id: 't1', account: 'default', turns: []}]})});
  const put = calls.find(call => call.method === 'PUT');
  assert.ok(put, 'local workspace should be PUT when the backend has no document');
  assert.equal(put.url, WORKSPACE_URL);
  assert.equal(put.headers['X-FireWatch-Client'], 'local-workspace');
  const body = JSON.parse(put.body);
  assert.equal(typeof body.value, 'object');
  assert.equal(body.value.active, 'default');
});

test('applies a normalized remote workspace snapshot without echoing it back', async () => {
  installLocalStorage();
  const calls = [];
  globalThis.fetch = async (url, init = {}) => {
    calls.push({url, method: init.method ?? 'GET'});
    return {ok: true, json: async () => ({key: 'web-workbench', value: {
      accounts: [{id: 'remote', name: '远端账户', stocks: [{symbol: 'sz002077'}]}],
      active: 'remote', threads: [], activeThreads: {}, reportFiles: [], stationBriefs: [],
      market: 'CN', sources: {}, paused: false,
    }, revision: 3, updated_at: '2026-12-24T00:00:00Z'})};
  };
  let applied = null;
  await syncWorkspaceFromServer({getSnapshot: () => workspaceStub(), onApplied: snapshot => { applied = snapshot; }});
  assert.ok(applied, 'onApplied should receive the normalized remote snapshot');
  assert.equal(applied.active, 'remote');
  assert.equal(applied.accounts[0].stocks[0].sector, '', 'loadWorkspace cleaning must run on the remote value');
  assert.equal(calls.filter(call => call.method === 'PUT').length, 0, 'no echo PUT when the remote document exists');
});

test('dirty protection keeps local edits and pushes the latest snapshot', async () => {
  installLocalStorage();
  const calls = [];
  globalThis.fetch = async (url, init = {}) => {
    calls.push({url, method: init.method ?? 'GET', body: init.body});
    if (init.method === 'PUT') return {ok: true, json: async () => ({key: 'web-workbench', value: null, revision: 2, updated_at: null})};
    return {ok: true, json: async () => ({key: 'web-workbench', value: {accounts: [], active: 'stale', threads: [], activeThreads: {}, reportFiles: [], stationBriefs: [], market: 'CN', sources: {}, paused: false}, revision: 1, updated_at: null})};
  };
  markWorkspaceDirty();
  let applied = null;
  await syncWorkspaceFromServer({getSnapshot: () => workspaceStub(), onApplied: snapshot => { applied = snapshot; }});
  assert.equal(applied, null, 'dirty local state must not be overwritten by a stale remote snapshot');
  scheduleWorkspacePush(() => workspaceStub({active: 'fresh'}));
  await new Promise(resolve => setTimeout(resolve, 500));
  const put = calls.find(call => call.method === 'PUT');
  assert.ok(put, 'dirty workspace must be pushed after the debounce window');
  assert.equal(JSON.parse(put.body).value.active, 'fresh', 'the pushed snapshot must be the latest local state');
});

test('remote failures stay silent and keep the local cache intact', async () => {
  installLocalStorage({'firewatcher_workbench_v1': JSON.stringify(workspaceStub())});
  globalThis.fetch = async () => { throw new Error('backend offline'); };
  await syncWorkspaceFromServer({getSnapshot: () => workspaceStub()});
  globalThis.fetch = async () => ({ok: false, status: 500, json: async () => ({})});
  await syncWorkspaceFromServer({getSnapshot: () => workspaceStub()});
  assert.ok(globalThis.localStorage.getItem('firewatcher_workbench_v1'), 'local cache must survive remote failures');
});

test('non-document stub payloads do not crash the pull flow', async () => {
  installLocalStorage();
  globalThis.fetch = async () => ({ok: true, json: async () => ({})});
  await syncWorkspaceFromServer({getSnapshot: () => workspaceStub()});
  globalThis.fetch = async () => ({ok: true, json: async () => ({key: 'web-workbench', value: 'not-an-object', revision: 2, updated_at: null})});
  await syncWorkspaceFromServer({getSnapshot: () => workspaceStub()});
});

test('chart annotation doc keys follow the hex rule and sync via the workspace-docs API', async () => {
  installLocalStorage({'firewatch.chart-annotations.v1:["acct","sz002815","daily","raw"]': JSON.stringify([{type: 'line', start: {time: '2026-12-01', price: 10}, end: {time: '2026-12-02', price: 12}}])});
  const localKey = 'firewatch.chart-annotations.v1:["acct","sz002815","daily","raw"]';
  const docKey = annotationDocKey(localKey);
  assert.match(docKey, /^web-annot-[A-Za-z0-9_.:-]{1,160}$/);
  assert.ok(docKey.length <= 160);
  const calls = [];
  globalThis.fetch = async (url, init = {}) => {
    calls.push({url, method: init.method ?? 'GET', body: init.body});
    if (init.method === 'PUT') return {ok: true, json: async () => ({key: docKey, value: [], revision: 1, updated_at: null})};
    return {ok: true, json: async () => ({key: docKey, value: [{type: 'line', start: {time: '2026-12-01', price: 10}, end: {time: '2026-12-02', price: 12}}], revision: 1, updated_at: null})};
  };
  const remote = await pullAnnotation(localKey, 'acct');
  assert.ok(Array.isArray(remote) && remote.length === 1, 'pull should return the remote annotation array');
  scheduleAnnotationPush(localKey, 'acct', [{type: 'rectangle', start: {time: '2026-12-03', price: 11}, end: {time: '2026-12-04', price: 13}}]);
  await new Promise(resolve => setTimeout(resolve, 500));
  const put = calls.find(call => call.method === 'PUT');
  assert.ok(put, 'local annotation edits must be pushed');
  assert.ok(put.url.includes('/api/workspace-docs/web-annot-'), 'annotation PUT targets the hex doc key');
  assert.ok(put.url.includes('account=acct'));
  deleteAnnotationsForAccount('acct');
  const del = calls.find(call => call.method === 'DELETE');
  assert.ok(del, 'account removal must DELETE remote annotation documents');
  assert.ok(del.url.includes('/api/workspace-docs/web-annot-'));
});

test('workspace-sync.js keeps its import direction away from the app shell', () => {
  const source = readFileSync(new URL('../src/workspace-sync.js', import.meta.url), 'utf8');
  const imports = [...source.matchAll(/import .* from '\.\/([\w-]+)\.js'/g)].map(match => match[1]);
  assert.ok(!imports.includes('main'), 'workspace-sync.js must not import main.js');
  assert.ok(!imports.includes('bootstrap'), 'workspace-sync.js must not import bootstrap.js');
  assert.ok(!imports.includes('workspace-state'), 'workspace-sync.js must not import workspace-state.js (cycle risk)');
});