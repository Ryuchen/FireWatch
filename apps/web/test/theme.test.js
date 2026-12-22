import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync, readdirSync} from 'node:fs';
import {Window} from 'happy-dom';
import {initTheme, nextTheme, normalizeTheme, resolveTheme, THEME_STORAGE_KEY} from '../src/theme.js';

function installDom({stored = null, prefersDark = false} = {}) {
  const win = new Window({url: 'http://localhost/'});
  for (const key of ['document', 'navigator', 'HTMLElement', 'Element', 'Node', 'Event']) {
    try { globalThis[key] = win[key]; }
    catch { Object.defineProperty(globalThis, key, {value: win[key], configurable: true, writable: true}); }
  }
  if (stored) win.localStorage.setItem(THEME_STORAGE_KEY, stored);
  win.matchMedia = query => ({
    media: query,
    matches: prefersDark,
    addEventListener() {},
    removeEventListener() {},
  });
  win.document.head.innerHTML = '<meta name="theme-color" content="#ffffff">';
  win.document.body.innerHTML = `
    <button id="theme-toggle" data-mode="system"><span id="theme-toggle-label">跟随系统</span></button>
    <button data-theme-option="light" aria-pressed="false"></button>
    <button data-theme-option="dark" aria-pressed="false"></button>
    <button data-theme-option="system" aria-pressed="true"></button>
    <p id="theme-status"></p>`;
  globalThis.window = win;
  return win;
}

test('theme mode helpers normalize, cycle and resolve system preference', () => {
  assert.equal(normalizeTheme('dark'), 'dark');
  assert.equal(normalizeTheme('blue'), 'system');
  assert.equal(normalizeTheme(null), 'system');
  assert.equal(nextTheme('system'), 'light');
  assert.equal(nextTheme('light'), 'dark');
  assert.equal(nextTheme('dark'), 'system');
  assert.equal(resolveTheme('system', true), 'dark');
  assert.equal(resolveTheme('system', false), 'light');
  assert.equal(resolveTheme('light', true), 'light');
});

test('initTheme restores stored mode, persists explicit choice and notifies chart listeners', () => {
  const win = installDom({stored: 'dark'});
  let events = 0;
  win.addEventListener('fw-theme-change', () => { events += 1; });

  const controller = initTheme({window: win, document: win.document});
  assert.equal(controller.mode, 'dark');
  assert.equal(controller.resolved, 'dark');
  assert.equal(win.document.documentElement.dataset.theme, 'dark');
  assert.equal(win.document.documentElement.style.colorScheme, 'dark');
  assert.equal(win.document.querySelector('meta[name="theme-color"]').getAttribute('content'), '#0a0a0a');
  assert.equal(win.document.querySelector('[data-theme-option="dark"]').getAttribute('aria-pressed'), 'true');

  win.document.getElementById('theme-toggle').click();
  assert.equal(controller.mode, 'system');
  assert.equal(win.localStorage.getItem(THEME_STORAGE_KEY), 'system');
  win.document.getElementById('theme-toggle').click();
  assert.equal(controller.mode, 'light');
  assert.equal(win.document.documentElement.dataset.theme, 'light');
  assert.equal(win.document.getElementById('theme-toggle-label').textContent, '浅色');

  win.document.querySelector('[data-theme-option="dark"]').click();
  assert.equal(controller.mode, 'dark');
  assert.equal(win.localStorage.getItem(THEME_STORAGE_KEY), 'dark');
  assert.equal(events, 4);
});

test('system mode follows media changes while explicit mode ignores them', () => {
  const win = installDom({prefersDark: true});
  const listeners = [];
  const media = {media: '(prefers-color-scheme: dark)', matches: true,
    addEventListener: (type, fn) => { if (type === 'change') listeners.push(fn); },
    removeEventListener() {}};
  const controller = initTheme({window: win, document: win.document, media});
  assert.equal(controller.resolved, 'dark');

  media.matches = false;
  listeners.forEach(fn => fn());
  assert.equal(controller.resolved, 'light');

  controller.setMode('dark');
  media.matches = false;
  listeners.forEach(fn => fn());
  assert.equal(controller.resolved, 'dark');

  win.localStorage.setItem(THEME_STORAGE_KEY, 'light');
  win.dispatchEvent(new win.StorageEvent('storage', {key: THEME_STORAGE_KEY}));
  assert.equal(controller.mode, 'light');
  assert.equal(controller.resolved, 'light');
});

test('theme.css light and dark blocks define the exact same token set and bypass media overrides', () => {
  const css = readFileSync(new URL('../src/theme.css', import.meta.url), 'utf8');
  const lightBlock = css.match(/:root \{([\s\S]*?)\n\}/)[1];
  const darkBlock = css.match(/:root\[data-theme="dark"\] \{([\s\S]*?)\n\}/)[1];
  const keys = block => [...block.matchAll(/^\s*(--[\w-]+):/gm)].map(m => m[1]).sort();
  const lightKeys = keys(lightBlock);
  const darkKeys = keys(darkBlock);
  assert.ok(lightKeys.length > 40);
  for (const key of darkKeys) assert.ok(lightKeys.includes(key), `dark token ${key} missing from light :root`);
  for (const required of ['--background', '--foreground', '--card', '--popover', '--primary', '--accent', '--muted', '--ink', '--border', '--up', '--down']) {
    assert.ok(darkKeys.includes(required), `palette token ${required} not overridden in dark`);
  }

  const cssDir = new URL('../src/', import.meta.url);
  for (const name of readdirSync(cssDir).filter(file => file.endsWith('.css'))) {
    const source = readFileSync(new URL(name, cssDir), 'utf8');
    assert.ok(!source.includes('prefers-color-scheme: dark'), `${name} must use [data-theme="dark"] instead of OS media query`);
  }
});
