// Wire tests for the two DOM-only modules that `node --test` could not reach:
// institutional-reports.js and workspace-search.js.  They import .css (vite-only)
// and lucide, and drive real dialogs, selects and keyboard shortcuts, so the
// pure-logic tests never touched their wiring.  The harness stubs those two
// imports, installs happy-dom globals per test, and mounts the real modules
// against fixture DOM — covering the event handlers, fetch params, citation
// guard, pagination and command-palette behaviour end to end.
//
// happy-dom gaps handled here: Window exposes no Option (polyfilled), dialog
// close() dispatches no close event (the abort-on-close wiring is not tested),
// and `dialog:modal` matches nothing (both guards treat that as "no modal",
// which is the same branch the browser takes while nothing else is open).

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { registerHooks } from 'node:module';
import { readFileSync } from 'node:fs';
import { Window } from 'happy-dom';

const iconsSource = readFileSync(new URL('../src/icons.js', import.meta.url), 'utf8');
const lucideNames = iconsSource.match(/import \{([\s\S]*?)\} from 'lucide'/)[1]
  .split(',').map(name => name.trim()).filter(name => name && name !== 'createIcons');
const lucideStub = 'export function createIcons(){}\n' +
  lucideNames.map(name => `export const ${name} = {};`).join('\n') + '\n';

registerHooks({
  resolve(specifier, context, nextResolve) {
    if (specifier.endsWith('.css')) {
      return { url: 'data:text/javascript,export%20%7B%7D', shortCircuit: true };
    }
    if (specifier === 'lucide') {
      return { url: 'data:text/javascript,' + encodeURIComponent(lucideStub), shortCircuit: true };
    }
    return nextResolve(specifier, context);
  },
});

let win;
function installDom(html) {
  win = new Window({ url: 'http://localhost/' });
  for (const key of ['document', 'navigator', 'HTMLElement', 'HTMLDialogElement', 'Element', 'Node',
    'Event', 'CustomEvent', 'KeyboardEvent', 'MouseEvent', 'PointerEvent', 'Option', 'AbortController',
    'AbortSignal', 'getComputedStyle', 'requestAnimationFrame', 'cancelAnimationFrame']) {
    if (key in win) {
      try { globalThis[key] = win[key]; }
      catch { Object.defineProperty(globalThis, key, { value: win[key], configurable: true, writable: true }); }
    }
  }
  if (!navigator.platform) Object.defineProperty(navigator, 'platform', { value: 'macIntel', configurable: true });
  if (typeof globalThis.Option !== 'function') {
    globalThis.Option = function Option(text, value) {
      const option = document.createElement('option');
      option.textContent = String(text);
      option.value = value === undefined ? String(text) : String(value);
      return option;
    };
  }
  document.body.innerHTML = html;
}

const { mountWorkspaceSearch } = await import('../src/workspace-search.js');
const { setupReportLibrary } = await import('../src/institutional-reports.js');

const el = id => document.getElementById(id);

async function until(predicate) {
  const start = Date.now();
  while (!predicate() && Date.now() - start < 1000) {
    await new Promise(resolve => setTimeout(resolve, 5));
  }
  assert.ok(predicate(), 'condition never became true');
}

function mockFetch(payload, calls = []) {
  globalThis.fetch = async (url, options) => {
    calls.push({ url: String(url), signal: options && options.signal });
    return { ok: true, json: async () => payload };
  };
}

function report(id, title, extra = {}) {
  return { id, title, institution: 'AQR Capital Management', region: '美国',
    published: '2026-01-02', first_seen: '2026-01-03', ...extra };
}

const REPORTS_FIXTURE = `
<button id="reports-open">研报</button>
<button id="reports-cite">引用</button>
<button id="reports-close">关闭</button>
<dialog id="reports-dialog">
  <form id="reports-search">
    <input id="reports-query">
    <select id="reports-institution"></select>
    <button type="submit">搜索</button>
  </form>
  <ul id="reports-results"></ul>
  <p id="reports-status"></p>
  <button id="reports-prev">上页</button>
  <nav id="reports-pages"></nav>
  <button id="reports-next">下页</button>
</dialog>
<textarea id="prompt"></textarea>`;

test('reports dialog opens with a search and renders rows, options and pagination', async () => {
  installDom(REPORTS_FIXTURE);
  const calls = [];
  mockFetch({
    items: [report('a'.repeat(24), '研报一'),
      report('b'.repeat(24), '研报二', { institution: 'GIC', region: '瑞士', published: null, first_seen: '2026-02-01' })],
    total: 2, source: 'github', institutions: ['AQR Capital Management', 'GIC'],
  }, calls);
  setupReportLibrary(() => {});
  el('reports-open').click();
  const status = el('reports-status');
  await until(() => status.textContent.includes('篇'));
  assert.equal(status.textContent, '1–2 / 2 篇 · GitHub 索引');
  const rows = el('reports-results').children;
  assert.equal(rows.length, 2);
  const link = rows[0].querySelector('a');
  assert.equal(link.getAttribute('target'), '_blank');
  assert.ok(link.getAttribute('rel').includes('noopener'));
  assert.ok(rows[0].querySelector('small').textContent.includes('AQR Capital Management · 美国 · 2026-01-02 发布'));
  assert.ok(rows[1].querySelector('small').textContent.includes('GIC · 瑞士 · 2026-02-01 收录'));
  assert.deepEqual([...el('reports-institution').options].map(option => option.value),
    ['', 'AQR Capital Management', 'GIC']);
  assert.equal(el('reports-prev').disabled, true);
  assert.equal(el('reports-next').disabled, true);
  assert.equal(el('reports-pages').querySelectorAll('button').length, 1);
  assert.equal(calls.length, 1);
  assert.ok(calls[0].url.startsWith('/api/research-index?'));
  assert.ok(calls[0].url.includes('limit=10'));
  assert.ok(calls[0].url.includes('offset=0'));
});

test('citing a report appends the tag, focuses the composer and closes the dialog', async () => {
  installDom(REPORTS_FIXTURE);
  mockFetch({ items: [report('a'.repeat(24), '研报一')], total: 1, source: 'bundled', institutions: ['AQR Capital Management'] });
  let focused = 0;
  setupReportLibrary(() => { focused++; });
  const prompt = el('prompt');
  prompt.maxLength = 500;
  prompt.value = '问题';
  let inputEvents = 0;
  prompt.addEventListener('input', () => { inputEvents++; });
  el('reports-open').click();
  await until(() => el('reports-status').textContent.includes('篇'));
  el('reports-results').querySelector('button').click();
  assert.equal(prompt.value, '问题\n《研报一》[[report:' + 'a'.repeat(24) + ']]');
  assert.equal(inputEvents, 1);
  assert.equal(focused, 1);
  assert.equal(el('reports-dialog').open, false);
});

test('the ninth citation is refused without touching the prompt', async () => {
  installDom(REPORTS_FIXTURE);
  mockFetch({ items: [report('a'.repeat(24), '研报一')], total: 1, source: 'bundled', institutions: ['AQR Capital Management'] });
  setupReportLibrary(() => {});
  const prompt = el('prompt');
  prompt.maxLength = 5000;
  prompt.value = Array.from({ length: 8 }, (_, index) =>
    `《研报${index + 1}》[[report:${String(index + 1).padStart(24, '0')}]]`).join('\n');
  el('reports-open').click();
  await until(() => el('reports-status').textContent.includes('篇'));
  const before = prompt.value;
  el('reports-results').querySelector('button').click();
  assert.equal(prompt.value, before);
  assert.equal(el('reports-status').textContent, '请缩短问题或减少引用，每个问题最多引用 8 篇。');
  assert.equal(el('reports-dialog').open, true);
});

test('page buttons refetch with the right offset and mark the active page', async () => {
  installDom(REPORTS_FIXTURE);
  const calls = [];
  const items = Array.from({ length: 10 }, (_, index) => report(String(index + 1).padStart(24, '0'), `研报${index + 1}`));
  mockFetch({ items, total: 25, source: 'github', institutions: ['AQR Capital Management'] }, calls);
  setupReportLibrary(() => {});
  el('reports-open').click();
  const status = el('reports-status');
  await until(() => status.textContent.includes('篇'));
  assert.equal(status.textContent, '1–10 / 25 篇 · GitHub 索引');
  assert.equal(el('reports-prev').disabled, true);
  assert.equal(el('reports-next').disabled, false);
  const buttons = [...el('reports-pages').querySelectorAll('button')];
  assert.deepEqual(buttons.map(button => button.getAttribute('aria-label')), ['第 1 页', '第 2 页', '第 3 页']);
  assert.equal(buttons[0].getAttribute('aria-current'), 'page');
  buttons[1].click();
  await until(() => calls.length === 2 && status.textContent.includes('11–20'));
  assert.ok(calls[1].url.includes('offset=10'));
  assert.equal(status.textContent, '11–20 / 25 篇 · GitHub 索引');
  assert.equal(el('reports-prev').disabled, false);
});

test('a failed read offers the retry status and renders nothing', async () => {
  installDom(REPORTS_FIXTURE);
  globalThis.fetch = async () => ({ ok: false, json: async () => ({}) });
  setupReportLibrary(() => {});
  el('reports-open').click();
  const status = el('reports-status');
  await until(() => status.textContent.includes('重试'));
  assert.equal(status.textContent, '暂时无法读取索引，可点击搜索重试。');
  assert.equal(el('reports-results').children.length, 0);
});

const WORKSPACE_FIXTURE = `
<button id="workspace-search-open"><span>搜索</span><kbd></kbd></button>
<dialog id="workspace-search-dialog">
  <input id="workspace-query">
  <ul id="workspace-results"></ul>
  <p id="workspace-no-results" hidden>无结果</p>
  <button id="workspace-search-close">关闭</button>
</dialog>
<nav class="app-nav">
  <button data-view="market">行情</button>
  <button data-view="pool">股票池</button>
</nav>
<button id="settings-open">设置</button>
<button id="research-toggle">研究</button>`;

function mountWorkspace() {
  const calls = { openView: [], openResearch: 0, openStock: [] };
  mountWorkspaceSearch({
    stocks: () => [{ symbol: 'sh600519', name: '贵州茅台' }, { symbol: 'nvda', name: '英伟达' }],
    resolveStock: () => null,
    openStock: ticker => calls.openStock.push(ticker),
    openView: view => calls.openView.push(view),
    openResearch: () => { calls.openResearch++; },
  });
  return calls;
}

test('workspace search opens with page and stock entries and filters on query', () => {
  installDom(WORKSPACE_FIXTURE);
  const calls = mountWorkspace();
  el('workspace-search-open').click();
  assert.equal(el('workspace-search-dialog').open, true);
  const list = el('workspace-results');
  assert.equal(list.children.length, 6); // 4 page entries + 2 stocks
  assert.deepEqual([...list.children].slice(0, 4).map(row => row.querySelector('span').textContent),
    ['行情', '股票池', '设置', '研究']);
  assert.equal(el('workspace-no-results').hidden, true);
  const input = el('workspace-query');
  input.value = '茅';
  input.dispatchEvent(new Event('input', { bubbles: true }));
  assert.equal(list.children.length, 1);
  assert.ok(list.children[0].querySelector('span').textContent.includes('贵州茅台'));
  assert.equal(list.children[0].querySelector('small').textContent, '600519.SH');
  list.children[0].dispatchEvent(new MouseEvent('click', { bubbles: true }));
  assert.equal(el('workspace-search-dialog').open, false);
  assert.deepEqual(calls.openStock, ['sh600519']);
});

test('workspace search runs the selected page entry on Enter', () => {
  installDom(WORKSPACE_FIXTURE);
  const calls = mountWorkspace();
  el('workspace-search-open').click();
  const input = el('workspace-query');
  input.value = '行情';
  input.dispatchEvent(new Event('input', { bubbles: true }));
  assert.equal(el('workspace-results').children.length, 1);
  input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }));
  assert.equal(el('workspace-search-dialog').open, false);
  assert.deepEqual(calls.openView, ['market']);
});

test('workspace search toggles on the platform shortcut and ignores modified keys', () => {
  installDom(WORKSPACE_FIXTURE);
  mountWorkspace();
  const dialog = el('workspace-search-dialog');
  const mac = /Mac|iPhone|iPad/.test(navigator.platform);
  const shortcut = { key: 'k', bubbles: true, cancelable: true };
  if (mac) shortcut.metaKey = true; else shortcut.ctrlKey = true;
  document.dispatchEvent(new KeyboardEvent('keydown', shortcut));
  assert.equal(dialog.open, true);
  document.dispatchEvent(new KeyboardEvent('keydown', shortcut));
  assert.equal(dialog.open, false);
  document.dispatchEvent(new KeyboardEvent('keydown', { ...shortcut, altKey: true }));
  assert.equal(dialog.open, false);
  document.dispatchEvent(new KeyboardEvent('keydown', { key: 'j', bubbles: true, cancelable: true,
    ...(mac ? { metaKey: true } : { ctrlKey: true }) }));
  assert.equal(dialog.open, false);
});