import {el} from './dom.js';
import {clientId} from './tracking.js';
import {
  codeForSubmit, formatCodeUpper, lastTailToken, mergeCapsules, removeCapsule, replaceTailToken,
} from './stock-capsule-model.js';

export function createStockCapsulePicker({box, input, hiddenInput, suggestBox, onChange, search, resolve, defaultHint}) {
  let selected = [];
  let controller = new AbortController();
  let searchTimer = null;
  let searchSeq = 0;
  let committing = false;

  function statusNode() {
    return box.parentElement?.querySelector('.stock-capsule-status') || null;
  }

  function setStatus(text, isError = false) {
    const node = statusNode();
    if (!node) return;
    if (text) node.textContent = text;
    else node.textContent = defaultHint || `已选 ${selected.length} 只 · 点击 × 移除或继续输入添加`;
    node.dataset.error = String(Boolean(isError));
  }

  function syncHidden() {
    if (hiddenInput) hiddenInput.value = selected.map(item => codeForSubmit(item.symbol)).join(' ');
    onChange?.(selected.map(item => ({...item})));
  }

  function renderCapsules() {
    for (const node of box.querySelectorAll('.stock-capsule')) node.remove();
    const chips = selected.map(item => {
      const chip = el('span', 'stock-capsule');
      chip.dataset.symbol = item.symbol;
      const label = el('span', 'stock-capsule-text', item.name && item.name !== item.symbol
        ? `${item.name} · ${formatCodeUpper(item.symbol)}` : formatCodeUpper(item.symbol));
      const remove = el('button', 'stock-capsule-remove', '×');
      remove.type = 'button';
      remove.disabled = input.disabled;
      remove.setAttribute('aria-label', `移除 ${item.name}`);
      remove.title = '移除';
      remove.addEventListener('click', event => {
        event.stopPropagation();
        selected = removeCapsule(selected, item.symbol);
        renderCapsules();
        syncHidden();
        setStatus('', false);
      });
      chip.append(label, remove);
      return chip;
    });
    const frag = document.createDocumentFragment();
    for (const chip of chips) frag.append(chip);
    box.insertBefore(frag, input);
    input.placeholder = selected.length ? '继续输入名称添加…' : (input.dataset.placeholder || input.placeholder);
  }

  function hideSuggestions() {
    if (!suggestBox) return;
    suggestBox.hidden = true;
    suggestBox.replaceChildren();
  }

  function renderSuggestions(rows, tail) {
    if (!suggestBox) return;
    if (!rows.length) { hideSuggestions(); return; }
    const options = rows.map(row => {
      const btn = el('button', 'stock-capsule-suggest');
      btn.type = 'button';
      btn.setAttribute('role', 'option');
      const name = el('span', 'stock-capsule-suggest-name', row.name);
      const code = el('small', 'stock-capsule-code', formatCodeUpper(row.symbol));
      btn.append(name, code);
      btn.addEventListener('mousedown', event => event.preventDefault());
      btn.addEventListener('click', () => {
        selected = mergeCapsules(selected, [{symbol: row.symbol, name: row.name}]);
        if (tail && input.value.includes(tail)) {
          const replaced = replaceTailToken(input.value, '');
          input.value = replaced;
        } else {
          input.value = '';
        }
        renderCapsules();
        syncHidden();
        setStatus('', false);
        if (input.value.trim()) scheduleSearch();
        else hideSuggestions();
        input.focus();
      });
      return btn;
    });
    suggestBox.replaceChildren(...options);
    suggestBox.hidden = false;
  }

  function scheduleSearch() {
    if (searchTimer) clearTimeout(searchTimer);
    const seq = ++searchSeq;
    searchTimer = setTimeout(async () => {
      const tail = lastTailToken(input.value);
      if (!tail || tail.length > 24) { if (seq === searchSeq) hideSuggestions(); return; }
      try {
        const rows = await search(tail);
        if (seq !== searchSeq || controller.signal.aborted) return;
        renderSuggestions((rows || []).slice(0, 6), tail);
      } catch {
        if (seq === searchSeq) hideSuggestions();
      }
    }, 220);
  }

  async function commitText(textOverride) {
    if (committing) return false;
    const text = (textOverride ?? input.value).trim();
    if (!text) return false;
    committing = true;
    try {
      const resolved = await resolve(text);
      const items = (resolved.items || []).map(item => ({symbol: item.symbol, name: item.name}));
      if (!items.length) throw new Error('没有识别出有效标的');
      selected = mergeCapsules(selected, items);
      if (textOverride === undefined) input.value = '';
      renderCapsules();
      syncHidden();
      hideSuggestions();
      setStatus('', false);
      return true;
    } catch (error) {
      setStatus(error?.message || '名称无法识别，请从候选胶囊中选择', true);
      return false;
    } finally {
      committing = false;
    }
  }

  async function addText(text) {
    return commitText(String(text ?? ''));
  }

  function addStocks(items) {
    selected = mergeCapsules(selected, items);
    renderCapsules();
    syncHidden();
    setStatus('', false);
  }

  async function setText(text) {
    selected = [];
    renderCapsules();
    syncHidden();
    const raw = String(text ?? '').trim();
    if (!raw) return true;
    return commitText(raw);
  }

  function clear() {
    selected = [];
    input.value = '';
    renderCapsules();
    syncHidden();
    hideSuggestions();
    setStatus('', false);
  }

  function setDisabled(flag) {
    input.disabled = Boolean(flag);
    box.classList.toggle('is-disabled', Boolean(flag));
    renderCapsules();
  }

  function onInput() { scheduleSearch(); }

  function onKeydown(event) {
    if (event.key === 'Enter' || event.key === ',' || event.key === '，' || event.key === '、') {
      event.preventDefault();
      void commitText();
    } else if (event.key === 'Backspace' && !input.value && selected.length) {
      selected = selected.slice(0, -1);
      renderCapsules();
      syncHidden();
      setStatus('', false);
    } else if (event.key === 'Escape') {
      hideSuggestions();
    }
  }

  function onBoxClick(event) {
    if (event.target === box && !input.disabled) input.focus();
  }

  function onBlur() {
    setTimeout(() => { if (!box.contains(document.activeElement)) hideSuggestions(); }, 160);
  }

  const signal = controller.signal;
  input.addEventListener('input', onInput, {signal});
  input.addEventListener('keydown', onKeydown, {signal});
  input.addEventListener('blur', onBlur, {signal});
  box.addEventListener('click', onBoxClick, {signal});

  const initialHiddenValue = hiddenInput ? hiddenInput.value : '';
  if (!input.dataset.placeholder) input.dataset.placeholder = input.placeholder;
  renderCapsules();
  syncHidden();
  if (statusNode() && !statusNode().textContent.trim()) setStatus('', false);
  if (initialHiddenValue.trim()) void setText(initialHiddenValue);

  return {
    getSelected: () => selected.map(item => ({...item})),
    getSelectedCodes: () => selected.map(item => item.symbol),
    addStocks, addText, setText, clear, setDisabled, commitText,
    destroy() {
      controller.abort();
      if (searchTimer) clearTimeout(searchTimer);
      searchSeq += 1;
    },
  };
}

async function symbolApi(account, path, {method = 'GET', body, query} = {}) {
  const params = new URLSearchParams({account, ...(query || {})});
  const client = clientId(true);
  const headers = {};
  if (client) headers['X-FireWatch-Client'] = client;
  if (body !== undefined) headers['Content-Type'] = 'application/json';
  const response = await fetch(`/api/symbols${path}?${params}`, {
    method, headers, body: body !== undefined ? JSON.stringify(body) : undefined,
    cache: 'no-store', signal: AbortSignal.timeout(15000),
  });
  const data = await response.json().catch(() => ({}));
  if (!response.ok) throw new Error(typeof data.detail === 'string' ? data.detail : '股票名称查询未完成。');
  return data;
}

export async function symbolSearch(accountId, query) {
  const data = await symbolApi(accountId, '/search', {query: {q: query}});
  return data.results || [];
}

export function symbolResolve(accountId, text) {
  return symbolApi(accountId, '/resolve', {method: 'POST', body: {text}});
}
