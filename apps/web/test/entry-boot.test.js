// Full entry.js boot contract in a real module graph: a fresh index.html boot
// reaches the login gate, and guest entry then mounts and opens the workbench.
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

test('entry.js opens login gate and guest click boots workbench without missing-id errors', async () => {
  const win = new Window({url: 'http://localhost/'});
  for (const key of ['document', 'window', 'navigator', 'HTMLElement', 'Element', 'Node', 'Event', 'MouseEvent', 'CustomEvent', 'KeyboardEvent', 'FormData', 'HTMLFormElement', 'HTMLInputElement', 'HTMLSelectElement', 'HTMLTextAreaElement', 'HTMLDialogElement', 'HTMLButtonElement', 'HTMLAnchorElement', 'HTMLImageElement', 'HTMLCanvasElement', 'SVGElement', 'DOMParser', 'XMLHttpRequest', 'CSS']) {
    try { globalThis[key] = win[key]; }
    catch { Object.defineProperty(globalThis, key, {value: win[key], configurable: true, writable: true}); }
  }
  globalThis.addEventListener = win.addEventListener.bind(win);
  globalThis.location = win.location;
  globalThis.addEventListener('error', event => { event.preventDefault?.(); });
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
  win.HTMLDialogElement.prototype.showModal = function () { this.open = true; this.setAttribute('open', ''); };
  win.HTMLDialogElement.prototype.close = function () { this.open = false; this.removeAttribute('open'); };
  Object.defineProperty(win.HTMLTableElement.prototype, 'tHead', {
    get() { return this.querySelector('thead') ?? {rows: [{cells: []}]}; },
    configurable: true,
  });
  Object.defineProperty(win.HTMLTableSectionElement.prototype, 'rows', {
    get() { return [...this.children].filter(child => child.tagName === 'TR'); },
    configurable: true,
  });
  document.body.innerHTML = bodyHtml;
  const fetchCalls = [];
  globalThis.fetch = async (url, init = {}) => {
    fetchCalls.push(String(url));
    if (String(url).includes('/api/identity/session')) return {ok: true, status: 200, json: async () => ({user: null, accounts: []})};
    if (String(url).includes('/api/research-catalog')) return {ok: true, status: 200, json: async () => ({boards: {}, stocks: {}})};
    return {ok: true, status: 200, json: async () => ({})};
  };
  globalThis.WebSocket = class {
    static OPEN = 1;
    constructor() { this.readyState = 0; }
    addEventListener() {}
    close() {}
    send() {}
  };
  const store = new Map();
  globalThis.localStorage = {
    getItem: key => store.get(key) ?? null,
    setItem: (key, value) => store.set(key, String(value)),
    removeItem: key => store.delete(key),
    clear: () => store.clear(),
  };
  const sessStore = new Map();
  globalThis.sessionStorage = {
    getItem: key => sessStore.get(key) ?? null,
    setItem: (key, value) => sessStore.set(key, String(value)),
    removeItem: key => sessStore.delete(key),
    clear: () => sessStore.clear(),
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

  await import('../src/entry.js');
  for (let i = 0; i < 20 && document.body.dataset.entry === 'loading'; i++) {
    await new Promise(resolve => setTimeout(resolve, 20));
  }
  assert.equal(document.body.dataset.entry, 'login', 'fresh visitor should land on login gate');
  assert.equal(document.getElementById('overview-view'), null, 'workbench templates stay unmounted before entry');

  document.getElementById('identity-guest').click();
  for (let i = 0; i < 40 && document.body.dataset.entry !== 'workbench'; i++) {
    await new Promise(resolve => setTimeout(resolve, 25));
  }
  assert.equal(document.body.dataset.entry, 'workbench', 'guest click should enter workbench; startup-error=' + document.getElementById('startup-error')?.textContent);
  assert.ok(document.getElementById('overview-view'), 'overview mounted after guest entry');
  assert.ok(fetchCalls.some(url => url.includes('/api/identity/session')), 'session endpoint requested');
});
