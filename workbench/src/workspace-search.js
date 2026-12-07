// Search, sliding selection and shortcut keycaps adapted from Lucian #046 and #471.
// MIT © 2026 Seokwoooo · https://lucianlabs.dev/uxui-prompt/
import './workspace-search.css';
import {displayTicker} from './state.js';
import {renderIcons} from './icons.js';

export function mountWorkspaceSearch({stocks, resolveStock, openStock, openView, openResearch}) {
  const dialog = document.getElementById('workspace-search-dialog');
  const trigger = document.getElementById('workspace-search-open');
  const input = document.getElementById('workspace-query');
  const list = document.getElementById('workspace-results');
  const empty = document.getElementById('workspace-no-results');
  const mac = /Mac|iPhone|iPad/.test(navigator.platform);
  trigger.querySelector('kbd').textContent = mac ? '⌘ K' : 'Ctrl K';
  trigger.setAttribute('aria-keyshortcuts', mac ? 'Meta+K' : 'Control+K');
  let entries = [], selected = -1;

  function matches(text, query) { return text.toLowerCase().includes(query.toLowerCase()); }
  function highlight(node, text, query) {
    const offset = query ? text.toLowerCase().indexOf(query.toLowerCase()) : -1;
    if (offset < 0) { node.textContent = text; return; }
    const mark = document.createElement('mark');
    mark.textContent = text.slice(offset, offset + query.length);
    node.append(text.slice(0, offset), mark, text.slice(offset + query.length));
  }
  function select(index, scroll = false) {
    list.children[selected]?.setAttribute('aria-selected', 'false');
    selected = index;
    const row = list.children[selected];
    if (!row) { input.removeAttribute('aria-activedescendant'); return; }
    row.setAttribute('aria-selected', 'true');
    input.setAttribute('aria-activedescendant', row.id);
    list.style.setProperty('--command-y', row.offsetTop + 'px');
    list.style.setProperty('--command-h', row.offsetHeight + 'px');
    if (scroll) row.scrollIntoView({block:'nearest'});
  }
  function render() {
    const query = input.value.trim();
    const pages = Array.from(document.querySelectorAll('.app-nav [data-view], #settings-open, #research-toggle'), node => ({
      name: node.textContent.trim(), glyph: node.querySelector('svg')?.cloneNode(true), detail: '工作台',
      run: node.id === 'research-toggle' ? openResearch : () => openView(node.dataset.view || 'settings'),
    })).filter(entry => matches(entry.name, query));
    const symbols = new Map();
    for (const stock of stocks(Boolean(query))) {
      if (!stock.symbol || symbols.has(stock.symbol)) continue;
      if (query && ![stock.symbol, displayTicker(stock.symbol), stock.name, stock.name_en].some(value => value && matches(value, query))) continue;
      symbols.set(stock.symbol, stock.name || displayTicker(stock.symbol));
      if (symbols.size >= (query ? 16 : 4)) break;
    }
    const symbol = query && resolveStock(query);
    if (symbol && !symbols.has(symbol)) symbols.set(symbol, displayTicker(symbol));
    entries = [...pages, ...Array.from(symbols, ([ticker,name]) => ({name, detail: displayTicker(ticker), run: () => openStock(ticker)}))];
    const fragment = document.createDocumentFragment();
    entries.forEach((entry,index) => {
      const row = document.createElement('li');
      row.id = 'workspace-option-' + index;
      row.setAttribute('role','option'); row.setAttribute('aria-selected','false');
      const title = document.createElement('span'); const detail = document.createElement('small');
      highlight(title, entry.name, query); highlight(detail, entry.detail, query);
      const glyph = entry.glyph || document.createElement('i');
      if (!entry.glyph) glyph.dataset.lucide = 'activity';
      row.append(glyph, title, detail); fragment.append(row);
    });
    selected = -1;
    list.replaceChildren(fragment);
    renderIcons(list);
    empty.hidden = Boolean(entries.length);
    list.parentElement.scrollTop = 0;
    select(entries.length ? 0 : -1);
  }
  function open() {
    if (dialog.open || document.querySelector('dialog:modal')) return;
    input.value = '';
    dialog.showModal(); render(); input.focus();
  }
  function run(index) {
    if (!entries[index]) return;
    dialog.close(); entries[index].run();
  }
  trigger.addEventListener('click', open);
  document.getElementById('workspace-search-close').addEventListener('click', () => dialog.close());
  dialog.addEventListener('click', event => {
    const box = dialog.getBoundingClientRect();
    if (event.target === dialog && (event.clientX < box.left || event.clientX > box.right || event.clientY < box.top || event.clientY > box.bottom)) dialog.close();
  });
  document.addEventListener('keydown', event => {
    if (!(mac ? event.metaKey : event.ctrlKey) || event.altKey || event.shiftKey || event.key.toLowerCase() !== 'k' || event.isComposing || event.repeat) return;
    if (!dialog.open && document.querySelector('dialog:modal')) return;
    event.preventDefault();
    if (dialog.open) dialog.close(); else open();
  });
  input.addEventListener('input', render);
  input.addEventListener('keydown', event => {
    if (event.isComposing || !entries.length) return;
    if (event.key === 'Enter') { event.preventDefault(); run(selected); }
    if (event.key !== 'ArrowDown' && event.key !== 'ArrowUp') return;
    event.preventDefault();
    select((selected + (event.key === 'ArrowDown' ? 1 : entries.length - 1)) % entries.length, true);
  });
  function rowIndex(event) {
    const row = event.target.closest('[role="option"]');
    return row ? Array.prototype.indexOf.call(list.children, row) : -1;
  }
  list.addEventListener('pointermove', event => { const i = rowIndex(event); if (event.pointerType === 'mouse' && i >= 0 && i !== selected) select(i); });
  list.addEventListener('click', event => run(rowIndex(event)));
}
