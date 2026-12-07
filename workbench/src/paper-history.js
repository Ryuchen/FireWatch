import {displayTicker, normalizeTicker} from './state.js';
import {marketCurrency} from './market-scope.js';
import {runTime} from './research-state.js';
import {setSortHeaders} from './table-sort.js';

const $ = id => document.getElementById(id);
const fills = [
  {key: 'time', type: 'date', label: '成交时间'}, {key: 'symbol', type: 'text', label: '标的'},
  {key: 'side', type: 'text', label: '方向'}, {key: 'quantity', type: 'number', label: '股数'},
  {key: 'price', type: 'number', label: '单价'}, {key: 'amount', type: 'number', label: '成交额'},
  {key: 'fee', type: 'number', label: '费用'}, {key: 'realized', type: 'number', label: '已实现盈亏'},
  null,
];
export const fillColumns = fills.map(column => column?.label ?? '研究依据');
const closures = [
  {key: 'symbol', type: 'text', label: '标的'}, {key: 'opened', type: 'date', label: '建仓时间'},
  {key: 'closed', type: 'date', label: '清仓时间'}, {key: 'quantity', type: 'number', label: '累计买入股数'},
  {key: 'cost', type: 'number', label: '买入总成本'}, {key: 'proceeds', type: 'number', label: '卖出净收入'},
  {key: 'fees', type: 'number', label: '总费用'}, {key: 'profit', type: 'number', label: '清仓净盈亏'},
  null,
];
const historyColumns = {fills, closures};

export function ledgerPageOptions(sort, cursor, through, filters = {}) {
  if (!sort.key) return {before: cursor, filters};
  return {filters: {...filters, order: sort.key, direction: sort.direction, offset: cursor, through}};
}

export function createPaperHistory({account, request, table, el, button, fillRow, amount, openStock, fillSign, renderIcons}) {
  const form = $('paper-history-filter'), status = $('paper-history-status'), more = $('paper-history-more');
  const tabs = [...document.querySelectorAll('[data-journal]')];
  const sorts = {fills: {}, closures: {}};
  let mode = 'fills', scope, latest, symbol, side, cycle, cursor, through, generation = 0, grid, retry;

  function closureRow(record) {
    const row = el('tr'), identity = el('th'), profit = el('td', 'paper-number');
    identity.scope = 'row';
    identity.append(button(displayTicker(record.symbol), 'stock-graph-link', null, () => openStock(record.symbol)));
    fillSign(profit, record.profit);
    const details = button('查看成交', 'button', null, () => {
      cycle = record;
      form.elements.symbol.value = displayTicker(record.symbol);
      form.elements.side.value = '';
      symbol = record.symbol;
      side = '';
      switchMode('fills', true);
    });
    const action = el('td'); action.append(details);
    row.append(identity, el('td', '', runTime(record.opened_at)), el('td', '', runTime(record.closed_at)),
      el('td', 'paper-number', record.quantity.toLocaleString()), el('td', 'paper-number', amount(record.cost)),
      el('td', 'paper-number', amount(record.proceeds)), el('td', 'paper-number', amount(record.fees)), profit, action);
    return row;
  }

  function showHeaders() {
    setSortHeaders(grid.header, historyColumns[mode], sorts[mode], next => void load(false, next));
  }

  async function load(append = false, requestedSort = sorts[mode]) {
    const ticket = ++generation, currency = marketCurrency(), owner = account().id;
    const columns = historyColumns[mode];
    retry = undefined;
    if (!append) {
      if (grid?.mode !== mode || grid?.scope !== scope) {
        const labels = mode === 'fills' ? fillColumns : columns.map(column => column?.label ?? '明细');
        grid = {...table(mode === 'fills' ? '历史成交' : '清仓盈亏', labels), mode, scope};
        grid.wrapper.hidden = true;
        cursor = through = null;
        $('paper-history-grid').replaceChildren(grid.wrapper);
        showHeaders();
      }
      more.hidden = true;
    }
    more.disabled = true;
    status.textContent = '正在读取…';
    $('paper-history-cycle').hidden = !cycle;
    $('paper-history-cycle').textContent = cycle ? '本轮建仓至清仓 · 查看该股全部成交' : '';
    try {
      const options = ledgerPageOptions(requestedSort, append ? cursor : null, append ? through : null, {
        symbol, side: mode === 'fills' ? side : null, first: cycle?.first_id, last: cycle?.last_id,
      });
      const data = await request(owner, '/' + mode, {currency, ...options});
      if (ticket !== generation || owner !== account().id || currency !== marketCurrency()) return;
      const rows = data[mode].map(mode === 'fills' ? fillRow : closureRow);
      if (append) grid.rows.append(...rows);
      else grid.rows.replaceChildren(...rows);
      grid.wrapper.hidden = !grid.rows.childElementCount;
      sorts[mode] = requestedSort;
      showHeaders();
      cursor = data.next;
      through = data.through;
      more.textContent = '加载更多';
      more.hidden = !cursor;
      status.textContent = grid.rows.childElementCount ? currency + ' · 已显示 ' + grid.rows.childElementCount + ' 条'
        : mode === 'fills' ? '当前筛选范围内没有成交记录。' : '当前筛选范围内没有已清仓的持仓周期。';
      renderIcons();
    } catch (error) {
      if (ticket === generation) {
        status.textContent = error.message;
        retry = () => load(append, requestedSort);
        more.textContent = '重试';
        more.hidden = false;
      }
    } finally { if (ticket === generation) more.disabled = false; }
  }

  function switchMode(next, keepCycle = false) {
    mode = next;
    if (!keepCycle) cycle = null;
    for (const tab of tabs) tab.setAttribute('aria-pressed', String(tab.dataset.journal === mode));
    form.elements.side.closest('label').hidden = mode !== 'fills';
    load();
  }
  for (const tab of tabs) tab.onclick = () => switchMode(tab.dataset.journal);
  more.onclick = () => retry ? retry() : load(Boolean(cursor));
  $('paper-history-cycle').onclick = () => { cycle = null; load(); };
  form.onsubmit = event => {
    event.preventDefault();
    const raw = form.elements.symbol.value.trim();
    const normalized = raw && normalizeTicker(raw);
    if (raw && !normalized) { status.textContent = '请输入完整股票代码，例如 600018.SH。'; return; }
    symbol = normalized;
    side = form.elements.side.value;
    cycle = null;
    load();
  };
  form.onreset = () => { symbol = side = ''; cycle = null; load(); };
  return function sync(lastFill) {
    if ($('paper-view').hidden) return;
    const next = account().id + '/' + marketCurrency();
    if (next === scope && lastFill === latest) return;
    if (next !== scope) {
      form.elements.symbol.value = form.elements.side.value = '';
      cycle = null;
      symbol = side = '';
    }
    scope = next; latest = lastFill;
    load();
  };
}
