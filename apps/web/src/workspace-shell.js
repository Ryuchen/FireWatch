// Selection and mobile menu treatments adapted from Lucian UX/UI Prompt #416, #412.
// MIT © 2026 Seokwoooo · https://lucianlabs.dev/uxui-prompt/
import {workspaceKey} from './identity.js';

export function mountWorkspaceShell() {
  const shell = document.getElementById('workspace-shell');
  const dock = document.getElementById('research-dock');
  const toggle = document.getElementById('research-toggle');
  document.body.appendChild(toggle);
  const menu = document.getElementById('workspace-menu');
  const menuToggle = document.getElementById('menu-toggle');
  const nav = menu.querySelector('.app-nav');
  const connStatus = menu.querySelector('.connection');
  const connLabel = document.getElementById('connection');
  if (connStatus && connLabel) {
    const syncConnTip = () => { connStatus.title = connLabel.textContent.trim() || '后端状态'; };
    new MutationObserver(syncConnTip).observe(connLabel, {childList: true, characterData: true, subtree: true});
    syncConnTip();
  }
  const markets = document.getElementById('index-markets');
  const smallMenu = matchMedia('(max-width: 879px)');
  const split = matchMedia('(min-width: 1180px)');
  const collapse = document.getElementById('sidebar-collapse');
  const railKey = 'firewatch.sidebar.collapsed';
  let returnTo;

  function setRail(collapsed) {
    document.body.toggleAttribute('data-sidebar-collapsed', collapsed);
    collapse.setAttribute('aria-expanded', String(!collapsed));
    collapse.title = collapsed ? '展开侧栏' : '收起侧栏';
    collapse.setAttribute('aria-label', collapse.title);
    syncSelection();
  }
  try { setRail(localStorage.getItem(railKey) === 'true'); } catch { setRail(false); }
  collapse.addEventListener('click', () => {
    const collapsed = !document.body.hasAttribute('data-sidebar-collapsed');
    setRail(collapsed);
    try { localStorage.setItem(railKey, String(collapsed)); } catch { /* The preference still applies in this window. */ }
  });

  // Measure the selected control so translated labels and font loading don't
  // leave the highlight at a guessed position.
  function syncSelection() {
    for (const group of [nav, markets]) {
      const current = group.querySelector('button[aria-pressed="true"]');
      const rect = current?.getBoundingClientRect();
      group.toggleAttribute('data-positioned', Boolean(rect?.width));
      if (!rect?.width) continue;
      const frame = group.getBoundingClientRect();
      group.style.setProperty('--selection-x', (rect.left - frame.left) + 'px');
      group.style.setProperty('--selection-y', (rect.top - frame.top) + 'px');
      group.style.setProperty('--selection-width', rect.width + 'px');
      group.style.setProperty('--selection-height', rect.height + 'px');
    }
  }
  const sizes = new ResizeObserver(syncSelection);
  sizes.observe(nav);
  sizes.observe(markets);

  function closeMenu() {
    if (menu.matches(':popover-open')) menu.hidePopover();
  }
  function showMenuDialog(dialog) {
    const trigger = document.activeElement;
    if (menu.matches(':popover-open') && menu.contains(trigger)) {
      const scroll = menu.scrollTop;
      function restoreMenu() {
        const next = document.querySelector('dialog:modal:not(#research-dock)');
        if (next) { next.addEventListener('close', restoreMenu, {once: true}); return; }
        if (smallMenu.matches && !menu.matches(':popover-open')) menu.showPopover({source: menuToggle});
        menu.scrollTop = scroll;
        trigger.focus({preventScroll: true});
      }
      dialog.addEventListener('close', restoreMenu, {once: true});
    }
    dialog.showModal();
  }
  function fitMenu() {
    closeMenu();
    if (smallMenu.matches) {
      menu.setAttribute('popover', 'auto');
      menuToggle.setAttribute('popovertarget', menu.id);
    } else {
      menu.removeAttribute('popover');
      menuToggle.removeAttribute('popovertarget');
    }
    menuToggle.setAttribute('aria-expanded', 'false');
  }
  fitMenu();
  smallMenu.addEventListener('change', fitMenu);
  menu.addEventListener('toggle', event => {
    menuToggle.setAttribute('aria-expanded', String(event.newState === 'open'));
    syncSelection();
  });

  const layout = document.getElementById('research-layout');
  function setWide(wide) {
    shell.toggleAttribute('data-research-wide', wide);
    layout.setAttribute('aria-pressed', String(wide));
    layout.title = wide ? '恢复抽屉宽度' : '加宽抽屉';
    layout.setAttribute('aria-label', layout.title);
    layout.firstElementChild.toggleAttribute('hidden', wide);
    layout.lastElementChild.toggleAttribute('hidden', !wide);
  }
  function fitDrawer() {
    if (dock.hidden) return;
    if (dock.open && dock.matches(':modal')) return;
    const tool = document.querySelector('dialog:modal:not(#research-dock)');
    if (tool) { tool.addEventListener('close', fitDrawer, {once: true}); return; }
    const focus = dock.contains(document.activeElement) ? document.activeElement : null;
    if (dock.open) dock.close();
    dock.showModal();
    focus?.focus({preventScroll: true});
  }
  split.addEventListener('change', fitDrawer);
  function openResearch() {
    if (!dock.hidden) return;
    returnTo = document.activeElement;
    dock.hidden = false;
    shell.dataset.researchOpen = 'true';
    fitDrawer();
    toggle.setAttribute('aria-expanded', 'true');
  }
  function closeResearch(restore = true) {
    if (dock.hidden) return;
    for (const popup of dock.querySelectorAll(':popover-open')) popup.hidePopover();
    if (dock.open) dock.close();
    dock.hidden = true;
    delete shell.dataset.researchOpen;
    setWide(false);
    toggle.setAttribute('aria-expanded', 'false');
    if (restore) {
      const target = returnTo?.isConnected && returnTo.getClientRects().length && returnTo !== document.body ? returnTo : toggle;
      target.focus({preventScroll: true});
    }
  }
  toggle.addEventListener('click', () => {
    if (!dock.hidden) { closeResearch(); return; }
    openResearch();
    const target = document.getElementById(document.getElementById('chat-pane').hidden ? 'ledger-title' : 'prompt');
    target.focus({preventScroll: true});
  });
  layout.addEventListener('click', () => setWide(!shell.hasAttribute('data-research-wide')));
  // Popovers live in the top layer, including when the composer scrolls above a mobile keyboard.
  for (const [triggerId, above] of [['thread-history', false], ['composer-tools', true]]) {
    const trigger = document.getElementById(triggerId);
    const popup = trigger.popoverTargetElement;
    const position = () => {
      const box = trigger.getBoundingClientRect();
      const width = Math.min(above ? 216 : 296, document.documentElement.clientWidth - 16);
      popup.style.width = width + 'px';
      popup.style.left = Math.max(8, Math.min(above ? box.left : box.right - width, document.documentElement.clientWidth - width - 8)) + 'px';
      popup.style[above ? 'bottom' : 'top'] = (above ? window.innerHeight - box.top + 6 : box.bottom + 6) + 'px';
      popup.style.maxHeight = Math.max(60, above ? box.top - 14 : window.innerHeight - box.bottom - 14) + 'px';
    };
    popup.addEventListener('beforetoggle', event => { if (event.newState === 'open') position(); });
    popup.addEventListener('toggle', event => {
      const listen = event.newState === 'open' ? 'addEventListener' : 'removeEventListener';
      window[listen]('resize', position);
      window[listen]('scroll', position, true);
    });
  }
  document.getElementById('composer-menu').addEventListener('click', event => {
    if (!event.target.closest('button')) return;
    const popup = event.currentTarget;
    if (popup.matches(':popover-open')) popup.hidePopover();
  }, true);
  document.getElementById('research-close').addEventListener('click', () => closeResearch());
  dock.addEventListener('cancel', event => { event.preventDefault(); closeResearch(); });
  dock.addEventListener('click', event => {
    if (event.target !== dock || !dock.matches(':modal')) return;
    const box = dock.getBoundingClientRect();
    if (event.clientX < box.left || event.clientX > box.right || event.clientY < box.top || event.clientY > box.bottom) closeResearch();
  });
  dock.addEventListener('keydown', event => {
    if (event.key === 'Escape' && !event.defaultPrevented && !document.querySelector('dialog:modal:not(#research-dock), :popover-open')) {
      event.preventDefault();
      closeResearch();
    }
  });

  const handle = document.getElementById('dock-resizer');
  const key = workspaceKey() + ':dockWidth';
  const maxWidth = () => Math.min(720, Math.max(360, window.innerWidth - 64));
  function applyWidth(width) {
    if (shell.hasAttribute('data-research-wide')) setWide(false);
    const value = Math.max(332, Math.min(Math.round(width), maxWidth()));
    shell.style.setProperty('--research-width', value + 'px');
    return value;
  }
  function saveWidth() {
    try { localStorage.setItem(key, Math.round(dock.getBoundingClientRect().width)); } catch { /* Optional display preference. */ }
  }
  try {
    const saved = Number.parseFloat(localStorage.getItem(key));
    if (Number.isFinite(saved)) shell.style.setProperty('--research-width', Math.max(332, Math.min(720, saved)) + 'px');
  } catch { /* Use the responsive default if site storage is disabled. */ }
  new ResizeObserver(() => {
    const width = dock.getBoundingClientRect().width;
    if (width) {
      handle.setAttribute('aria-valuenow', String(Math.round(width)));
      handle.setAttribute('aria-valuemax', String(maxWidth()));
    }
  }).observe(dock);
  handle.addEventListener('dblclick', () => {
    setWide(false);
    shell.style.removeProperty('--research-width');
    try { localStorage.removeItem(key); } catch { /* Optional display preference. */ }
  });
  handle.addEventListener('keydown', event => {
    if (!['ArrowLeft', 'ArrowRight', 'Home', 'End'].includes(event.key)) return;
    event.preventDefault();
    let width = dock.getBoundingClientRect().width;
    if (event.key === 'Home') width = 332;
    else if (event.key === 'End') width = maxWidth();
    else width += event.key === 'ArrowLeft' ? 24 : -24;
    applyWidth(width);
    saveWidth();
  });
  handle.addEventListener('pointerdown', event => {
    if (event.button !== 0) return;
    event.preventDefault();
    handle.setPointerCapture(event.pointerId);
    document.body.classList.add('dock-resizing');
    const move = next => applyWidth(dock.getBoundingClientRect().right - next.clientX);
    const finish = () => {
      handle.removeEventListener('pointermove', move);
      document.body.classList.remove('dock-resizing');
      saveWidth();
    };
    handle.addEventListener('pointermove', move);
    handle.addEventListener('lostpointercapture', finish, {once: true});
  });
  function navigate() {
    closeMenu();
    if (!dock.hidden && (!split.matches || dock.contains(document.activeElement))) closeResearch(false);
    syncSelection();
  }
  return {openResearch, navigate, syncSelection, showMenuDialog};
}
