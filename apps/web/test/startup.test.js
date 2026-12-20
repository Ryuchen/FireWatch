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

function installDom() {
  const win = new Window({url: 'http://localhost/'});
  for (const key of ['document', 'navigator', 'HTMLElement', 'Element', 'Node', 'Event', 'MouseEvent']) {
    try { globalThis[key] = win[key]; }
    catch { Object.defineProperty(globalThis, key, {value: win[key], configurable: true, writable: true}); }
  }
  globalThis.addEventListener = win.addEventListener.bind(win);
  document.body.dataset.entry = 'loading';
  document.body.setAttribute('aria-busy', 'true');
  document.body.innerHTML = `
    <div id="startup-shell" role="status"><p id="startup-message"></p><p id="startup-error" hidden></p><button id="startup-retry" hidden></button></div>
    <section class="identity-entry"><form id="identity-form">
      <h1 id="identity-title"></h1><p id="identity-context"></p>
      <input id="identity-username"><input id="identity-password"><input id="identity-broker">
      <div id="identity-register-fields"></div><p id="identity-error"></p><span id="identity-submit-label"></span>
      <button id="identity-submit"></button><button id="identity-mode"></button><button id="identity-guest"></button>
      <button id="identity-show-password"></button>
    </form></section>
    <button id="identity-user"></button><button id="identity-logout"></button>
    <button id="password-open"></button><div id="password-panel"></div><form id="password-form"><input name="previous"><input name="password"></form><p id="password-status"></p><button id="password-cancel"></button>`;
}

test('startup failure keeps a structured error state and retry returns to login', async () => {
  installDom();
  let fail = true;
  globalThis.fetch = async () => {
    if (fail) throw new Error('backend offline');
    return {ok: true, json: async () => ({user: null, accounts: []})};
  };
  await import('../src/entry.js');
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(document.getElementById('startup-error').hidden, false);
  assert.match(document.getElementById('startup-error').textContent, /无法打开|后端|失败/);
  assert.equal(document.getElementById('startup-retry').hidden, false);
  assert.equal(document.body.getAttribute('aria-busy'), 'false');

  fail = false;
  document.getElementById('startup-retry').click();
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(document.body.dataset.entry, 'login');
  assert.equal(document.getElementById('startup-error').hidden, true);
});
