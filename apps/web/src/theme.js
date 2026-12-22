export const THEME_STORAGE_KEY = 'fw-theme';
export const THEME_MODES = ['system', 'light', 'dark'];

const MODE_LABELS = {system: '跟随系统', light: '浅色', dark: '深色'};
const RESOLVED_COLORS = {light: '#ffffff', dark: '#0a0a0a'};

export function normalizeTheme(value) {
  return THEME_MODES.includes(value) ? value : 'system';
}

export function nextTheme(mode) {
  const index = THEME_MODES.indexOf(normalizeTheme(mode));
  return THEME_MODES[(index + 1) % THEME_MODES.length];
}

export function resolveTheme(mode, prefersDark) {
  const normalized = normalizeTheme(mode);
  if (normalized === 'system') return prefersDark ? 'dark' : 'light';
  return normalized;
}

export function readStoredTheme(storage) {
  try { return normalizeTheme(storage?.getItem(THEME_STORAGE_KEY)); }
  catch { return 'system'; }
}

export function writeStoredTheme(storage, mode) {
  try { storage?.setItem(THEME_STORAGE_KEY, mode); } catch { /* storage unavailable */ }
}

export function initTheme(env = {}) {
  const doc = env.document ?? globalThis.document;
  const win = env.window ?? doc?.defaultView ?? globalThis.window;
  const root = doc.documentElement;
  const storage = env.storage ?? (() => { try { return win.localStorage; } catch { return null; } })();
  const media = env.media ?? win.matchMedia('(prefers-color-scheme: dark)');
  let mode = readStoredTheme(storage);

  function syncControls(resolved) {
    const toggle = doc.getElementById('theme-toggle');
    if (toggle) {
      const upcoming = nextTheme(mode);
      toggle.dataset.mode = mode;
      toggle.title = `主题：${MODE_LABELS[mode]}，点击切换为${MODE_LABELS[upcoming]}`;
      toggle.setAttribute('aria-label', toggle.title);
      const label = doc.getElementById('theme-toggle-label');
      if (label) label.textContent = MODE_LABELS[mode];
    }
    for (const button of doc.querySelectorAll('[data-theme-option]')) {
      button.setAttribute('aria-pressed', String(button.dataset.themeOption === mode));
    }
    const status = doc.getElementById('theme-status');
    if (status) {
      status.textContent = mode === 'system'
        ? `当前生效：${MODE_LABELS[resolved]}外观（跟随系统）`
        : `当前生效：${MODE_LABELS[resolved]}外观`;
    }
  }

  function apply(nextMode, {persist = true} = {}) {
    mode = normalizeTheme(nextMode);
    if (persist) writeStoredTheme(storage, mode);
    const resolved = resolveTheme(mode, media.matches);
    root.dataset.theme = resolved;
    root.style.colorScheme = resolved;
    const meta = doc.querySelector('meta[name="theme-color"]');
    if (meta) meta.setAttribute('content', RESOLVED_COLORS[resolved]);
    syncControls(resolved);
    win.dispatchEvent(new win.CustomEvent('fw-theme-change', {detail: {mode, theme: resolved}}));
    return resolved;
  }

  doc.getElementById('theme-toggle')?.addEventListener('click', () => apply(nextTheme(mode)));
  for (const button of doc.querySelectorAll('[data-theme-option]')) {
    button.addEventListener('click', () => apply(button.dataset.themeOption));
  }
  media.addEventListener('change', () => { if (mode === 'system') apply('system', {persist: false}); });
  win.addEventListener('storage', event => {
    if (event.key === THEME_STORAGE_KEY) apply(readStoredTheme(storage), {persist: false});
  });

  apply(mode, {persist: false});
  return {get mode() { return mode; }, get resolved() { return root.dataset.theme; }, setMode: mode => apply(mode)};
}
