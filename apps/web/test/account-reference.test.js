// Wire test for account-reference.js — the smallest workspace factory (47 LOC).
// It imports only dom.js (a leaf, no .css/lucide), so no module stubs are needed;
// this test installs happy-dom globals, mounts the real module against fixture
// DOM, and drives refresh() through its four branches: render, hidden-panel,
// error+retry, and owner-change skip.

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { Window } from 'happy-dom';

let win;
function installDom(html) {
  win = new Window({ url: 'http://localhost/' });
  for (const key of ['document', 'navigator', 'HTMLElement', 'Element', 'Node',
    'Event', 'CustomEvent', 'MouseEvent', 'getComputedStyle']) {
    if (key in win) {
      try { globalThis[key] = win[key]; }
      catch { Object.defineProperty(globalThis, key, { value: win[key], configurable: true, writable: true }); }
    }
  }
  document.body.innerHTML = html;
}

const FIXTURE = `
<section id="account-reference" hidden>
  <p id="account-reference-status"></p>
  <div id="account-reference-content"></div>
</section>`;

const SNAPSHOT = {
  strategy: {
    title: '测试策略',
    rules: ['规则一', '规则二'],
  },
};

test('account-reference renders the strategy snapshot when the account has a reference', async () => {
  installDom(FIXTURE);
  const { createAccountReference } = await import('../src/account-reference.js');
  const account = () => ({ id: 'acct-1', has_reference: true });
  const requests = [];
  const request = async (path) => { requests.push(path); return SNAPSHOT; };
  const { refresh } = createAccountReference({ account, request });
  await refresh();

  const panel = document.getElementById('account-reference');
  assert.equal(panel.hidden, false, 'panel visible for an account with a reference');
  assert.equal(requests.length, 1);
  assert.equal(requests[0], 'accounts/acct-1/reference', 'request path is account-scoped');

  const body = document.getElementById('account-reference-content');
  const details = body.querySelector('details');
  assert.ok(details, 'details element rendered');
  assert.equal(details.querySelector('summary').textContent, '测试策略');
  const rules = details.querySelectorAll('li');
  assert.equal(rules.length, 2);
  assert.equal(rules[0].textContent, '规则一');
  assert.equal(rules[1].textContent, '规则二');
  assert.equal(document.getElementById('account-reference-status').textContent, '', 'status cleared on success');
});

test('account-reference hides the panel and skips the request when the account has no reference', async () => {
  installDom(FIXTURE);
  const { createAccountReference } = await import('../src/account-reference.js');
  const account = () => ({ id: 'acct-2', has_reference: false });
  const requests = [];
  const request = async (path) => { requests.push(path); return SNAPSHOT; };
  const { refresh } = createAccountReference({ account, request });
  await refresh();

  assert.equal(document.getElementById('account-reference').hidden, true);
  assert.equal(requests.length, 0, 'no request when the panel is hidden');
});

test('account-reference shows the error message and a retry button on failure', async () => {
  installDom(FIXTURE);
  const { createAccountReference } = await import('../src/account-reference.js');
  const account = () => ({ id: 'acct-3', has_reference: true });
  const request = async () => { throw new Error('网络错误'); };
  const { refresh } = createAccountReference({ account, request });
  await refresh();

  assert.equal(document.getElementById('account-reference-status').textContent, '网络错误');
  const retry = document.getElementById('account-reference-content').querySelector('button');
  assert.ok(retry, 'retry button rendered');
  assert.equal(retry.textContent, '重试');
});

test('account-reference skips refresh while the owner is unchanged and refetches on owner change', async () => {
  installDom(FIXTURE);
  const { createAccountReference } = await import('../src/account-reference.js');
  let currentId = 'acct-4';
  const account = () => ({ id: currentId, has_reference: true });
  const requests = [];
  const request = async (path) => { requests.push(path); return SNAPSHOT; };
  const { refresh } = createAccountReference({ account, request });

  await refresh();
  assert.equal(requests.length, 1);
  await refresh();
  assert.equal(requests.length, 1, 'second refresh skipped — same owner');
  currentId = 'acct-5';
  await refresh();
  assert.equal(requests.length, 2, 'refetch after owner change');
  assert.equal(requests[1], 'accounts/acct-5/reference');
});
