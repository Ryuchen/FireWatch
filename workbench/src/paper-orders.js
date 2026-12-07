import {displayTicker} from './state.js';
import {setSortHeaders} from './table-sort.js';

const $ = id => document.getElementById(id);
const states = {pending: '待确认', withdrawn: '计划已移出', cancelled: '已撤单', filled: '已成交',
  partial: '部分成交，余量已撤', unfilled: '未成交，全部已撤', blocked: '已拦截', expired: '到期未确认'};
const columns = [{key: 'day', type: 'date', label: '执行日'}, {key: 'symbol', type: 'text', label: '股票'},
  {key: 'side', type: 'text', label: '方向'}, {key: 'state', type: 'text', label: '状态'}, null];
const sideName = value => value === 'buy' ? '买入' : '卖出';
const eventTime = new Intl.DateTimeFormat('sv-SE', {dateStyle: 'short', timeStyle: 'medium', timeZone: 'Asia/Shanghai'});

export function bookEvidenceText(row) {
  const book = row.book;
  if (!book) return '';
  return ['限价 ¥' + row.limit_price, (book.side === 'ask' ? '卖一' : '买一') + ' ¥' + book.price,
    '挂单 ' + book.shares + ' 股', '可用 ' + book.available_shares + ' 股',
    eventTime.format(new Date(book.snapshot_at)) + ' 上海时间'].join(' · ');
}

export function createOrderRegister({el, context, request, showPlan, openStock, openFill}) {
  const section = $('paper-order-register'), filters = $('paper-order-filters');
  const output = $('paper-order-list'), status = $('paper-order-list-status'), nav = $('paper-order-paging');
  const previous = $('paper-order-prev'), next = $('paper-order-next');
  const dialog = $('paper-order-trail'), content = $('paper-order-trail-content');
  const actions = $('paper-order-trail-actions'), close = actions.querySelector('[data-close]');
  let generation = 0, trailGeneration = 0, scope, page;
  let filter = {}, sort = {key: 'day', direction: 'desc'};

  function button(label, fn, className = 'market-link') {
    const control = el('button', className, label);
    control.type = 'button';
    control.addEventListener('click', fn);
    return control;
  }

  function current(scope) {
    const now = context();
    return scope?.account === now.account && scope?.strategy === now.strategy;
  }

  async function showTrail(plan, id) {
    const selected = context(), token = ++trailGeneration;
    if (!selected.strategy) return;
    $('paper-order-trail-context').textContent = '';
    content.textContent = '正在读取委托历程…';
    actions.replaceChildren(close);
    if (!dialog.open) dialog.showModal();
    try {
      const trail = await request(selected.account, `/${selected.strategy}/plans/${plan}/orders/${id}/events`);
      if (token !== trailGeneration || !dialog.open || !current(selected)) return;
      $('paper-order-trail-context').textContent = [displayTicker(trail.symbol), sideName(trail.side),
        trail.signal_day + ' 信号', trail.execution_day + ' 执行（上海时间）'].join(' · ');
      const list = el('ol', 'paper-order-events');
      trail.events.forEach((event, index) => {
        const row = el('li'), data = event.order;
        const name = event.state === 'pending' ? (index ? '计划更新' : '计划生成') : states[event.state];
        const when = el('span', 'market-caption', event.at ? eventTime.format(new Date(event.at)) : '旧计划未记录生成时间');
        row.append(el('strong', '', name), when);
        let detail = data.blocked_reason || data.cancel_reason || data.remainder_reason;
        if (event.state === 'pending') detail = [data.reason, data.reference == null ? '' : '参考昨收 ¥' + Number(data.reference).toFixed(2),
          data.rank ? '选股排名 ' + data.rank : ''].filter(Boolean).join(' · ');
        if (data.fill_id) detail = `${data.quantity} 股 · 成交价 ¥${Number(data.price).toFixed(2)} · 费用 ¥${(data.fee / 100).toFixed(2)}`;
        if (event.state === 'withdrawn') detail = '补齐行情后，本轮计划移除了这笔委托。';
        if (event.state === 'expired') detail = '本交易日的开盘确认窗口已结束。';
        if (detail) row.append(el('p', '', detail));
        if (data.control_id) row.append(el('span', 'market-caption', '账户风控操作 #' + data.control_id));
        if (data.book) {
          row.append(el('p', '', '委托 ' + data.requested_quantity + ' 股 · 成交 ' + (data.quantity || 0) +
            ' 股 · ' + (event.state === 'blocked' ? '未执行 ' : '撤回 ') + data.remaining_quantity + ' 股'),
          el('p', 'market-caption', bookEvidenceText(data)));
        }
        list.append(row);
      });
      content.replaceChildren(list);
      actions.prepend(button('查看原计划', () => { dialog.close(); showPlan(plan); }, 'button'));
      const fill = trail.events.at(-1)?.order.fill_id;
      if (fill) actions.prepend(button('查看成交', () => { dialog.close(); openFill(fill); }, 'button'));
    } catch (error) {
      if (token === trailGeneration && current(selected) && dialog.open) content.textContent = error.message;
    }
  }

  function render(report) {
    const focusKey = output.contains(document.activeElement) ? document.activeElement.dataset.sortKey : null;
    const wrap = el('div', 'portfolio-table-wrap');
    const table = el('table');
    table.append(el('caption', 'sr-only', '策略委托记录'));
    const head = table.createTHead().insertRow();
    for (const column of columns) {
      const th = el('th', '', column?.label ?? '操作'); th.scope = 'col'; head.append(th);
    }
    setSortHeaders(head, columns, sort, value => {
      sort = value.key ? value : {key: 'day', direction: 'desc'};
      load();
    });
    const body = table.createTBody();
    for (const row of report.items) {
      const tr = body.insertRow();
      tr.insertCell().textContent = row.day;
      tr.insertCell().append(button(displayTicker(row.symbol), () => openStock(row.symbol)));
      tr.insertCell().textContent = sideName(row.side);
      const state = tr.insertCell();
      state.append(el('strong', '', states[row.state]));
      if (row.reason) state.append(el('p', 'market-caption', row.reason));
      tr.insertCell().append(button('查看历程', () => showTrail(row.plan, row.id)));
    }
    wrap.append(table);
    output.replaceChildren(wrap);
    if (focusKey) head.querySelector(`[data-sort-key="${focusKey}"]`)?.focus({preventScroll: true});
  }

  async function load(offset = 0, snapshot) {
    const selected = context(), token = ++generation;
    const changed = selected.account !== scope?.account || selected.strategy !== scope?.strategy;
    if (changed) {
      scope = selected; sort = {key: 'day', direction: 'desc'}; filter = {};
      filters.reset(); page = null; output.replaceChildren(); status.textContent = '';
      if (dialog.open) dialog.close();
    }
    section.hidden = !selected.strategy;
    if (section.hidden || !section.open || !$('paper-strategy-panel').open || $('paper-view').hidden) return;
    const query = {offset, sort: sort.key, direction: sort.direction, ...filter};
    if (snapshot) Object.assign(query, {through: snapshot.through, as_of: snapshot.as_of});
    status.textContent = '正在读取委托…';
    previous.disabled = next.disabled = true;
    try {
      const report = await request(selected.account, `/${selected.strategy}/orders`, undefined, query);
      if (token !== generation || !current(selected)) return;
      page = report;
      if (report.items.length) render(report);
      else output.replaceChildren();
      status.textContent = report.items.length ? `第 ${offset + 1}–${offset + report.items.length} 笔` : '当前条件下没有委托。';
      nav.hidden = !offset && !report.more;
      previous.disabled = !offset;
      next.disabled = !report.more;
    } catch (error) {
      if (token === generation && current(selected)) {
        status.textContent = error.message;
        output.replaceChildren(); nav.hidden = true;
      }
    }
  }

  filters.addEventListener('submit', event => {
    event.preventDefault();
    filter = {state: filters.elements.state.value, symbol: filters.elements.symbol.value.trim()};
    load();
  });
  previous.addEventListener('click', () => { if (page) load(Math.max(0, page.offset - page.page_size), page); });
  next.addEventListener('click', () => { if (page?.more) load(page.offset + page.page_size, page); });
  section.addEventListener('toggle', () => load());
  return {refresh: () => load(), showTrail};
}
