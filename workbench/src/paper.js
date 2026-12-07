import {createPaperHistory, fillColumns, ledgerPageOptions} from './paper-history.js';
import {marketCurrency, marketName, marketRows, selectedMarket, inMarket} from './market-scope.js';
import {clientId} from './tracking.js';
import {displayTicker, normalizeTicker} from './state.js';
import {runTime} from './research-state.js';
import {makeSortable, setSortHeaders, setSortValues} from './table-sort.js';
import {currencies, markedPortfolio, paperFillEstimate, paperQuoteInput, tickerCurrency, walletLabel, fundMove, walletStatus} from './paper-state.js';

const $ = (id) => document.getElementById(id);
const emptyWallet = () => ({wallets: [], items: [], next: null});
const blank = () => ({wallets: [], positions: [], fills: [], closures: [], next: null});
const money = new Intl.NumberFormat('zh-CN', {minimumFractionDigits: 2, maximumFractionDigits: 2});
const whole = new Intl.NumberFormat('zh-CN');
const amount = (value) => value == null ? '—' : money.format(value / 100);
const positionColumns = [
  {key: 'symbol', type: 'text', label: '标的'}, {key: 'quantity', type: 'number', label: '股数'},
  {key: 'basis', type: 'number', label: '均价'}, {key: 'price', type: 'number', label: '行情快照'},
  {key: 'value', type: 'number', label: '市值'}, {key: 'unrealized', type: 'number', label: '浮动盈亏'},
  {key: 'weight', type: 'number', label: '市值权重'}, null,
];
const livePositionSortKeys = new Set(['price', 'value', 'unrealized', 'weight']);
const transferColumns = [
  {key: 'time', type: 'date', label: '时间'}, {key: 'kind', type: 'text', label: '方向'},
  {key: 'delta', type: 'number', label: '金额'}, {key: 'balance', type: 'number', label: '划转后余额'},
];


async function request(owner, path = '', {method = 'GET', body, before, currency, filters = {}} = {}) {
  const client = clientId(method === 'POST');
  if (!client) {
    if (path === '/wallet') return emptyWallet();
    if (path === '/transfers') return {items: [], next: null};
    return blank();
  }
  const params = new URLSearchParams({account: owner});
  for (const [key, value] of Object.entries(filters)) if (value) params.set(key, String(value));
  if (currency) params.set('currency', currency);
  if (before != null) params.set('before', String(before));
  const headers = {'X-FireWatch-Client': client};
  if (body) headers['Content-Type'] = 'application/json';
  let response, data;
  try {
    response = await fetch(`/api/paper${path}?${params}`, {method, headers, body: body && JSON.stringify(body), signal: AbortSignal.timeout(12000)});
    data = await response.json();
  } catch {
    throw new Error('模拟盘服务暂不可用，请检查本地后端连接。');
  }
  if (!response.ok) throw new Error(typeof data.detail === 'string' ? data.detail : '模拟盘请求未完成。');
  return data;
}

export function removeAccountData(owner) {
  return request(owner, '/account', {method: 'DELETE', body: {}});
}

export function createPaper({account, quotes, quotesEnabled, preferredName, el, button, renderIcons,
  resubscribe, openStock, openMind, openStrategy, onSnapshot, onSnapshotStatus = () => {}, onMutation}) {
  const fundDialog = $('paper-fund-dialog');
  const fundForm = $('paper-fund-form');
  const walletDialog = $('paper-wallet-dialog');
  const walletForm = $('paper-wallet-form');
  const fillDialog = $('paper-fill-dialog');
  const fillForm = $('paper-fill-form');
  const holder = $('paper-content');
  const walletNodes = new Map();
  const positionNodes = new Map();
  const positionSort = {};
  let positionView;
  let data = blank(), owner, lastMarket, read = 0, busy = false, ledgerReady = false;
  let cashWallet = emptyWallet(), walletRead = 0;
  let walletAttempt, walletCurrency, walletDirection;
  let transferAttempt, selectedCurrency, anchor, appliedQuote, quoteSymbol, lastAttempt, prefill;
  let linkedRequest, fundingOrder;

  function announce(value, error = false) {
    $('paper-status').textContent = value;
    $('paper-status').dataset.error = String(error);
  }

  function fillSign(node, value) {
    node.textContent = value > 0 ? '+' + amount(value) : amount(value);
    node.dataset.sign = value > 0 ? 'up' : value < 0 ? 'down' : '';
  }

  function metric(list, label) {
    const pair = el('div');
    const value = el('dd', 'paper-number');
    pair.append(el('dt', '', label), value);
    list.append(pair);
    return value;
  }

  // Lucian #472 segmented meter · MIT © 2026 Seokwoooo.
  // Both portions use marked values in the same wallet currency.
  function allocationMeter(currency) {
    const meter = el('figure', 'paper-allocation');
    const caption = el('figcaption');
    const readout = el('span', 'allocation-readout');
    caption.append(el('strong', '', '资产构成'), readout);
    const bar = el('div', 'allocation-bar');
    bar.setAttribute('aria-hidden', 'true');
    const cashBar = el('span'), stockBar = el('span');
    bar.append(cashBar, stockBar);
    const legend = el('div', 'allocation-legend');
    legend.setAttribute('role', 'group');
    legend.setAttribute('aria-label', '查看资产占比');
    meter.append(caption, bar, legend);
    meter.hidden = true;
    const names = ['可用现金', '持仓市值'];
    let balances = [0, 0], chosen = 0;
    function show(i) {
      meter.dataset.part = String(i);
      const percent = balances[i] / (balances[0] + balances[1]) * 100;
      readout.textContent = names[i] + ' ' + percent.toFixed(1) + '%';
    }
    const buttons = names.map((name, i) => {
      const control = button(name, '', null, () => {
        chosen = i;
        buttons.forEach((item, index) => item.setAttribute('aria-pressed', String(index === chosen)));
        show(i);
      });
      control.setAttribute('aria-pressed', String(i === chosen));
      control.addEventListener('pointerenter', event => { if (event.pointerType === 'mouse') show(i); });
      control.addEventListener('pointerleave', () => show(chosen));
      legend.append(control);
      return control;
    });
    return {meter, update(cash, value) {
      meter.hidden = !Number.isFinite(cash) || !Number.isFinite(value) || cash < 0 || value < 0 || cash + value <= 0;
      if (meter.hidden) return;
      balances = [cash, value];
      cashBar.style.flexGrow = String(cash / (cash + value));
      stockBar.style.flexGrow = String(value / (cash + value));
      buttons.forEach((node, i) => { node.title = names[i] + ' · ' + currency + ' ' + amount(balances[i]); });
      show(Number(meter.dataset.part ?? chosen));
    }};
  }

  function walletTile(currency, wallet) {
    const card = el('article', 'paper-wallet');
    const head = el('header');
    const glyph = el('i');
    glyph.dataset.lucide = 'wallet';
    head.append(glyph, el('h2', '', currencies[currency]), el('span', 'card-chip', currency));
    card.append(head);
    if (!wallet) {
      card.dataset.empty = 'true';
      const footer = el('footer');
      footer.append(button('转入模拟资金', 'button', 'plus', () => openFund(currency)));
      card.append(el('p', 'paper-coverage', '尚未设置模拟资金'), footer);
      return card;
    }
    const summary = el('dl', 'paper-wallet-total');
    const equity = metric(summary, '合计权益');
    const allocation = allocationMeter(currency);
    const metrics = el('dl', 'paper-metrics');
    metric(metrics, '可用现金').textContent = amount(wallet.cash);
    const value = metric(metrics, '持仓市值');
    const unrealized = metric(metrics, '浮动盈亏');
    const realized = metric(metrics, '已实现盈亏');
    const daily = metric(metrics, '持仓最新日变动');
    fillSign(realized, wallet.realized);
    const footer = el('footer', 'paper-wallet-foot');
    const coverage = el('p', 'paper-coverage');
    footer.append(el('p', 'paper-coverage', `累计净转入 ${amount(wallet.net_contributions ?? wallet.initial)}`), coverage);
    footer.append(button('转入 / 转出', 'button', null, () => openFund(currency)),
      button('资金流水', 'button', null, () => openTransfers(currency, wallet)));
    card.append(summary, allocation.meter, metrics, footer);
    walletNodes.set(currency, {cash: wallet.cash, equity, value, allocation, unrealized, daily, coverage});
    return card;
  }

  function walletRow(currency) {
    return cashWallet.wallets.find((row) => row.currency === currency);
  }

  /// One layer above the brokerage account: wallet in/out plus wallet ↔ account,
  /// so the fund dialog can say where the money actually came from.
  function walletStrip(currency) {
    const panel = el('details', 'paper-wallet-chain');
    panel.open = holder.querySelector('.paper-wallet-chain')?.open ?? false;
    const summary = el('summary');
    summary.append(el('strong', '', '仿真钱包'),
      el('span', 'paper-coverage', walletStatus(walletRow(currency), currency)));
    panel.append(summary);
    const actions = el('footer', 'paper-wallet-foot');
    actions.append(button('钱包注资', 'button', 'plus', () => openWallet(currency, 'topup')),
      button('钱包提现', 'button', null, () => openWallet(currency, 'withdraw')),
      button('划转到证券账户', 'button', null, () => openFund(currency, 'wallet', 'deposit')),
      button('划回钱包', 'button', null, () => openFund(currency, 'wallet', 'withdraw')));
    panel.append(actions);
    for (const item of cashWallet.items.slice(0, 3)) {
      panel.append(el('p', 'paper-coverage',
        `${walletLabel(item.route)} ${item.delta >= 0 ? '+' : '-'}${amount(Math.abs(item.delta))} · 余额 ${amount(item.balance)}`));
    }
    if (!cashWallet.items.length) panel.append(el('p', 'paper-coverage', '钱包还没有流水。'));
    return panel;
  }

  function openWallet(currency, direction) {
    walletCurrency = currency;
    walletDirection = direction;
    walletAttempt = null;
    walletForm.reset();
    $('paper-wallet-context').textContent = `${account().name} · ${direction === 'topup' ? '注资' : '提现'} · ${currencies[currency]} ${currency}`;
    $('paper-wallet-error').textContent = '';
    walletDialog.showModal();
  }

  async function walletStep(control, body) {
    if (busy) return;
    const target = account().id;
    busy = true;
    control.disabled = true;
    $('paper-wallet-error').textContent = '';
    try {
      const next = await request(target, '/wallet', {method: 'POST', body});
      if (target !== account().id) return;
      cashWallet = next;
      walletDialog.close();
      render();
      const message = body.direction === 'topup' ? '仿真钱包已注资。' : '仿真钱包已提现。';
      announce(message);
      onMutation(message);
    } catch (error) {
      if (target === account().id) $('paper-wallet-error').textContent = error.message;
    } finally {
      busy = false;
      control.disabled = false;
    }
  }

  function table(title, columns) {
    const wrapper = el('div', 'paper-table-scroll');
    wrapper.tabIndex = 0;
    wrapper.setAttribute('role', 'region');
    wrapper.setAttribute('aria-label', title);
    const grid = el('table', 'paper-table');
    const caption = el('caption', 'sr-only', title);
    const head = el('thead');
    const header = el('tr');
    for (const label of columns) {
      const cell = el('th', '', label);
      cell.scope = 'col';
      header.append(cell);
    }
    head.append(header);
    const rows = el('tbody');
    grid.append(caption, head, rows);
    wrapper.append(grid);
    return {wrapper, rows, header, grid};
  }

  function positionRow(position) {
    const row = el('tr');
    const name = el('th');
    name.scope = 'row';
    const title = preferredName(position.symbol);
    const stock = button(title, 'stock-graph-link', null, () => openStock(position.symbol));
    name.append(stock, el('small', '', displayTicker(position.symbol) + ' · ' + position.currency));
    const price = el('td', 'paper-number');
    const value = el('td', 'paper-number');
    const gain = el('td', 'paper-number');
    const weight = el('td', 'paper-number');
    const actions = el('td');
    actions.append(button('模拟卖出', 'button', null, () => openFill(position.symbol, null, 'sell')));
    const basis = position.basis / (100 * position.quantity);
    row.append(name, el('td', 'paper-number', whole.format(position.quantity)), el('td', 'paper-number',
      money.format(basis)), price, value, gain, weight, actions);
    const sortValues = [title, position.quantity, basis, null, null, null, null];
    setSortValues(row, sortValues);
    positionNodes.set(position.symbol, {price, value, gain, weight, sortValues});
    return row;
  }

  function fillRow(fill) {
    const row = el('tr');
    const time = el('th', 'paper-number', runTime(fill.filled_at));
    time.scope = 'row';
    const identity = el('td');
    identity.append(button(displayTicker(fill.symbol), 'stock-graph-link', null, () => openStock(fill.symbol)),
      el('small', '', fill.currency));
    const price = el('td', 'paper-number', fill.price);
    price.append(el('small', '', fill.note?.startsWith('券商导入 · ') ? '原始成交价' : fill.quote_as_of ? '快照 ' + runTime(fill.quote_as_of) : '手动价格'));
    const context = el('td');
    if (fill.anchor?.startsWith('strategy:')) {
      const [, strategy, plan] = fill.anchor.split(':');
      context.append(button('查看策略计划', 'button', null, () => openStrategy(strategy, plan)));
    } else if (fill.anchor) context.append(button('查看研究依据', 'button', null, () => openMind(fill.anchor, fill.symbol)));
    if (fill.note) context.append(el('small', 'paper-note', fill.note));
    if (!fill.anchor && !fill.note) context.textContent = '—';
    const realized = el('td', 'paper-number');
    fillSign(realized, fill.realized);
    row.append(time, identity, el('td', '', fill.side === 'buy' ? '买入' : '卖出'),
      el('td', 'paper-number', whole.format(fill.quantity)), price, el('td', 'paper-number', amount(fill.amount)), el('td', 'paper-number', amount(fill.fee)), realized, context);
    return row;
  }

  const syncHistory = createPaperHistory({account, request, table, el, button, fillRow, amount, openStock, fillSign, renderIcons});

  function positionSection() {
    const rows = marketRows(data.positions);
    const scope = JSON.stringify([owner, selectedMarket]);
    const snapshot = JSON.stringify(rows);
    if (positionView?.scope === scope && positionView.snapshot === snapshot) return positionView;
    if (positionView?.scope !== scope) Object.assign(positionSort, {key: '', direction: ''});
    positionNodes.clear();
    const tableView = table('模拟持仓', positionColumns.map(column => column?.label ?? '操作'));
    tableView.grid.id = 'paper-positions-grid';
    tableView.rows.append(...rows.map(positionRow));
    const section = el('section');
    const heading = el('header', 'paper-position-heading');
    const reapply = button('按最新值重排', 'button', null, () => positionView?.applySort?.());
    reapply.setAttribute('aria-controls', tableView.grid.id);
    reapply.hidden = !rows.length || !livePositionSortKeys.has(positionSort.key);
    heading.append(el('h2', 'paper-section-title', '模拟持仓'), reapply);
    section.append(heading, rows.length ? tableView.wrapper : el('p', 'paper-empty', '暂无模拟持仓。'));
    return {scope, snapshot, section, ...tableView, reapply};
  }

  function render() {
    walletNodes.clear();
    const wallets = el('div', 'paper-wallets');
    wallets.append(walletTile(marketCurrency(), data.wallets.find((wallet) => wallet.currency === marketCurrency())));
    const focused = document.activeElement;
    const sortKey = positionView?.header.contains(focused) ? focused.dataset.sortKey : undefined;
    const positions = positionSection();
    const wallet = walletStrip(marketCurrency());
    if (positions === positionView) {
      // Brokerage or wallet-only refreshes must not rebuild the holdings table.
      positions.section.previousElementSibling.replaceWith(wallets);
      positions.section.nextElementSibling.replaceWith(wallet);
    } else {
      positionView = positions;
      holder.replaceChildren(wallets, positions.section, wallet);
    }
    updateQuotes();
    if (positions.rows.childElementCount && !positions.applySort) {
      // Populate the raw values before binding a saved header sort to new rows.
      positions.applySort = makeSortable(positions.grid, positionColumns, positionSort);
      positions.header.addEventListener('click', () => {
        positions.reapply.hidden = !livePositionSortKeys.has(positionSort.key);
      });
      if (sortKey) positions.header.querySelector(`[data-sort-key="${sortKey}"]`)?.focus({preventScroll: true});
    }
    renderIcons();
  }

  function clearLinkedFill() {
    linkedRequest = undefined;
    $('paper-linked-fill').hidden = true;
    $('paper-linked-content').replaceChildren();
    $('paper-linked-status').textContent = '';
  }

  async function showLinkedFill(id) {
    clearLinkedFill();
    const target = account().id;
    const token = Symbol();
    linkedRequest = token;
    $('paper-linked-fill').hidden = false;
    $('paper-linked-status').textContent = '正在定位成交…';
    $('paper-linked-title').focus();
    try {
      const fill = data.fills.find((row) => owner === target && row.id === id) ?? await request(target, '/fills/' + id);
      if (linkedRequest !== token || account().id !== target) return;
      if (fill.id !== id) throw new Error('当前账户找不到这笔模拟成交');
      const linked = table('关联模拟成交记录', fillColumns);
      linked.rows.append(fillRow(fill));
      $('paper-linked-content').replaceChildren(linked.wrapper);
      $('paper-linked-status').textContent = '';
    } catch (error) {
      if (linkedRequest === token && account().id === target) $('paper-linked-status').textContent = error.message;
    }
  }

  function publish(changed) {
    if (changed) render();
    syncHistory(data.fills[0]?.id);
    onSnapshot(owner, data);
  }

  async function refresh({quiet = false} = {}) {
    const current = account();
    $('paper-account').textContent = `${current.name} · 虚拟资金与交易记录`;
    if (owner !== current.id) {
      owner = current.id;
      ledgerReady = false;
      data = blank();
      cashWallet = emptyWallet();
      publish(true);
    }
    if (lastMarket !== selectedMarket) { lastMarket = selectedMarket; render(); }
    syncHistory(data.fills[0]?.id);
    const generation = ++read;
    onSnapshotStatus(current.id, 'loading');
    if (!quiet) announce('');
    try {
      const next = await request(current.id);
      if (generation !== read || current.id !== account().id) return;
      const walletNext = await request(current.id, '/wallet');
      if (generation !== read || current.id !== account().id) return;
      // Commit matching account reads together so an overlapping refresh cannot
      // observe an unpublished snapshot and skip rendering it.
      const changed = JSON.stringify(data) !== JSON.stringify(next);
      const walletChanged = JSON.stringify(cashWallet) !== JSON.stringify(walletNext);
      if (changed) data = next;
      if (walletChanged) cashWallet = walletNext;
      ledgerReady = true;
      publish(changed || walletChanged);
      if (fillDialog.open && !changed && !walletChanged) updateQuotes();
      onSnapshotStatus(current.id, 'ready');
      resubscribe();
    } catch (error) {
      if (generation === read && current.id === account().id) {
        onSnapshotStatus(current.id, 'error');
        if (!quiet) announce(error.message, true);
      }
    }
  }

  function updateQuotes() {
    const {bySymbol, totals} = markedPortfolio(data.positions, quotes);
    for (const [currency, refs] of walletNodes) {
      const total = totals.get(currency);
      refs.allocation.update(refs.cash, total && total.coverage !== total.count ? null : total?.value ?? 0);
      refs.equity.textContent = total && total.coverage !== total.count ? '—' : amount(refs.cash + (total?.value ?? 0));
      refs.value.textContent = amount(total?.coverage ? total.value : total?.count ? null : 0);
      fillSign(refs.unrealized, total?.unrealized);
      fillSign(refs.daily, total?.daily);
      refs.coverage.textContent = total ? `已估值 ${total.coverage}/${total.count} 只` +
        (total.date ? ` · ${total.date} 变动 ${total.dailyCoverage}/${total.count} 只` : '') : '暂无持仓';
    }
    for (const [symbol, refs] of positionNodes) {
      const mark = bySymbol.get(symbol);
      refs.price.textContent = mark.quote ? `${mark.quote.price} · ${mark.date}${mark.quote.stale ? ' 缓存' : ''}` : '—';
      refs.value.textContent = amount(mark.value);
      fillSign(refs.gain, mark.unrealized);
      refs.weight.textContent = mark.weight == null ? '—' : (100 * mark.weight).toFixed(1) + '%';
      refs.sortValues.splice(3, 4, mark.quote?.price, mark.value, mark.unrealized, mark.weight);
    }
    if (fillDialog.open) {
      const quote = quotesEnabled() ? paperQuoteInput(quoteSymbol, quotes.get(quoteSymbol)) : null;
      if (prefill && quote && !fillForm.elements.price.value) setQuote(quote);
      const text = !quoteSymbol ? '输入股票代码后可带入参考价格。' : !quotesEnabled() ? '报价通道未启用，可手动录入价格。'
        : appliedQuote ? `已带入 ${tickerCurrency(quoteSymbol)} ${appliedQuote.price} · ${runTime(appliedQuote.at)} 上海时间${appliedQuote.stale ? ' · 缓存' : ''}`
          : quote ? `可带入 ${tickerCurrency(quoteSymbol)} ${quote.price} · ${runTime(quote.at)} 上海时间${quote.stale ? ' · 缓存' : ''}`
            : '暂无可用快照，可手动录入价格。';
      $('paper-quote-hint').textContent = text;
      $('paper-use-quote').disabled = !quote;
      const currency = quoteSymbol && tickerCurrency(quoteSymbol);
      const current = ledgerReady && owner === account().id;
      const wallet = currency && current ? data.wallets.find((item) => item.currency === currency) : null;
      const position = currency && current ? data.positions.find((item) => item.symbol === quoteSymbol) : null;
      $('paper-fill-fund').hidden = !currency || !current || Boolean(wallet);
      $('paper-fill-position').textContent = currency && current
        ? `持仓 ${whole.format(position?.quantity ?? 0)} 股 · ${wallet ? `虚拟现金 ${amount(wallet.cash)} ${currency}` : `待设置 ${currency} 模拟资金`}`
        : currency ? '尚未取得持仓和可用余额。' : '';
      // 提交前展示账户、市场、方向、数量、币种、估算金额与费用。
      const fillCurrency = currency || marketCurrency();
      const fields = fillForm.elements;
      const sell = fields.side.value === 'sell';
      const estimate = paperFillEstimate(fields.price.value, fields.quantity.value, fields.fee.value, fields.side.value, account());
      if (fields.fee.readOnly) fields.fee.value = estimate ? (estimate.fees / 100).toFixed(2) : '';
      $('paper-fill-context').textContent =
        `${account().name} · ${marketName()} · ${sell ? '模拟卖出' : '模拟买入'} · ${currencies[fillCurrency]} ${fillCurrency}`;
      const summary = $('paper-fill-estimate');
      summary.textContent = estimate
        ? `${fields.quantity.value} 股 · 成交额 ${amount(estimate.gross)} · 费用 ${amount(estimate.fees)} · 预计${sell ? '净收入' : '支出'} ${amount(estimate.net)} ${fillCurrency}`
        : '填写有效的单价、股数和费用后显示预估。';
      const warning = $('paper-fill-balance');
      let reason = '';
      if (estimate && estimate.fees > estimate.gross) reason = '费用超过模拟成交额，请检查费用或股数。';
      else if (estimate && current && currency) {
        if (sell && Number(fields.quantity.value) > (position?.quantity ?? 0)) reason = '当前模拟持仓不足，请核对可卖股数。';
        if (!sell && estimate.net > (wallet?.cash ?? 0)) reason = '当前模拟账户余额不足，请先划转资金。';
      }
      if (warning.textContent !== reason) warning.textContent = reason;
    }
  }

  let cashHistory;
  function showTransferHeaders(state) {
    setSortHeaders(state.header, transferColumns, state.sort, next => void loadTransfers(false, next));
  }

  async function loadTransfers(append = false, sort = cashHistory?.sort) {
    const state = cashHistory;
    if (!state) return;
    const ticket = ++state.generation;
    const more = $('cash-history-more');
    state.retry = undefined;
    more.disabled = true;
    $('cash-history-status').textContent = '正在读取…';
    try {
      const options = ledgerPageOptions(sort, append ? state.cursor : null, append ? state.through : null);
      const page = await request(state.owner, '/transfers', {currency: state.currency, ...options});
      if (state !== cashHistory || ticket !== state.generation || state.owner !== account().id) return;
      if (!append) {
        state.rows.replaceChildren();
        state.grid.tFoot?.remove();
      }
      for (const item of page.items) {
        const row = el('tr');
        const kind = item.kind === 'income' ? (item.delta > 0 ? '股息／利息' : '红利税') : (item.delta > 0 ? '转入' : '转出');
        const source = item.broker ? ' · ' + item.broker : '';
        const date = item.created_at.length === 10 ? item.created_at : runTime(item.created_at);
        const delta = el('td', 'paper-number');
        fillSign(delta, item.delta);
        row.append(el('td', '', date), el('td', '', kind + source), delta, el('td', 'paper-number', amount(item.balance)));
        state.rows.append(row);
      }
      if (!page.next && state.initial) {
        const row = state.grid.createTFoot().insertRow();
        for (const text of ['—', '期初资金', amount(state.initial), amount(state.initial)]) row.append(el('td', '', text));
      }
      state.cursor = page.next;
      state.through = page.through;
      state.sort = sort;
      more.textContent = sort.key ? '加载更多' : '更早的流水';
      more.hidden = !page.next;
      state.wrapper.hidden = !state.rows.childElementCount && !state.grid.tFoot;
      if (state.rows.childElementCount) showTransferHeaders(state);
      else setSortHeaders(state.header, [], state.sort, () => {});
      $('cash-history-status').textContent = state.rows.childElementCount ? '' : '暂无资金划转。';
    } catch (error) {
      if (state === cashHistory && ticket === state.generation) {
        $('cash-history-status').textContent = error.message;
        state.retry = () => loadTransfers(append, sort);
        more.textContent = '重试';
        more.hidden = false;
      }
    } finally {
      if (state === cashHistory && ticket === state.generation) more.disabled = false;
    }
  }

  function openTransfers(currency, wallet) {
    const grid = table('资金流水', transferColumns.map(column => column.label));
    cashHistory = {...grid, owner: account().id, currency, initial: wallet.initial, sort: {}, generation: 0};
    grid.wrapper.hidden = true;
    $('cash-history-rows').replaceChildren(grid.wrapper);
    $('cash-history-context').textContent = account().name + ' · ' + currency;
    $('cash-history-more').hidden = true;
    $('cash-history-dialog').showModal();
    void loadTransfers();
  }
  $('cash-history-more').addEventListener('click', () => cashHistory?.retry ? cashHistory.retry() : loadTransfers(Boolean(cashHistory?.cursor)));
  $('cash-history-dialog').addEventListener('close', () => { cashHistory = null; });

  function openFund(currency, route = 'external', direction = 'deposit') {
    selectedCurrency = currency;
    transferAttempt = null;
    fundForm.reset();
    fundForm.elements.route.value = route;
    fundForm.elements.direction.value = direction;
    const row = walletRow(currency);
    $('paper-fund-currency').textContent =
      `${account().name} · ${currencies[currency]} ${currency} · 钱包 ${row ? amount(row.balance) : '未建立'}`;
    $('paper-fund-error').textContent = '';
    fundDialog.showModal();
  }

  function openFill(symbol, node, side = 'buy', {fromStock = false} = {}) {
    if (busy || fillDialog.open) return;
    fillForm.reset();
    fillForm.querySelector('.paper-fill-notes').open = false;
    fillForm.elements.fee.readOnly = account().buy_bps != null;
    $('paper-fee-label').textContent = fillForm.elements.fee.readOnly ? '预计费用 · 按账户费率' : '模拟费用';
    $('paper-fill-hint').textContent = fillForm.elements.fee.readOnly
      ? '按输入的价格和账户费率记入模拟台账。' : '按输入的价格与手动费用记入模拟台账。';
    fillForm.elements.symbol.value = symbol ? displayTicker(symbol) : '';
    fillForm.elements.symbol.readOnly = fromStock;
    fillForm.elements.symbol.autofocus = !fromStock;
    fillForm.elements.quantity.autofocus = fromStock;
    fillForm.elements.side.value = side;
    anchor = node;
    quoteSymbol = symbol;
    appliedQuote = undefined;
    prefill = fromStock;
    lastAttempt = undefined;
    $('paper-fill-anchor').textContent = node ? `研究依据 · ${node.title}` : '';
    $('paper-fill-anchor').hidden = !node;
    $('paper-fill-error').textContent = '';
    setSide();
    fillDialog.showModal();
    resubscribe();
    updateQuotes();
    if (!ledgerReady || owner !== account().id) refresh({quiet: true});
  }

  function setQuote(quote) {
    fillForm.elements.price.value = quote.price;
    appliedQuote = quote;
    prefill = false;
  }

  function setSide() {
    $('paper-fill-confirm').textContent = fillForm.elements.side.value === 'sell' ? '记录模拟卖出' : '记录模拟买入';
  }

  async function mutate(dialog, control, path, body, errorId, message) {
    if (busy) return;
    const target = account().id;
    busy = true;
    control.disabled = true;
    $(errorId).textContent = '';
    try {
      const next = await request(target, path, {method: 'POST', body});
      if (target !== account().id) return;
      ++read;
      owner = target;
      data = next;
      ledgerReady = true;
      dialog.close();
      publish(true);
      resubscribe();
      announce(message);
      onMutation(message);
    } catch (error) {
      if (target === account().id) $(errorId).textContent = error.message;
    } finally {
      busy = false;
      control.disabled = false;
    }
  }

  fundForm.addEventListener('submit', (event) => {
    event.preventDefault();
    const body = {currency: selectedCurrency, amount: fundForm.elements.initial.value,
      direction: fundForm.elements.direction.value, route: fundForm.elements.route.value};
    const signature = JSON.stringify(body);
    if (transferAttempt?.signature !== signature) transferAttempt = {signature, id: crypto.randomUUID()};
    const move = fundMove(body.route, body.direction);
    mutate(fundDialog, event.submitter, move.path, {...body, request_id: transferAttempt.id},
      'paper-fund-error', move.label);
  });
  walletForm.addEventListener('submit', (event) => {
    event.preventDefault();
    const body = {currency: walletCurrency, direction: walletDirection,
      amount: walletForm.elements.amount.value};
    const signature = JSON.stringify(body);
    if (walletAttempt?.signature !== signature) walletAttempt = {signature, id: crypto.randomUUID()};
    walletStep(event.submitter, {...body, request_id: walletAttempt.id});
  });
  fillForm.addEventListener('submit', (event) => {
    event.preventDefault();
    const body = Object.fromEntries(new FormData(fillForm));
    const symbol = normalizeTicker(body.symbol);
    if (symbol && !inMarket(symbol)) { $('paper-fill-error').textContent = '请先选择该证券所属市场。'; return; }
    if (!symbol) {
      $('paper-fill-error').textContent = '请输入有效的股票代码。';
      fillForm.elements.symbol.focus();
      return;
    }
    body.symbol = symbol;
    body.quantity = Number(body.quantity);
    body.fee ||= '0';
    if (anchor && symbol === quoteSymbol && normalizeTicker(anchor.symbol ?? '') === symbol) body.anchor = anchor.id;
    if (appliedQuote) body.quote_as_of = appliedQuote.at;
    const signature = JSON.stringify(body);
    if (lastAttempt?.signature !== signature) lastAttempt = {signature, id: crypto.randomUUID()};
    body.request_id = lastAttempt.id;
    mutate(fillDialog, event.submitter, '/fills', body, 'paper-fill-error', '模拟成交已记入台账。');
  });
  fillForm.elements.side.addEventListener('change', () => { setSide(); updateQuotes(); });
  fillForm.elements.quantity.addEventListener('input', updateQuotes);
  fillForm.elements.fee.addEventListener('input', updateQuotes);
  fillForm.elements.symbol.addEventListener('change', () => {
    if (appliedQuote) fillForm.elements.price.value = '';
    appliedQuote = undefined;
    prefill = false;
    quoteSymbol = normalizeTicker(fillForm.elements.symbol.value);
    $('paper-fill-anchor').hidden = !anchor || normalizeTicker(anchor.symbol ?? '') !== quoteSymbol;
    resubscribe();
    updateQuotes();
  });
  fillForm.elements.price.addEventListener('input', () => { appliedQuote = undefined; prefill = false; updateQuotes(); });
  $('paper-use-quote').addEventListener('click', () => {
    const quote = quotesEnabled() ? paperQuoteInput(quoteSymbol, quotes.get(quoteSymbol)) : null;
    if (!quote) return;
    setQuote(quote);
    updateQuotes();
  });
  $('paper-fill-fund').addEventListener('click', () => {
    if (!quoteSymbol) return;
    fundingOrder = account().id;
    fillDialog.close();
    openFund(tickerCurrency(quoteSymbol));
  });
  fundDialog.addEventListener('close', () => {
    if (!fundingOrder) return;
    const resume = fundingOrder === account().id;
    fundingOrder = undefined;
    if (resume) {
      fillDialog.showModal();
      updateQuotes();
      ($('paper-fill-fund').hidden ? $('paper-fill-confirm') : $('paper-fill-fund')).focus();
    } else {
      quoteSymbol = undefined;
      prefill = false;
      resubscribe();
    }
  });
  fillDialog.addEventListener('close', () => {
    if (fundingOrder || fillDialog.open) return;
    quoteSymbol = undefined;
    prefill = false;
    resubscribe();
  });
  $('paper-trade').addEventListener('click', () => openFill());
  $('paper-linked-close').addEventListener('click', () => { clearLinkedFill(); $('paper-title').focus(); });

  return {refresh, openFill, updateQuotes, showLinkedFill, clearLinkedFill, tradeSymbol: () => quoteSymbol,
    symbols: () => owner === account().id ? data.positions.map((item) => item.symbol) : [],
    position: (symbol) => owner === account().id ? data.positions.find((item) => item.symbol === symbol) : null};
}
