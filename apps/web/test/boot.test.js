// Boots the slimmed workspace end-to-end in happy-dom: loads index.html,
// mounts the view templates, then runs src/bootstrap.js. Asserts the whole
// startup chain completes without throwing and every view root exists once.
import {test} from 'node:test';
import assert from 'node:assert/strict';
import {registerHooks} from 'node:module';
import {readFileSync} from 'node:fs';
import {Window} from 'happy-dom';

const iconsSource = readFileSync(new URL('../src/icons.js', import.meta.url), 'utf8');
const lucideNames = iconsSource.match(/import \{([\s\S]*?)\} from 'lucide'/)[1]
  .split(',').map(name => name.trim()).filter(name => name && name !== 'createIcons');
const lucideStub = 'export function createIcons(){}\n' + lucideNames.map(name => `export const ${name} = {};`).join('\n') + '\n';
registerHooks({
  resolve(specifier, context, nextResolve) {
    if (specifier.endsWith('.css')) return {url: 'data:text/javascript,export%20%7B%7D', shortCircuit: true};
    if (specifier === 'lucide') return {url: 'data:text/javascript,' + encodeURIComponent(lucideStub), shortCircuit: true};
    return nextResolve(specifier, context);
  },
});

const html = readFileSync(new URL('../index.html', import.meta.url), 'utf8');
const bodyHtml = html.split(/<body[^>]*>/)[1].split('</body>')[0]
  .replace(/<script type="module"[^>]*><\/script>/g, '');

function installDom() {
  const win = new Window({url: 'http://localhost/'});
  for (const key of ['document', 'window', 'navigator', 'HTMLElement', 'Element', 'Node', 'Event', 'MouseEvent', 'CustomEvent', 'KeyboardEvent', 'FormData', 'HTMLFormElement', 'HTMLInputElement', 'HTMLSelectElement', 'HTMLTextAreaElement', 'HTMLDialogElement', 'HTMLButtonElement', 'HTMLAnchorElement', 'HTMLImageElement', 'HTMLCanvasElement', 'SVGElement', 'DOMParser', 'XMLHttpRequest', 'CSS']) {
    try { globalThis[key] = win[key]; }
    catch { Object.defineProperty(globalThis, key, {value: win[key], configurable: true, writable: true}); }
  }
  globalThis.addEventListener = win.addEventListener.bind(win);
  globalThis.location = win.location;
  Object.defineProperty(win.HTMLTableElement.prototype, 'tHead', {
    get() { return this.querySelector('thead') ?? {rows: [{cells: []}]}; },
    configurable: true,
  });
  Object.defineProperty(win.HTMLTableSectionElement.prototype, 'rows', {
    get() { return [...this.children].filter(child => child.tagName === 'TR'); },
    configurable: true,
  });
  const popoverStub = {
    get() {
      const target = this.getAttribute('popovertarget');
      return target ? document.getElementById(target) : null;
    },
    configurable: true,
  };
  Object.defineProperty(win.HTMLButtonElement.prototype, 'popoverTargetElement', popoverStub);
  Object.defineProperty(win.HTMLElement.prototype, 'popoverTargetElement', popoverStub);
  win.HTMLElement.prototype.hidePopover = function () {};
  win.HTMLElement.prototype.showPopover = function () {};
  win.HTMLElement.prototype.matches = function (selector) {
    if (selector === ':popover-open') return false;
    return Element.prototype.matches.call(this, selector);
  };
  document.body.innerHTML = bodyHtml;
}

function installBrowserStubs() {
  globalThis.fetch = async (url) => {
    if (String(url).includes('/api/research-catalog')) {
      return {ok: true, json: async () => ({boards: {}, stocks: {}})};
    }
    return {ok: true, json: async () => ({}), status: 200};
  };
  globalThis.WebSocket = class {
    static OPEN = 1;
    constructor() { this.readyState = 0; this.addEventListener = () => {}; this.close = () => {}; this.send = () => {}; }
  };
  const store = new Map();
  globalThis.localStorage = {
    getItem: (key) => store.get(key) ?? null,
    setItem: (key, value) => store.set(key, String(value)),
    removeItem: (key) => store.delete(key),
    clear: () => store.clear(),
  };
  globalThis.matchMedia = () => ({matches: false, addEventListener: () => {}, removeEventListener: () => {}});
  globalThis.CSS = {supports: () => false};
  globalThis.Option = class Option {
    constructor(text, value) { this.text = text; this.value = value; }
  };
  globalThis.getComputedStyle = () => ({getPropertyValue: () => '', width: '0px', height: '0px'});
  document.fonts = {load: () => Promise.resolve()};
  globalThis.ResizeObserver = class { observe() {} unobserve() {} disconnect() {} };
  globalThis.MutationObserver = class { observe() {} disconnect() {} };
  if (!globalThis.crypto.randomUUID) {
    Object.defineProperty(globalThis.crypto, 'randomUUID', {
      value: () => 'test-uuid-' + Math.random().toString(36).slice(2),
      configurable: true, writable: true,
    });
  }
  globalThis.location.hash = '';
}

const VIEW_ROOTS = [
  'overview-view', 'station-briefs', 'portfolio-backtest-view', 'detail-view',
  'stocks-view', 'research-view', 'mind-view', 'paper-view', 'skill-library-view',
  'portfolio-optimization-view', 'settings-view', 'tracking-view', 'data-sources-view',
  'evolution-view', 'workspace-shell', 'main', 'research-dock', 'account-dialog', 'notice',
];
const REPRESENTATIVE_IDS = [
  'overview-indices', 'station-brief-form', 'portfolio-form', 'po-form', 'evolution-form',
  'mind-viewport', 'paper-content', 'candidate-results', 'research-report-text',
  'detail-canvas', 'model-form', 'tracking-tasks', 'data-source-providers',
];

test('slimmed workspace boots end-to-end with all view roots mounted exactly once', async () => {
  installDom();
  installBrowserStubs();
  await import('../src/bootstrap.js');
  await new Promise(resolve => setImmediate(resolve));

  const allIds = [...document.querySelectorAll('[id]')].map(node => node.id);
  const duplicates = allIds.filter((id, index) => allIds.indexOf(id) !== index);
  assert.deepEqual(duplicates, [], `duplicate element IDs after boot: ${duplicates.join(', ')}`);

  for (const id of VIEW_ROOTS) {
    const count = document.querySelectorAll(`#${id}`).length;
    assert.equal(count, 1, `view root #${id} should exist exactly once, found ${count}`);
  }
  for (const id of REPRESENTATIVE_IDS) {
    assert.ok(document.getElementById(id), `representative element #${id} missing after boot`);
  }
});