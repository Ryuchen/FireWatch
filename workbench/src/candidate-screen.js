import {reviewLimit} from './ranked-review.js';
import {displayTicker} from './state.js';
import {selectedMarket, marketName} from './market-scope.js';
import {replaceSelectOptions} from './select-control.js';
import {marketStamp, sign} from './market-state.js';
import {metrics, metricValue, rangeFields, readPoolFilters, selectPoolRows} from './pool-filters.js';

const $ = id => document.getElementById(id);
const batchSize = 32;
const exchanges = {CN: {sh: '上交所', sz: '深交所', bj: '北交所'}, US: {OQ: '纳斯达克', N: '纽交所', A: 'NYSE American', P: 'NYSE Arca', PK: 'OTC'}};
const fixedColumns = ['price', 'change_pct', 'amplitude', 'volume', 'turnover_amount'];

export function createCandidateScreen({el, button, quotes, subscribe, research, openStock, enabled, account,
  localData, preferredName, addStock, editStock, removeStock, signalLabel, renderIcons, canScreen, retryLocal}) {
  const form = $('candidate-filters'), summary = $('candidate-summary'), list = $('candidate-results');
  const nodes = new Map();
  let mode, market, owner, lastScope, offset = 0, total = 0, stocks = [], controller, failure = false;
  let filters = readPoolFilters({}), matches = [], columns = [...fixedColumns, 'turnover_pct'];
  const directory = () => mode === 'signals';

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
    node.append(identity, ...values, stamp, actions);
    return {node, name, meta, values, stamp, watched};
  }

  function message(text) {
    nodes.clear();
    const cell = el('td', 'pool-table-empty', text);
    cell.colSpan = columns.length + 3;
    const row = el('tr');
    row.append(cell);
    list.replaceChildren(row);
  }

  function update() {
    if (!mode || controller || failure) return;
    const data = directory() ? {rows: stocks} : localData();
    const watch = new Set(account().stocks.map(s => s.symbol));
    const rows = data.rows.map(stock => ({stock, quote: enabled() ? quotes.get(stock.symbol) : null,
      name: stock.name || preferredName(stock.symbol), ticker: displayTicker(stock.symbol), watched: watch.has(stock.symbol)}));
    matches = selectPoolRows(rows, filters, directory());
    const covered = rows.filter(r => Number.isFinite(r.quote?.price)).length;
    const batch = directory() && total ? `目录 ${offset + 1}–${offset + rows.length} / ${total} · 本批` : '当前范围';
    summary.textContent = `${batch} ${rows.length} 只 · 匹配 ${matches.length} 只 · ${enabled() ? '有报价 ' + covered + ' 只' : '报价已停用'}`;
    $('pool-agent-research').disabled = !matches.length;
    $('pool-agent-research').textContent = matches.length ? '复核前 ' + Math.min(matches.length, reviewLimit) + ' 只' : '复核筛选结果';
    $('pool-screening').hidden = !matches.length || !canScreen();
    $('pool-details').textContent = data.caption || '';
    $('pool-details').hidden = !data.caption;
    const extra = [filters.metric, ...filters.ranges.map(r => r.metric), mode === 'recommended' ? 'relative_volume' : '']
      .filter(key => key && !fixedColumns.includes(key));
    const dynamic = extra.length ? [...new Set(extra)] : ['turnover_pct'];
    const next = [...fixedColumns, ...dynamic];
    if (next.join() !== columns.join()) {
      columns = next;
      const head = $('candidate-extra-col');
      for (const th of head.parentElement.querySelectorAll('[data-extra]')) th.remove();
      head.textContent = metrics[dynamic[0]].label;
      let last = head;
      for (const key of dynamic.slice(1)) {
        const th = el('th', '', metrics[key].label);
        th.scope = 'col'; th.dataset.extra = key;
        last.after(th); last = th;
      }
      nodes.clear(); list.replaceChildren();
    }
    if (!matches.length) {
      message(data.rows.length ? '没有符合条件的股票。可放宽筛选条件或重置。' : data.empty || '当前目录没有符合条件的证券。');
      if (data.status === 'failed') list.firstChild.firstChild.append(button('重试', 'button', null, retryLocal));
      return;
    }
    list.querySelector('.pool-table-empty')?.parentElement.remove();
    const keep = new Set(matches.map(r => r.stock.symbol));
    for (const [symbol, refs] of nodes) if (!keep.has(symbol)) { refs.node.remove(); nodes.delete(symbol); }
    let iconsChanged = false;
    matches.forEach((entry, i) => {
      const {stock, quote, ticker, name} = entry;
      let refs = nodes.get(stock.symbol);
      if (!refs || refs.watched !== entry.watched) {
        refs?.node.remove();
        refs = newRow(entry);
        nodes.set(stock.symbol, refs);
        iconsChanged = true;
      }
      refs.name.textContent = name;
      refs.meta.textContent = [ticker, mode === 'recommended' ? signalLabel(stock) : data.sectors?.[stock.sector]].filter(Boolean).join(' · ');
      const currency = quote?.quote_currency || quote?.currency || stock.currency || '';
      columns.forEach((key, index) => {
        const value = metricValue(key, quote, stock);
        const unit = Number.isFinite(value) && ['price','turnover_amount','market_cap'].includes(key) ? ' ' + currency : '';
        refs.values[index].textContent = metrics[key].format(value) + unit;
        if (key === 'change_pct') refs.values[index].dataset.sign = sign(value);
      });
      refs.stamp.textContent = quote ? marketStamp(quote).slice(5) + (quote.stale ? ' · 快照' : '') : '暂无报价';
      if (list.children[i] !== refs.node) list.insertBefore(refs.node, list.children[i] ?? null);
    });
    if (iconsChanged) renderIcons();
  }

  async function load() {
    controller?.abort();
    const current = new AbortController();
    controller = current; failure = false; stocks = []; matches = [];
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
      subscribe(); update();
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
    if (reload) { offset = 0; void load(); }
    else update();
  }
  form.addEventListener('submit', event => {
    event.preventDefault();
    for (const {low, high} of rangeFields) {
      const lo = form.elements[low], hi = form.elements[high];
      if (lo.valueAsNumber > hi.valueAsNumber) {
        if (hi.closest('details')) hi.closest('details').open = true;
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
    reviewScope: () => [marketName(), filters.concept, filters.metric
      ? metrics[filters.metric].label + (filters.ascending ? '升序' : '降序') : '列表顺序',
      [...$('candidate-active').children].map(node => node.textContent).join('，'), summary.textContent,
      '本次仅复核前 ' + Math.min(matches.length, reviewLimit) + ' 只'].filter(Boolean).join(' · '),
    show(next) {
      $('candidate-screen').hidden = !next;
      if (next === mode && market === selectedMarket && owner === account().id) return;
      controller?.abort(); controller = null; failure = false;
      mode = next; market = selectedMarket; owner = account().id;
      offset = 0; stocks = []; matches = []; nodes.clear(); list.replaceChildren();
      if (!mode) return;
      // Values with market-specific units or a catalog-only concept must never carry silently into a different scope.
      const scope = JSON.stringify([market, owner, mode]);
      if (scope !== lastScope) {
        lastScope = scope;
        clearDraft();
        filters = readPoolFilters({metric: form.elements.metric.value}); $('candidate-active').textContent = '';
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
