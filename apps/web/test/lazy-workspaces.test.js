// Lazy workspace contract: first navigation loads once, repeat navigation is
// idempotent, a failed load shows a Chinese retry banner, and retrying after
// the failure clears it and initializes the module normally.
import {test} from 'node:test';
import assert from 'node:assert/strict';
import {registerHooks} from 'node:module';
import {readFileSync} from 'node:fs';
import {Window} from 'happy-dom';

const iconsSource = readFileSync(new URL('../src/icons.js', import.meta.url), 'utf8');
const lucideNames = iconsSource.match(/import \{([\s\S]*?)\} from 'lucide'/)[1]
  .split(',').map(name => name.trim()).filter(name => name && name !== 'createIcons');
const lucideStub = 'export function createIcons(){}\n' + lucideNames.map(name => `export const ${name} = {};`).join('\n') + '\n';

let evolutionFails = true;
registerHooks({
  resolve(specifier, context, nextResolve) {
    if (specifier.endsWith('.css')) return {url: 'data:text/javascript,export%20%7B%7D', shortCircuit: true};
    if (specifier === 'lucide') return {url: 'data:text/javascript,' + encodeURIComponent(lucideStub), shortCircuit: true};
    if (specifier.endsWith('/evolution.js') && evolutionFails) {
      return {url: 'data:text/javascript,throw%20new%20Error(%27boom%27)', shortCircuit: true};
    }
    return nextResolve(specifier, context);
  },
});

const html = readFileSync(new URL('../index.html', import.meta.url), 'utf8');
const bodyHtml = html.split(/<body[^>]*>/)[1].split('</body>')[0]
  .replace(/<script type="module"[^>]*><\/script>/g, '');

async function installDom() {
  const win = new Window({url: 'http://localhost/'});
  for (const key of ['document', 'navigator', 'HTMLElement', 'Element', 'Node', 'Event', 'MouseEvent', 'CustomEvent', 'KeyboardEvent', 'FormData', 'HTMLFormElement', 'HTMLInputElement', 'HTMLSelectElement', 'HTMLTextAreaElement', 'HTMLDialogElement', 'HTMLButtonElement', 'HTMLAnchorElement', 'HTMLImageElement', 'HTMLCanvasElement', 'SVGElement', 'DOMParser']) {
    try { globalThis[key] = win[key]; }
    catch { Object.defineProperty(globalThis, key, {value: win[key], configurable: true, writable: true}); }
  }
  globalThis.addEventListener = win.addEventListener.bind(win);
  globalThis.location = win.location;
  globalThis.matchMedia = () => ({matches: false, addEventListener: () => {}, removeEventListener: () => {}});
  globalThis.ResizeObserver = class { observe() {} unobserve() {} disconnect() {} };
  globalThis.MutationObserver = class { observe() {} disconnect() {} };
  globalThis.WebSocket = class {
    static OPEN = 1;
    constructor() { this.readyState = 0; this.addEventListener = () => {}; this.close = () => {}; this.send = () => {}; }
  };
  globalThis.fetch = async () => ({ok: true, json: async () => ({}), status: 200});
  if (!globalThis.crypto.randomUUID) {
    Object.defineProperty(globalThis.crypto, 'randomUUID', {
      value: () => 'test-uuid-' + Math.random().toString(36).slice(2),
      configurable: true, writable: true,
    });
  }
  const store = new Map();
  globalThis.localStorage = {
    getItem: (key) => store.get(key) ?? null,
    setItem: (key, value) => store.set(key, String(value)),
    removeItem: (key) => store.delete(key),
    clear: () => store.clear(),
  };
  document.body.innerHTML = bodyHtml;
  const main = document.getElementById('main');
  for (const name of ['overview', 'station-briefs', 'portfolio-backtest', 'detail', 'stocks', 'research', 'mind', 'paper', 'skill-library', 'portfolio-optimization', 'settings', 'tracking', 'data-sources', 'evolution']) {
    const mod = await import(`../src/template-${name}.js`);
    const key = Object.keys(mod)[0];
    main.insertAdjacentHTML('beforeend', mod[key]);
  }
  const dialogs = await import('../src/template-global-dialogs.js');
  document.body.insertAdjacentHTML('beforeend', Object.values(dialogs)[0]);
}

test('lazy workspace loads once, is idempotent, shows a Chinese retry banner on failure and recovers on retry', async () => {
  await installDom();
  const navigation = await import('../src/navigation.js');
  navigation.workspaceModules.evolutionDeps = {};

  const first = navigation.ensureLazyView('evolution');
  await assert.rejects(first, /workspace module failed to load/);
  const banner = document.querySelector('#evolution-view .lazy-error-banner');
  assert.ok(banner, 'failure banner missing');
  assert.match(banner.textContent, /加载失败/);
  const retryButton = banner.querySelector('button');
  assert.ok(retryButton, 'retry button missing');

  evolutionFails = false;
  retryButton.click();
  await new Promise(resolve => setImmediate(resolve));
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(document.querySelector('#evolution-view .lazy-error-banner'), null, 'banner should clear after successful retry');

  const second = navigation.ensureLazyView('evolution');
  const third = navigation.ensureLazyView('evolution');
  assert.equal(second, third, 'repeat navigation must reuse the cached instance');
  process.exit(0);
});