import {reviewLimit} from './ranked-review.js';
import {displayTicker} from './state.js';
import {selectedMarket, marketName} from './market-scope.js';
import {replaceSelectOptions} from './select-control.js';
import {marketStamp, sign} from './market-state.js';
import {setSortHeaders} from './table-sort.js';
import {metrics, metricValue, rangeFields, readPoolFilters, selectPoolRows} from './pool-filters.js';

const $ = id => document.getElementById(id);
const batchSize = 32;
const exchanges = {CN: {sh: '上交所', sz: '深交所', bj: '北交所'}, US: {OQ: '纳斯达克', N: '纽交所', A: 'NYSE American', P: 'NYSE Arca', PK: 'OTC'}};
const fixedColumns = ['price', 'change_pct', 'amplitude', 'volume', 'turnover_amount'];
const labels = {name: '证券名称', code: '代码', quote_time: '报价时间'};

export function createCandidateScreen({el, button, quotes, subscribe, research, openStock, enabled, account,
  localData, preferredName, addStock, editStock, removeStock, renderIcons, canScreen, retryLocal}) {
  const form = $('candidate-filters'), summary = $('candidate-summary'), list = $('candidate-results');
  const nodes = new Map(), headerRow = $('candidate-extra-col').parentElement;
  let mode, market, owner, lastScope, offset = 0, total = 0, stocks = [], controller, failure = false;
  let filters = readPoolFilters({}), formMetric = '', matches = [], columns = [...fixedColumns, 'turnover_pct'];
  let headerKey, orderChanged = false;
  const directory = () => mode === 'signals';

  // Lucian UX/UI Prompt #305 · MIT License (c) 2026 Seokwoooo. https://lucianlabs.dev/uxui-prompt/
  const extraFilters = $('stock-filter-drawer'), filterTrigger = $('stock-filter-open');
  const filterCount = $('stock-filter-count'), filterPreview = $('stock-filter-preview');
  let previewRows = [];
  function openFilters() {
    if (!extraFilters.open) extraFilters.showModal();
    filterTrigger.setAttribute('aria-expanded', 'true');
    updateFilterPreview();
  }
  filterTrigger.addEventListener('click', openFilters);
  $('stock-filter-close').addEventListener('click', () => extraFilters.close());
  extraFilters.addEventListener('close', () => filterTrigger.setAttribute('aria-expanded', 'false'));
  extraFilters.addEventListener('keydown', (event) => {
    if (event.key !== 'Escape' || event.defaultPrevented || event.isComposing) return;
    event.preventDefault();
    extraFilters.close();
  });
  extraFilters.addEventListener('click', (event) => {
    if (event.target !== extraFilters) return;
    const rect = extraFilters.getBoundingClientRect();
    if (event.clientX < rect.left || event.clientX > rect.right || event.clientY < rect.top || event.clientY > rect.bottom) {
      extraFilters.close();
    }
  });
  form.addEventListener('invalid', (event) => {
    if (extraFilters.contains(event.target)) openFilters();
  }, true);
  form.addEventListener('input', updateFilterPreview);
  form.addEventListener('change', updateFilterPreview);

  function updateFilterPreview() {
    if (!extraFilters.open) return;
    const draft = readPoolFilters(Object.fromEntries(new FormData(form)));
    const reload = directory() && (draft.q !== filters.q || draft.concept !== filters.concept || draft.exchange !== filters.exchange);
    const count = reload || controller || failure ? null : selectPoolRows(previewRows, draft, directory()).length;
    const message = reload ? '应用后查询目录' : count == null ? '目录结果暂不可用'
      : `${directory() ? '本批预计' : '预计'}匹配 ${count} 只`;
    if (message !== filterPreview.textContent) filterPreview.textContent = message;
  }

  for (const {metric, low, high, unit} of rangeFields.slice(1)) {
    const label = metrics[metric].label;
    const group = el('div', 'pool-range-field'), pair = el('span', 'pool-range');
    const field = (key, side) => {
      const input = el('input');
      input.type = 'number';
      input.name = key;
      input.step = metric === 'volume' ? '1' : 'any';
      if (!['pe', 'pb', 'from_open'].includes(metric)) input.min = '0';
      input.placeholder = side;
      input.setAttribute('aria-label', label + side + (unit ? '（' + unit + '）' : ''));
      return input;
    };
    pair.append(field(low, '下限'), el('span', '', '–'), field(high, '上限'));
    const unitLabel = unit || (metric === 'price' ? '报价币种' : '');
    group.append(el('span', '', label + (unitLabel ? '（' + unitLabel + '）' : '')), pair);
    const valuation = ['price', 'pe', 'pb', 'market_cap', 'float_cap'].includes(metric);
    $(valuation ? 'pool-valuation' : 'pool-activity').append(group);
  }

  const presets = {
    activity: {minimum: '1', relative_volume: '1.5', metric: 'relative_volume', direction: 'desc'},
    valuation: {peMin: '0.01', pe: '15', pbMin: '0.01', pb: '2', metric: 'pe', direction: 'asc'},
    range: {amplitudeMax: '3', metric: 'amplitude', direction: 'asc'},
  };
  for (const control of form.querySelectorAll('[data-pool-preset]')) {
    control.onclick = () => {
      for (const {low, high} of rangeFields) {
        form.elements[low].value = '';
        form.elements[high].value = '';
      }
      for (const [key, value] of Object.entries(presets[control.dataset.poolPreset])) form.elements[key].value = value;
      form.elements.direction.disabled = false;
      form.requestSubmit();
    };
  }

  function newRow(entry) {
    const {stock, ticker, watched} = entry;
    const node = el('tr'), identity = el('th'), name = button(entry.name, 'market-text-link', null, () => openStock(stock.symbol));
    identity.scope = 'row';
    const meta = el('small');
    identity.append(name, meta);
    const values = Array.from({length: columns.length}, () => el('td', 'market-number'));
    const stamp = el('td', 'pool-row-stamp'), actions = el('td', 'pool-row-actions');
    actions.append(button('研究', 'button', null, () => research(stock.symbol), '研究 ' + ticker));
    if (mode === 'watch') {
      actions.append(button('', 'icon-button', 'pencil', () => editStock(stock), '调整板块'),
        button('', 'icon-button', 'trash-2', () => removeStock(stock.symbol), '移除自选'));
    } else {
      const control = button('', 'icon-button', watched ? 'bookmark-check' : 'bookmark-plus',
        () => addStock({symbol: stock.symbol, name: entry.name, sector: stock.sector || ''}), watched ? '已加入自选' : '加入自选');
      control.disabled = watched;
      actions.append(control);
    }
    node.append(identity, el('td', 'market-number pool-ticker', ticker), ...values, stamp, actions);
    return {node, name, meta, values, stamp, watched};
  }

  function message(text) {
    nodes.clear();
    const cell = el('td', 'pool-table-empty', text);
    cell.colSpan = columns.length + 4;
    const row = el('tr');
    row.append(cell);
    list.replaceChildren(row);
  }

  function setOrder(next) {
    // A header changes the committed sort only; the user may be drafting other filters.
    filters = {...filters, metric: next.key, ascending: next.direction === 'asc'};
    form.elements.metric.value = next.key;
    form.elements.direction.value = next.direction === 'asc' ? 'asc' : 'desc';
    form.elements.direction.disabled = !next.key;
    update(true);
  }

  function updateHeaders() {
    const extra = [formMetric, ...filters.ranges.map(r => r.metric), mode === 'recommended' ? 'relative_volume' : '']
      .filter(key => Object.hasOwn(metrics, key) && !fixedColumns.includes(key));
    const dynamic = extra.length ? [...new Set(extra)] : ['turnover_pct'];
    const next = [...fixedColumns, ...dynamic];
    if (next.join() !== columns.join()) {
      columns = next;
      const head = $('candidate-extra-col');
      for (const th of headerRow.querySelectorAll('[data-extra]')) th.remove();
      let last = head;
      for (const key of dynamic.slice(1)) {
        const th = el('th', '', metrics[key].label);
        th.scope = 'col'; th.dataset.extra = key;
        last.after(th); last = th;
      }
      nodes.clear(); list.replaceChildren();
    }
    const key = [filters.metric, filters.ascending, ...columns].join();
    if (headerKey === key) return;
    headerKey = key;
    const headerSort = [
      {key: 'name', type: 'text'}, {key: 'code', type: 'text'},
      ...columns.map(key => ({key, type: 'number', label: metrics[key].label})),
      {key: 'quote_time', type: 'date'}, null,
    ];
    setSortHeaders(headerRow, headerSort, {key: filters.metric, direction: filters.ascending ? 'asc' : 'desc'}, setOrder);
    // Keep a loading/empty row spanning all columns after a column appears or disappears.
    const empty = list.querySelector('.pool-table-empty');
    if (empty) empty.colSpan = columns.length + 4;
  }

  function update(reorder = false) {
    if (!mode) return;
    updateHeaders();
    if (controller || failure) return;
    const data = directory() ? {rows: stocks} : localData();
    const watch = new Set(account().stocks.map(s => s.symbol));
    const rows = data.rows.map(stock => ({stock, quote: enabled() ? quotes.get(stock.symbol) ?? stock.quote : null,
      name: stock.name || preferredName(stock.symbol), ticker: displayTicker(stock.symbol), watched: watch.has(stock.symbol)}));
    previewRows = rows;
    updateFilterPreview();
    const ranked = selectPoolRows(rows, filters, directory());
    if (reorder || !matches.length) matches = ranked;
    else {
      // Keep rows the user could already see in place while applying live eligibility.
      const current = new Map(ranked.map(entry => [entry.stock.symbol, entry]));
      const retained = [];
      for (const {stock} of matches) {
        const entry = current.get(stock.symbol);
        if (!entry) continue;
        retained.push(entry);
        current.delete(stock.symbol);
      }
      matches = [...retained, ...current.values()];
    }
    orderChanged = ranked.some(({stock}, index) => stock.symbol !== matches[index]?.stock.symbol);
    const covered = rows.filter(r => Number.isFinite(r.quote?.price)).length;
    const batch = directory() && total ? `目录 ${offset + 1}–${offset + rows.length} / ${total} · 本批` : '当前范围';
    const caption = `${batch} ${rows.length} 只 · 匹配 ${matches.length} 只 · ${enabled() ? '有报价 ' + covered + ' 只' : '报价已停用'}`
      + (directory() && filters.metric ? ' · 仅在本批排序' : '')
      + (orderChanged ? ' · 可重新应用筛选更新顺序' : '');
    if (summary.textContent !== caption) summary.textContent = caption;
    $('pool-agent-research').disabled = !matches.length;
    $('pool-agent-research').textContent = matches.length ? '复核前 ' + Math.min(matches.length, reviewLimit) + ' 只' : '复核筛选结果';
    $('pool-screening').hidden = !matches.length || !canScreen();
    $('pool-details').textContent = data.caption || '';
    $('pool-details').hidden = !data.caption;
    if (!matches.length) {
      message(data.rows.length ? '没有符合条件的股票。可放宽筛选条件或重置。' : data.empty || '当前目录没有符合条件的证券。');
      if (data.status === 'failed') list.firstChild.firstChild.append(button('重试', 'button', null, retryLocal));
      return;
    }
    list.querySelector('.pool-table-empty')?.parentElement.remove();
    const keep = new Set(matches.map(r => r.stock.symbol));
    for (const [symbol, refs] of nodes) if (!keep.has(symbol)) { refs.node.remove(); nodes.delete(symbol); }
    const focused = document.activeElement;
    let iconsChanged = false;
    matches.forEach((entry, i) => {
      const {stock, quote, name} = entry;
      let refs = nodes.get(stock.symbol);
      if (!refs || refs.watched !== entry.watched) {
        refs?.node.remove();
        refs = newRow(entry);
        nodes.set(stock.symbol, refs);
        iconsChanged = true;
      }
      refs.name.textContent = name;
      refs.meta.textContent = data.sectors?.[stock.sector] || '';
      const currency = quote?.quote_currency || quote?.currency || stock.currency || '';
      columns.forEach((key, index) => {
        const value = metricValue(key, quote, stock);
        const unit = Number.isFinite(value) && ['price', 'turnover_amount', 'market_cap', 'float_cap'].includes(key) ? ' ' + currency : '';
        refs.values[index].textContent = metrics[key].format(value) + unit;
        refs.values[index].classList.toggle('market-placeholder', !Number.isFinite(value));
        if (key === 'change_pct') refs.values[index].dataset.sign = sign(value);
      });
      refs.stamp.textContent = quote?.as_of ? marketStamp(quote).slice(5) + (quote.stale ? ' · 快照' : '') : quote ? '腾讯榜单快照' : '暂无报价';
      const before = list.children[i] ?? null;
      if (before === refs.node) return;
      if (refs.node.parentNode === list && typeof list.moveBefore === 'function') list.moveBefore(refs.node, before);
      else list.insertBefore(refs.node, before);
    });
    if (list.contains(focused) && focused !== document.activeElement) focused.focus({preventScroll: true});
    if (iconsChanged) renderIcons();
  }

  async function load() {
    controller?.abort();
    const current = new AbortController();
    controller = current; failure = false; stocks = []; matches = []; orderChanged = false;
    previewRows = [];
    updateFilterPreview();
    updateHeaders();
    $('pool-agent-research').disabled = true; $('pool-screening').hidden = true;
    $('candidate-prev').disabled = $('candidate-next').disabled = true;
    summary.textContent = '正在读取' + marketName() + '目录…';
    message('正在读取证券列表…');
    subscribe();
    try {
      const params = new URLSearchParams({market, offset, limit: batchSize, q: filters.q, concept: filters.concept, tag: filters.exchange});
      const response = await fetch('/api/universe/securities?' + params, {signal: AbortSignal.any([current.signal, AbortSignal.timeout(10000)])});
      if (!response.ok) throw new Error();
      const data = await response.json();
      if (current !== controller) return;
      stocks = data.rows; total = data.total;
      controller = null;
      $('candidate-prev').disabled = !offset;
      $('candidate-next').disabled = offset + stocks.length >= total;
      subscribe(); update(true);
    } catch {
      if (current !== controller) return;
      controller = null; failure = true;
      summary.replaceChildren('目录读取失败。', button('重试', 'button', null, load));
      message('暂时无法读取证券目录。');
    }
  }

  function apply() {
    const next = readPoolFilters(Object.fromEntries(new FormData(form)));
    const reload = directory() && (failure || filters.q !== next.q || filters.concept !== next.concept || filters.exchange !== next.exchange);
    filters = next;
    formMetric = next.metric;
    const conditions = [];
    for (const {low, high, metric, unit} of rangeFields) {
      const lo = form.elements[low].value, hi = form.elements[high].value;
      if (!lo && !hi) continue;
      const bounds = lo && hi ? lo + '–' + hi : lo ? '≥ ' + lo : '≤ ' + hi;
      conditions.push(metrics[metric].label + ' ' + bounds + (unit || (metric === 'change_pct' ? '%' : '')));
    }
    if (next.q) conditions.unshift('搜索 · ' + next.q);
    if (next.concept) conditions.unshift('概念 · ' + next.concept);
    for (const key of ['exchange', 'watched', 'freshness']) {
      if (next[key]) conditions.push(form.elements[key].selectedOptions[0].textContent);
    }
    $('candidate-active').replaceChildren(...conditions.map(label => el('span', '', label)));
    const count = new Set(next.ranges.map(range => range.metric)).size
      + [next.concept, next.exchange, next.watched, next.freshness].filter(Boolean).length;
    filterCount.hidden = !count;
    filterCount.textContent = count || '';
    if (extraFilters.open) extraFilters.close();
    if (reload) { offset = 0; void load(); }
    else update(true);
  }
  form.addEventListener('submit', event => {
    event.preventDefault();
    for (const {low, high} of rangeFields) {
      const lo = form.elements[low], hi = form.elements[high];
      if (lo.valueAsNumber > hi.valueAsNumber) {
        openFilters();
        hi.setCustomValidity('上限须大于或等于下限。'); hi.reportValidity(); hi.setCustomValidity('');
        return;
      }
    }
    apply();
  });
  function clearDraft() {
    for (const field of form.elements) {
      if (field.tagName === 'INPUT') field.value = '';
      if (field.tagName === 'SELECT') field.selectedIndex = 0;
    }
    form.elements.metric.value = directory() ? 'change_pct' : '';
    form.elements.direction.disabled = !form.elements.metric.value;
  }
  form.addEventListener('reset', event => {
    event.preventDefault();
    clearDraft();
    apply();
  });
  form.elements.metric.onchange = () => { form.elements.direction.disabled = !form.elements.metric.value; };
  $('pool-sector').addEventListener('change', () => queueMicrotask(() => update(true)));
  $('candidate-prev').onclick = () => { offset = Math.max(0, offset - batchSize); void load(); };
  $('candidate-next').onclick = () => { offset += batchSize; void load(); };

  return {update, symbols: () => stocks.map(s => s.symbol), matchedSymbols: () => matches.map(r => r.stock.symbol),
    reviewRows: () => matches.slice(0, reviewLimit).map(({stock, quote, name}) => {
      const stamp = marketStamp(quote);
      const values = columns.map(key => metrics[key].label + ' ' + metrics[key].format(metricValue(key, quote, stock)));
      return {symbol: stock.symbol, date: stamp.slice(0, 10) || null,
        summary: [name, quote?.quote_currency || quote?.currency || stock.currency,
          stamp ? stamp + (quote.stale ? ' 快照' : '') : '暂无报价', ...values].filter(Boolean).join(' · ')};
    }),
    reviewScope: () => [marketName(), filters.concept, orderChanged ? '沿用表内顺序' : filters.metric
      ? (metrics[filters.metric]?.label ?? labels[filters.metric]) + (filters.ascending ? '升序' : '降序') : '列表顺序',
      [...$('candidate-active').children].map(node => node.textContent).join('，'), summary.textContent,
      '本次仅复核前 ' + Math.min(matches.length, reviewLimit) + ' 只'].filter(Boolean).join(' · '),
    show(next) {
      $('candidate-screen').hidden = !next;
      if (next === mode && market === selectedMarket && owner === account().id) return;
      controller?.abort(); controller = null; failure = false;
      mode = next; market = selectedMarket; owner = account().id;
      offset = 0; stocks = []; matches = []; orderChanged = false; nodes.clear(); list.replaceChildren();
      if (!mode) return;
      // Values with market-specific units or a catalog-only concept must never carry silently into a different scope.
      const scope = JSON.stringify([market, owner, mode]);
      if (scope !== lastScope) {
        if (extraFilters.open) extraFilters.close();
        filterCount.hidden = true;
        lastScope = scope;
        clearDraft();
        formMetric = form.elements.metric.value;
        filters = readPoolFilters({metric: formMetric}); $('candidate-active').textContent = '';
      }
      const venues = directory() && exchanges[market];
      const selectedExchange = filters.exchange;
      replaceSelectOptions(form.elements.exchange, new Option('全部', ''), ...Object.entries(venues || {}).map(([id, title]) => new Option(title, id)));
      form.elements.exchange.value = selectedExchange;
      $('candidate-exchange').hidden = !venues;
      form.elements.exchange.disabled = !venues;
      form.elements.watched.closest('label').hidden = mode === 'watch';
      form.elements.watched.disabled = mode === 'watch';
      $('candidate-pages').hidden = !directory();
      $('candidate-concept').hidden = !directory() || market !== 'CN';
      form.elements.concept.disabled = $('candidate-concept').hidden;
      form.elements.direction.disabled = !form.elements.metric.value;
      $('pool-details').hidden = true;
      if (directory()) void load();
      else update();
    }};
}
