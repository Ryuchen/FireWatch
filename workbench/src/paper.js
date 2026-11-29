import {marketCurrency, marketRows, selectedMarket, inMarket} from './market-scope.js';
import {clientId} from './tracking.js';
import {displayTicker, normalizeTicker} from './state.js';
import {runTime} from './research-state.js';
import {currencies, markedPortfolio, paperQuoteInput, tickerCurrency} from './paper-state.js';

const $ = (id) => document.getElementById(id);
const blank = () => ({wallets: [], positions: [], fills: [], next: null});
const money = new Intl.NumberFormat('zh-CN', {minimumFractionDigits: 2, maximumFractionDigits: 2});
const whole = new Intl.NumberFormat('zh-CN');
const amount = (value) => value == null ? '—' : money.format(value / 100);

async function request(owner, path = '', {method = 'GET', body, before} = {}) {
  const client = clientId(method === 'POST');
  if (!client) return blank();
  const params = new URLSearchParams({account: owner});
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
  resubscribe, openStock, openMind, onSnapshot, onMutation}) {
  const fundDialog = $('paper-fund-dialog');
  const fundForm = $('paper-fund-form');
  const fillDialog = $('paper-fill-dialog');
  const fillForm = $('paper-fill-form');
  const holder = $('paper-content');
  const walletNodes = new Map();
  const positionNodes = new Map();
  let data = blank(), owner, lastMarket, read = 0, busy = false, holdingsCursor, historyRows;
  let selectedCurrency, anchor, appliedQuote, quoteSymbol, lastAttempt, prefill;
  let linkedRequest;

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

  function walletTile(currency, wallet) {
    const card = el('article', 'paper-wallet');
    const head = el('header');
    head.append(el('h2', '', currencies[currency]), el('span', 'card-chip', currency));
    card.append(head);
    if (!wallet) {
      const footer = el('footer');
      footer.append(button('设置模拟资金', 'button', 'plus', () => openFund(currency)));
      card.append(el('p', 'paper-coverage', '尚未设置模拟资金'), footer);
      return card;
    }
    const summary = el('dl', 'paper-wallet-total');
    const equity = metric(summary, '合计权益');
    const metrics = el('dl', 'paper-metrics');
    metric(metrics, '可用现金').textContent = amount(wallet.cash);
    const value = metric(metrics, '持仓市值');
    const unrealized = metric(metrics, '浮动盈亏');
    const realized = metric(metrics, '已实现盈亏');
    const daily = metric(metrics, '持仓最新日变动');
    fillSign(realized, wallet.realized);
    const footer = el('footer', 'paper-wallet-foot');
    const coverage = el('p', 'paper-coverage');
    footer.append(el('p', 'paper-coverage', `期初资金 ${amount(wallet.initial)}`), coverage);
    card.append(summary, metrics, footer);
    walletNodes.set(currency, {cash: wallet.cash, equity, value, unrealized, daily, coverage});
    return card;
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
    return {wrapper, rows};
  }

  function positionRow(position) {
    const row = el('tr');
    const name = el('th');
    name.scope = 'row';
    const stock = button(preferredName(position.symbol), 'stock-graph-link', null, () => openStock(position.symbol));
    name.append(stock, el('small', '', displayTicker(position.symbol) + ' · ' + position.currency));
    const price = el('td', 'paper-number');
    const value = el('td', 'paper-number');
    const gain = el('td', 'paper-number');
    const weight = el('td', 'paper-number');
    const actions = el('td');
    actions.append(button('模拟卖出', 'button', null, () => openFill(position.symbol, null, 'sell')));
    row.append(name, el('td', 'paper-number', whole.format(position.quantity)), el('td', 'paper-number',
      money.format(position.basis / (100 * position.quantity))), price, value, gain, weight, actions);
    positionNodes.set(position.symbol, {price, value, gain, weight});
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
    price.append(el('small', '', fill.quote_as_of ? '快照 ' + runTime(fill.quote_as_of) : '手动价格'));
    const context = el('td');
    if (fill.anchor) context.append(button('查看研究依据', 'button', null, () => openMind(fill.anchor, fill.symbol)));
    if (fill.note) context.append(el('small', 'paper-note', fill.note));
    if (!fill.anchor && !fill.note) context.textContent = '—';
    const realized = el('td', 'paper-number');
    fillSign(realized, fill.realized);
    row.append(time, identity, el('td', '', fill.side === 'buy' ? '买入' : '卖出'),
      el('td', 'paper-number', whole.format(fill.quantity)), price, el('td', 'paper-number', amount(fill.fee)), realized, context);
    return row;
  }

  function render() {
    walletNodes.clear();
    positionNodes.clear();
    const wallets = el('div', 'paper-wallets');
    wallets.append(walletTile(marketCurrency(), data.wallets.find((wallet) => wallet.currency === marketCurrency())));
    const positions = table('模拟持仓', ['标的', '股数', '均价', '行情快照', '市值', '浮动盈亏', '市值权重', '操作']);
    const history = table('模拟成交记录', ['成交时间', '标的', '方向', '股数', '单价', '费用', '已实现盈亏', '研究依据']);
    positions.rows.replaceChildren(...marketRows(data.positions).map(positionRow));
    history.rows.replaceChildren(...marketRows(data.fills).map(fillRow));
    historyRows = history.rows;
    holdingsCursor = data.next;
    const more = button('加载较早成交', 'button', null, () => loadMore(more));
    more.hidden = !holdingsCursor;
    holder.replaceChildren(wallets, el('h2', 'paper-section-title', '模拟持仓'), positions.rows.children.length ? positions.wrapper :
      el('p', 'paper-empty', '暂无模拟持仓。'), el('h2', 'paper-section-title', '成交记录'),
      history.rows.children.length || holdingsCursor ? history.wrapper : el('p', 'paper-empty', '暂无模拟成交。'), more);
    updateQuotes();
    renderIcons();
  }

  async function loadMore(control) {
    const target = owner;
    const generation = read;
    control.disabled = true;
    try {
      const next = await request(target, '/fills', {before: holdingsCursor});
      if (owner !== target || read !== generation) return;
      holdingsCursor = next.next;
      historyRows.append(...marketRows(next.fills).map(fillRow));
      control.hidden = !holdingsCursor;
      announce(`已加载 ${next.fills.length} 笔成交。`);
    } catch (error) {
      if (owner === target) announce(error.message, true);
    } finally { control.disabled = false; }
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
      const linked = table('关联模拟成交记录', ['成交时间', '标的', '方向', '股数', '单价', '费用', '已实现盈亏', '研究依据']);
      linked.rows.append(fillRow(fill));
      $('paper-linked-content').replaceChildren(linked.wrapper);
      $('paper-linked-status').textContent = '';
    } catch (error) {
      if (linkedRequest === token && account().id === target) $('paper-linked-status').textContent = error.message;
    }
  }

  function publish(changed) {
    if (changed) render();
    onSnapshot(owner, data);
  }

  async function refresh({quiet = false} = {}) {
    const current = account();
    $('paper-account').textContent = `${current.name} · 虚拟资金与交易记录`;
    if (owner !== current.id) {
      owner = current.id;
      data = blank();
      publish(true);
    }
    if (lastMarket !== selectedMarket) { lastMarket = selectedMarket; render(); }
    const generation = ++read;
    if (!quiet) announce('');
    try {
      const next = await request(current.id);
      if (generation !== read || current.id !== account().id) return;
      const changed = JSON.stringify(data) !== JSON.stringify(next);
      if (changed) data = next;
      publish(changed);
      resubscribe();
    } catch (error) {
      if (generation === read && current.id === account().id && !quiet) announce(error.message, true);
    }
  }

  function updateQuotes() {
    const {bySymbol, totals} = markedPortfolio(data.positions, quotes);
    for (const [currency, refs] of walletNodes) {
      const total = totals.get(currency);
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
      const current = owner === account().id;
      const wallet = currency && current ? data.wallets.find((item) => item.currency === currency) : null;
      const position = currency && current ? data.positions.find((item) => item.symbol === quoteSymbol) : null;
      $('paper-fill-fund').hidden = !currency || !current || Boolean(wallet);
      $('paper-fill-position').textContent = currency && current
        ? `持仓 ${whole.format(position?.quantity ?? 0)} 股 · ${wallet ? `虚拟现金 ${amount(wallet.cash)} ${currency}` : `待设置 ${currency} 模拟资金`}` : '';
    }
  }

  function openFund(currency) {
    selectedCurrency = currency;
    fundForm.reset();
    $('paper-fund-currency').textContent = `${account().name} · ${currencies[currency]} ${currency}`;
    $('paper-fund-error').textContent = '';
    fundDialog.showModal();
  }

  function openFill(symbol, node, side = 'buy', {fromStock = false} = {}) {
    if (busy || fillDialog.open) return;
    fillForm.reset();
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
    if (owner !== account().id) refresh({quiet: true});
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
    mutate(fundDialog, event.submitter, '/fund', {currency: selectedCurrency, initial: fundForm.elements.initial.value},
      'paper-fund-error', '模拟资金已启用。');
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
  fillForm.elements.side.addEventListener('change', setSide);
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
  $('paper-fill-fund').addEventListener('click', () => { if (quoteSymbol) openFund(tickerCurrency(quoteSymbol)); });
  fillDialog.addEventListener('close', () => { quoteSymbol = undefined; prefill = false; resubscribe(); });
  $('paper-trade').addEventListener('click', () => openFill());
  $('paper-linked-close').addEventListener('click', () => { clearLinkedFill(); $('paper-title').focus(); });

  return {refresh, openFill, updateQuotes, showLinkedFill, clearLinkedFill, tradeSymbol: () => quoteSymbol,
    symbols: () => owner === account().id ? data.positions.map((item) => item.symbol) : [],
    position: (symbol) => owner === account().id ? data.positions.find((item) => item.symbol === symbol) : null};
}
