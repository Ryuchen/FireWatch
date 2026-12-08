import {mountMarketSegments} from './market-segments.js';
import {inMarket, marketRows, selectedMarket} from './market-scope.js';
import {displayTicker, marketFor, markets, normalizeTicker} from './state.js';
import {runTime} from './research-state.js';
import {replaceSelectOptions} from './select-control.js';
import {marketStamp} from './market-state.js';
import {compareSortValues, makeSortable, setSortHeaders, setSortValues} from './table-sort.js';
import { $ } from './dom.js';
import { priceText, changeText, changeSign } from './quote-format.js';

const profileKinds = {market: '市场分组', dy: '地域分组', hy: '一级行业', hy2: '二级行业'};
const pageSize = 30;
const securityColumns = [
  {key: 'name', type: 'text', label: '证券'},
  {key: 'code', type: 'text', label: '代码'},
  {key: 'market', type: 'text', label: '市场 / 币种'},
  {key: 'profile', type: 'text', label: '画像与概念首项'},
  null,
];
const boardColumns = [
  {key: 'name', type: 'text', label: '概念'},
  {key: 'market', type: 'text', label: '市场'},
  {key: 'count', type: 'number', label: '已同步成分股'},
  null,
];
const portfolioColumns = [
  ...securityColumns.slice(0, 3),
  {key: 'price', type: 'number'},
  {key: 'change', type: 'number'},
  {key: 'quote_time', type: 'date'},
  null,
];

async function request(path, {params, body, signal} = {}) {
  const response = await fetch('/api/universe/' + path + (params ? '?' + new URLSearchParams(params) : ''), {
    signal: signal ?? AbortSignal.timeout(10000),
    ...(body ? {method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify(body)} : {}),
  });
  const result = await response.json();
  if (!response.ok) throw new Error(typeof result.detail === 'string' ? result.detail : '市场目录暂不可用。');
  return result;
}

export function createMarketCatalog({account, el, option, button, persist, openStock, openPool, research, researchCatalog, addBacktestGroup, changed, quotes}) {
  const filters = $('universe-filters').elements;
  const catalog = $('universe-view'), portfolio = $('portfolio-view');
  mountMarketSegments($('stocks-view').querySelector('.pool-controls .pool-tabs'));
  mountMarketSegments(catalog.querySelector('.pool-tabs'));
  const selected = new Map(), quoteCells = new Map();
  const catalogHeader = $('universe-columns');
  const portfolioBody = $('portfolio-rows'), portfolioHeader = portfolioBody.parentElement.tHead;
  const portfolioOrder = {}, portfolioReorder = $('portfolio-reorder');
  const refreshPortfolioSort = makeSortable(portfolioBody.parentElement, portfolioColumns, portfolioOrder);
  let active, owner, mode = 'securities', board, query = '', offset = 0, search, requestId = 0, refreshId = 0, statusRequest, detailId = 0, pending = false;
  let lastCoverage, displayed, previousMarket, headerMode, order = {};
  const researchButton = $('universe-research');
  const backtestButton = $('universe-backtest');
  let loadingBacktestGroup = false;
  researchButton.addEventListener('click', () => { if (displayed) researchCatalog(displayed); });
  backtestButton.addEventListener('click', async () => {
    if (!board || selectedMarket !== 'CN' || loadingBacktestGroup) return;
    const from = {board: board.id, owner: account().id};
    const stillHere = () => active === 'catalog' && selectedMarket === 'CN' && owner === from.owner && board?.id === from.board;
    loadingBacktestGroup = backtestButton.disabled = true;
    try {
      const group = await request('boards/' + encodeURIComponent(from.board) + '/members');
      if (stillHere()) addBacktestGroup(group);
    } catch (error) {
      if (stillHere()) $('universe-feedback').textContent = error.message;
    } finally {
      loadingBacktestGroup = backtestButton.disabled = false;
    }
  });
  const groups = () => account().portfolios ?? [];
  const current = () => groups().find((item) => item.id === selected.get(account().id)) ?? groups()[0];

  function stockLink(stock) {
    return button(stock.name, 'stock-graph-link', null, () => openStock(stock.symbol), `${stock.name} · ${displayTicker(stock.symbol)}`);
  }

  function cell(content, tag = 'td') {
    const element = el(tag);
    if (tag === 'th') element.scope = 'row';
    element.append(content);
    return element;
  }

  function addToGroup(stock, group, feedback) {
    if (!group) return;
    if (!inMarket(stock.symbol)) { feedback.textContent = '请先选择该证券所属市场。'; return; }
    if (group.stocks.some(({symbol}) => symbol === stock.symbol)) {
      feedback.textContent = '这只证券已在组合中。';
      return;
    }
    if (group.stocks.length >= 30) {
      feedback.textContent = '每个组合最多保存 30 只证券。';
      return;
    }
    group.stocks.push({symbol: stock.symbol, name: stock.name});
    if (!persist()) {
      group.stocks.pop();
      return;
    }
    feedback.textContent = `已将 ${stock.name} 加入「${group.name}」。`;
    renderGroup();
    changed();
  }

  function syncGroupSelectors() {
    const currentId = current()?.id;
    for (const control of [$('portfolio-select'), $('universe-target')]) {
      const key = JSON.stringify(groups().map((item) => [item.id, item.name]));
      if (control.dataset.groups !== key) {
        replaceSelectOptions(control, ...(groups().length ? groups().map((item) => option(item.id, item.name)) : [option('', '先建立组合')]));
        control.dataset.groups = key;
      }
      control.value = currentId ?? '';
      control.disabled = !currentId;
    }
  }

  function renderGroup() {
    syncGroupSelectors();
    const group = current();
    $('portfolio-controls').hidden = !group;
    $('portfolio-research').disabled = !(group && marketRows(group.stocks).length);
    $('portfolio-delete').hidden = Boolean(group?.stocks.length);
    quoteCells.clear();
    if (!group) {
      portfolioReorder.hidden = true;
      return;
    }
    const rows = [];
    const counts = new Map();
    for (const stock of marketRows(group.stocks)) {
      const row = el('tr'), market = marketFor(stock.symbol);
      row.dataset.symbol = stock.symbol;
      counts.set(market, (counts.get(market) ?? 0) + 1);
      const value = el('span', 'market-number');
      const change = el('span', 'market-number stock-change-badge');
      const stamp = el('span', 'card-meta');
      const remove = button('移出', 'button', null, () => {
        const index = group.stocks.indexOf(stock);
        group.stocks.splice(index, 1);
        if (!persist()) group.stocks.splice(index, 0, stock);
        renderGroup();
        changed();
      }, `将 ${stock.name} 移出组合`);
      const marketCell = cell(el('span', 'card-chip', markets[market][0]));
      const currency = el('small', 'card-meta');
      marketCell.append(currency);
      row.append(cell(stockLink(stock), 'th'), cell(el('span', 'market-number', displayTicker(stock.symbol))),
        marketCell, cell(value), cell(change), cell(stamp), cell(remove));
      quoteCells.set(stock.symbol, {row, stock, value, change, stamp, currency, market});
      rows.push(row);
    }
    portfolioBody.replaceChildren(...rows);
    $('portfolio-markets').textContent = Array.from(counts, ([market, count]) => markets[market][0] + ' ' + count + ' 只').join(' · ')
      || '组合暂无证券。可以输入代码或从市场目录挑选。';
    updateQuotes(true);
  }

  function updatePortfolioReorder() {
    const index = portfolioColumns.findIndex(column => column && column.key === portfolioOrder.key);
    const values = index < 0 ? [] : [...portfolioBody.rows].map(row => quoteCells.get(row.dataset.symbol)?.sortValues?.[index]);
    const needsReorder = values.some((value, i) => i > 0
      && compareSortValues(values[i - 1], value, portfolioColumns[index].type, portfolioOrder.direction) > 0);
    portfolioReorder.hidden = !needsReorder && document.activeElement !== portfolioReorder;
  }

  portfolioHeader.addEventListener('click', event => {
    if (event.target.closest('button[data-sort-key]')) updatePortfolioReorder();
  });
  portfolioReorder.addEventListener('click', () => {
    refreshPortfolioSort();
    portfolioHeader.querySelector('th[aria-sort] button')?.focus({preventScroll: true});
    updatePortfolioReorder();
  });
  portfolioReorder.addEventListener('focusout', () => queueMicrotask(updatePortfolioReorder));

  function updateQuotes(reorder = false) {
    if (active !== 'portfolio') return;
    for (const [symbol, refs] of quoteCells) {
      const {row, stock, value, change, stamp, currency, market} = refs;
      const data = quotes.get(symbol);
      value.textContent = priceText(data);
      change.textContent = changeText(data);
      change.dataset.sign = changeSign(data);
      const time = marketStamp(data);
      stamp.textContent = time ? time + (data.stale ? ' · 快照' : '') : data ? '时间未提供' : '暂无报价';
      currency.textContent = data?.quote_currency ?? data?.currency ?? markets[market][1];
      refs.sortValues = [stock.name, displayTicker(symbol), currency.textContent, data?.price, data?.change_pct, data?.as_of];
      setSortValues(row, refs.sortValues);
    }
    if (reorder) refreshPortfolioSort();
    updatePortfolioReorder();
  }

  async function readStatus() {
    if (statusRequest) return;
    statusRequest = true;
    try {
      const data = await request('status');
      const counts = [markets[selectedMarket][0] + ' · 已收录 ' + (data.markets[selectedMarket] ?? 0) + ' 只证券'];
      const progress = data.running || data.requested ? ` · 同步中 ${data.processed}/${data.queued || '准备目录'}` : '';
      const errors = selectedMarket === 'CN' && data.boards.errors ? ` · ${data.boards.errors} 个板块待重试` : '';
      $('universe-status').textContent = [...counts, ...(selectedMarket === 'CN' ? [`成分股已收录 ${data.boards.synced}/${data.boards.total} 个概念`] : [])].join(' · ') + progress + errors;
      $('universe-sync').disabled = data.running || data.requested;
      $('universe-coverage').replaceChildren(...data.feeds.filter(feed => feed.id.startsWith(selectedMarket.toLowerCase() + '-') || (selectedMarket === 'CN' && ['hy','hy2','dy','gn'].includes(feed.id))).map((feed) => {
        const row = el('li');
        const link = el('a', 'market-source', feed.label);
        link.href = feed.source;
        link.target = '_blank';
        link.rel = 'noopener noreferrer';
        row.append(link, ` · ${feed.updated ? `${feed.count}/${feed.total} · ${runTime(feed.updated)}` : '尚未同步'}${feed.error ? ' · ' + feed.error : ''}`);
        return row;
      }));
      const coverage = JSON.stringify([data.boards.total, data.boards.synced, data.markets]);
      if (active === 'catalog' && ((!$('universe-rows').childElementCount && lastCoverage && coverage !== lastCoverage)
        || (!data.running && pending))) loadRows();
      lastCoverage = coverage;
      pending = data.running || data.requested;
    } catch {
      $('universe-status').textContent = '暂时无法读取目录状态。';
    } finally {
      statusRequest = false;
    }
  }

  function showBoard(item) {
    board = item;
    filters.market.value = item.market ?? '';
    filters.q.value = query = '';
    showMode('securities', {keepBoard: true});
  }

  function showMode(next, {keepBoard = false} = {}) {
    if (mode !== next) order = {};
    mode = next;
    if (!keepBoard) board = null;
    offset = 0;
    for (const tab of document.querySelectorAll('[data-catalog-mode]')) {
      tab.setAttribute('aria-pressed', String(tab.dataset.catalogMode === mode));
    }
    $('universe-market-field').hidden = true;
    $('universe-search-label').textContent = mode === 'boards' ? '概念名称或代码' : '证券名称或代码';
    filters.q.placeholder = mode === 'boards' ? '例如 半导体' : '例如 600519.SH';
    loadRows();
  }

  function changeOrder(next) {
    order = next;
    offset = 0;
    loadRows();
  }

  function updateCatalogHeaders() {
    const columns = mode === 'boards' ? boardColumns : securityColumns;
    if (headerMode !== mode) {
      headerMode = mode;
      catalogHeader.replaceChildren(...columns.map(column => {
        const header = el('th', '', column?.label ?? '操作');
        header.scope = 'col';
        return header;
      }));
      $('universe-caption').textContent = mode === 'boards' ? '概念目录' : '证券目录';
    }
    setSortHeaders(catalogHeader, columns, order, changeOrder);
  }

  async function loadRows() {
    displayed = null;
    researchButton.disabled = true;
    search?.abort();
    search = new AbortController();
    const id = ++requestId, listingBoards = mode === 'boards', market = selectedMarket, q = query;
    const params = {market, q, offset, limit: pageSize};
    if (order.key) Object.assign(params, {sort: order.key, direction: order.direction});
    if (!listingBoards && board) params.board = board.id;
    backtestButton.hidden = listingBoards || !board || market !== 'CN';
    const badge = $('universe-board-clear');
    badge.hidden = !board;
    badge.textContent = board ? '清除概念筛选 · ' + board.name : '';
    updateCatalogHeaders();
    $('universe-prev').disabled = $('universe-next').disabled = true;
    $('universe-lookup').hidden = true;
    $('universe-feedback').textContent = '正在读取目录…';
    try {
      const data = await request(mode, {params, signal: AbortSignal.any([search.signal, AbortSignal.timeout(10000)])});
      if (id !== requestId) return;
      if (!listingBoards && data.rows.length) {
        displayed = {title: board?.name ?? '市场目录 · 当前页证券', symbols: data.rows.map(({symbol}) => symbol), total: data.total};
        researchButton.disabled = false;
      }
      const rows = data.rows.map((item) => {
        const row = el('tr');
        if (listingBoards) {
          row.append(cell(item.name, 'th'), cell(markets[item.market][0]),
            cell(item.updated ? String(item.count) : '待同步'),
            cell(button('成分股', 'button', null, () => showBoard(item), '查看 ' + item.name + ' 成分股')));
        } else {
          const add = button('加入组合', 'button', null, () => addToGroup(item, current(), $('universe-feedback')), '将 ' + item.name + ' 加入组合');
          add.disabled = !current();
          const summary = ['market', 'hy', 'hy2'].flatMap((kind) => (item.profile?.[kind] ?? []).slice(0, 1));
          const features = el('div', 'catalog-features');
          if (summary.length) features.append(el('p', 'card-meta', summary.join(' · ')));
          if (item.boards.length) {
            const concepts = el('ul', 'catalog-tags');
            for (const concept of item.boards.slice(0, 4)) {
              const chip = el('li');
              chip.append(button(concept.name, 'catalog-tag', null, () => showBoard(concept)));
              concepts.append(chip);
            }
            features.append(concepts);
          }
          row.append(cell(stockLink(item), 'th'), cell(el('span', 'market-number', displayTicker(item.symbol))),
            cell(markets[item.market][0] + ' · ' + item.currency),
            cell(features), cell(add));
        }
        return row;
      });
      $('universe-rows').replaceChildren(...rows);
      $('universe-prev').disabled = offset === 0;
      $('universe-next').disabled = offset + pageSize >= data.total;
      $('universe-page').textContent = data.total ? `${offset + 1}–${offset + rows.length} / ${data.total}` : '';
      $('universe-feedback').textContent = rows.length ? '' : board && !board.updated && !board.count
        ? '该板块成分股正在等待同步。' : '当前筛选条件下暂无结果。';
      $('universe-lookup').hidden = listingBoards || Boolean(board) || !normalizeTicker(q) || Boolean(data.total);
    } catch (error) {
      if (id !== requestId) return;
      $('universe-rows').replaceChildren();
      $('universe-page').textContent = '';
      $('universe-feedback').textContent = error.message || '市场目录暂不可用。';
    }
  }

  async function detail(symbol) {
    const id = ++detailId, status = $('security-profile-status');
    status.textContent = '正在读取证券画像…';
    $('security-tags').replaceChildren();
    $('security-profile').replaceChildren();
    $('security-concepts').replaceChildren();
    $('security-concepts-title').hidden = true;
    try {
      const result = await request('securities/' + encodeURIComponent(symbol));
      if (id !== detailId) return;
      $('security-tags').replaceChildren(...result.tags.map((tag) => el('li', '', tag)));
      const fields = Object.entries(profileKinds).map(([kind, label]) => {
        const value = result.profile?.[kind]?.join('、') || '暂无资料';
        const field = el('div');
        field.append(el('dt', '', label), el('dd', '', value));
        return field;
      });
      $('security-profile').replaceChildren(...fields);
      $('security-concepts').replaceChildren(...result.boards.map((item) => el('li', '', item.name)));
      $('security-concepts-title').hidden = !result.boards.length;
      status.textContent = '';
    } catch {
      if (id === detailId) status.textContent = '本地目录暂未收录该证券的画像。';
    }
  }

  function enter(view) {
    portfolio.hidden = view !== 'portfolio';
    catalog.hidden = view !== 'catalog';
    if (active === view && owner === account().id && previousMarket === selectedMarket) return;
    if (previousMarket !== selectedMarket) {
      previousMarket = selectedMarket; filters.market.value = selectedMarket; offset = 0; board = null;
    }
    const sameOwner = owner === account().id;
    active = view;
    owner = account().id;
    if (!sameOwner) $('portfolio-feedback').textContent = '';
    clearInterval(refreshId);
    search?.abort();
    requestId++;
    if (view === 'catalog') {
      syncGroupSelectors();
      readStatus();
      loadRows();
      refreshId = setInterval(readStatus, 4000);
    } else if (view === 'portfolio') renderGroup();
  }

  $('universe-filters').addEventListener('submit', (event) => {
    event.preventDefault();
    query = filters.q.value.trim();
    offset = 0;
    loadRows();
  });
  $('universe-filters').addEventListener('change', (event) => {
    if (event.target.tagName !== 'SELECT') return;
    if (event.target === filters.market) board = null;
    offset = 0;
    loadRows();
  });
  document.querySelectorAll('[data-catalog-mode]').forEach((tab) => tab.addEventListener('click', () => {
    filters.q.value = query = '';
    showMode(tab.dataset.catalogMode);
  }));
  $('universe-prev').addEventListener('click', () => { offset -= pageSize; loadRows(); });
  $('universe-next').addEventListener('click', () => { offset += pageSize; loadRows(); });
  $('universe-board-clear').addEventListener('click', () => { board = null; offset = 0; loadRows(); });
  $('universe-sync').addEventListener('click', async () => {
    $('universe-sync').disabled = true;
    try {
      const state = await request('sync', {body: {}});
      pending = state.running || state.requested;
      await readStatus();
      if (!pending) $('universe-feedback').textContent = '刚刚已同步，可稍后再试。';
    } catch (error) {
      $('universe-feedback').textContent = error.message;
      $('universe-sync').disabled = false;
    }
  });
  $('universe-lookup').addEventListener('click', async () => {
    try {
      await request('lookup', {body: {symbol: query}});
      if (active === 'catalog') loadRows();
    } catch (error) {
      $('universe-feedback').textContent = error.message;
    }
  });

  for (const control of [$('portfolio-select'), $('universe-target')]) {
    control.addEventListener('change', () => {
      selected.set(account().id, control.value);
      renderGroup();
      changed();
    });
  }
  $('portfolio-create').addEventListener('submit', (event) => {
    event.preventDefault();
    const currentAccount = account();
    const name = event.currentTarget.elements.name.value.trim();
    const feedback = $('portfolio-feedback');
    if (!name || groups().some((item) => item.name === name)) {
      feedback.textContent = '请输入一个尚未使用的组合名称。';
      return;
    }
    const old = groups();
    if (old.length >= 30) {
      feedback.textContent = '每个账户最多保存 30 个组合。';
      return;
    }
    const group = {id: crypto.randomUUID(), name, stocks: []};
    currentAccount.portfolios = [...old, group];
    if (!persist()) {
      currentAccount.portfolios = old;
      return;
    }
    selected.set(currentAccount.id, group.id);
    event.currentTarget.reset();
    feedback.textContent = '';
    renderGroup();
    changed();
  });
  $('portfolio-add').addEventListener('submit', async (event) => {
    event.preventDefault();
    const form = event.currentTarget, ownerId = account().id, group = current(), feedback = $('portfolio-feedback');
    const submit = form.querySelector('button[type="submit"]');
    if (submit.disabled) return;
    submit.disabled = true;
    feedback.textContent = '正在核对证券代码…';
    try {
      const stock = await request('lookup', {body: {symbol: form.elements.symbol.value.trim()}});
      if (ownerId !== account().id) return;
      addToGroup(stock, group, feedback);
      form.reset();
    } catch (error) {
      if (ownerId === account().id) feedback.textContent = error.message;
    } finally {
      submit.disabled = false;
    }
  });
  $('portfolio-browse').addEventListener('click', () => openPool('catalog'));
  $('portfolio-research').addEventListener('click', () => {
    const group = current();
    if (group) research({...group, stocks: [...portfolioBody.rows].map(row => quoteCells.get(row.dataset.symbol).stock)});
  });
  $('portfolio-delete').addEventListener('click', () => {
    const group = current(), owner = account(), prior = groups();
    if (!group || group.stocks.length) return;
    owner.portfolios = prior.filter((item) => item !== group);
    if (!persist()) owner.portfolios = prior;
    renderGroup();
    changed();
  });

  return {enter, detail, updateQuotes, symbols: () => marketRows(current()?.stocks ?? []).map(({symbol}) => symbol)};
}
