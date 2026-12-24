import {makeSortable, setSortValues} from './table-sort.js';
import {mountMarketSegments} from './market-segments.js';
import {selectedMarket, inMarket, marketRows, marketCurrency, marketName, runSymbols} from './market-scope.js';
import {displayTicker, marketFor, markets, sectorNames} from './state.js';
import {providerLabel} from './data-sources-view-model.js';
import {createMarketChart} from './market-chart.js';
import {indices, indexNames, marketBreadth, marketStamp, number, percent, price, quantity, relatedStockReports, sign} from './market-state.js';
import {accountPnl} from './paper-state.js';
import {researchRuns, runTime} from './research-state.js';
import {createCompanyTabs} from './company-tabs.js';
import { $, el, button } from './dom.js';

export const mainland = (symbol) => /^(sh|sz|bj)\d{6}$/.test(symbol);
const periods = {line: '分时', day: '日 K', week: '周 K', month: '月 K', m15: '15 分钟', m30: '30 分钟', m60: '60 分钟'};
export const regional = (symbol) => ['JP', 'KR', 'SG'].includes(marketFor(symbol));
export const regionName = (symbol) => markets[marketFor(symbol)][0];

async function fetchMarket(path, params, signal) {
  const response = await fetch(`/api/market/${path}?${new URLSearchParams(params)}`, {signal});
  const data = await response.json();
  if (!response.ok) throw new Error(data.detail || '行情暂不可用');
  return data;
}

function setSigned(node, value, format = percent) {
  node.textContent = format(value);
  node.dataset.sign = sign(value);
  node.classList.toggle('market-placeholder', !Number.isFinite(value));
}

const signedMoney = (cents) => cents == null ? '—' : `${cents > 0 ? '+' : ''}${number(cents / 100)}`;

function table(el, name, headings) {
  const scroll = el('div', 'market-table-scroll');
  scroll.setAttribute('role', 'region');
  scroll.setAttribute('aria-label', name);
  scroll.tabIndex = 0;
  const table = el('table', 'market-table');
  const head = el('thead'), heading = el('tr'), body = el('tbody');
  for (const label of headings) {
    const cell = el('th', '', label);
    cell.scope = 'col';
    heading.append(cell);
  }
  head.append(heading);
  table.append(el('caption', 'sr-only', name), head, body);
  scroll.append(table);
  return {scroll, body, table};
}

function reportsList(el, button, runs, openReport) {
  const list = el('ul', 'market-report-list');
  for (const run of runs) {
    const row = el('li');
    const report = run.turn;
    const title = button(run.question, 'market-text-link', null, () => openReport(report.id));
    const stamp = el('time', 'card-meta', runTime(report.completedAt));
    if (stamp.textContent) stamp.dateTime = new Date(report.completedAt).toISOString();
    const meta = el('div', 'market-report-meta');
    meta.append(el('span', 'card-chip', report.reportFile ? 'Markdown' : report.skill?.name ?? '对话研究'), stamp);
    row.append(title, meta);
    list.append(row);
  }
  return list;
}

function overviewReportsList(el, runs, openReport) {
  const list = el('ul', 'overview-report-list');
  for (const {turn, question} of runs) {
    const row = el('li');
    const control = el('button', 'overview-report');
    control.type = 'button';
    control.addEventListener('click', () => openReport(turn.id));
    const heading = el('span', 'overview-report-heading');
    const source = turn.reportFile ? 'Markdown' : turn.skill?.name ?? '对话研究';
    heading.append(el('strong', '', question), el('small', '', source));
    const time = runTime(turn.completedAt);
    const stamp = time ? el('time', 'market-number', time) : el('span', '', '完成时间未记录');
    if (time) {
      stamp.dateTime = new Date(turn.completedAt).toISOString();
      stamp.title = time + ' 上海时间';
    }
    const end = el('span', 'overview-report-end');
    end.append(stamp);
    control.append(heading, end);
    row.append(control);
    list.append(row);
  }
  return list;
}

export function createMarketOverview({workspace, account, quotes, watchQuotes, catalog, preferredName, openStock,
  openReport, openPool}) {
  const watchNodes = new Map(), indexNodes = new Map(), sectorNodes = new Map();
  let reportKey;
  let portfolio, portfolioOwner, portfolioStatus = 'loading', watchKey, portfolioNodes = [];
  const indexTrack = $('overview-indices');
  const indexSource = $('index-quote-source');
  const breadthRings = $('watch-breadth-rings');
  const breadthCounts = $('watch-counts');
  const breadthDate = $('watch-breadth-date');
  let indexMarket = selectedMarket;
  function renderIndices() {
    indexNodes.clear();
    indexTrack.replaceChildren();
    for (const [symbol, name] of indices.filter(([ticker]) => marketFor(ticker) === indexMarket)) {
      const item = el('li');
      const card = button('', 'market-index', null, () => openStock(symbol), '查看 ' + name);
      const heading = el('span', 'market-index-name', name);
      const ticker = el('span', 'card-meta', displayTicker(symbol));
      const value = el('strong', 'market-number', '—');
      const change = el('span', 'market-number stock-change-badge', '—');
      const range = el('span', 'index-range');
      const low = el('span'), track = el('span', 'index-range-track'), high = el('span');
      track.setAttribute('aria-hidden', 'true');
      range.append(low, track, high);
      const stamp = el('time', 'card-meta');
      const meta = el('span', 'index-quote-meta');
      meta.append(ticker, stamp);
      card.append(heading, value, change, range, meta);
      for (const [part, node] of Object.entries({value, change, range, stamp})) node.id = symbol + '-' + part;
      card.setAttribute('aria-describedby', [value, change, range, stamp, indexSource].map(node => node.id).join(' '));
      item.append(card);
      indexTrack.append(item);
      indexNodes.set(symbol, {value, change, range, track, low, high, stamp});
    }
    indexTrack.scrollTo({left: 0, behavior: 'instant'});
  }
  renderIndices();
  const previousIndex = $('indices-prev'), nextIndex = $('indices-next');
  function syncIndexControls() {
    const {scrollLeft, scrollWidth, clientWidth} = indexTrack;
    const fits = scrollWidth - clientWidth < 2;
    const arrows = previousIndex.parentElement;
    // Keep a focused arrow mounted until the user moves focus away.
    arrows.hidden = fits && !arrows.contains(document.activeElement);
    previousIndex.setAttribute('aria-disabled', String(scrollLeft <= 1));
    nextIndex.setAttribute('aria-disabled', String(scrollLeft + clientWidth >= scrollWidth - 1));
  }
  for (const [control, direction] of [[previousIndex, -1], [nextIndex, 1]]) {
    control.addEventListener('click', () => {
      if (control.getAttribute('aria-disabled') === 'true') return;
      const [first, second] = indexTrack.children;
      if (!second) return;
      const step = second.getBoundingClientRect().left - first.getBoundingClientRect().left;
      indexTrack.scrollBy({left: direction * step});
    });
  }
  indexTrack.addEventListener('scroll', syncIndexControls, {passive: true});
  previousIndex.parentElement.addEventListener('focusout', () => queueMicrotask(syncIndexControls));
  new ResizeObserver(syncIndexControls).observe(indexTrack);
  syncIndexControls();
  for (const [sector, name] of Object.entries(sectorNames)) {
    const card = button('', 'overview-sector', null, () => openPool(sector), '查看 ' + name + ' 样本');
    const average = el('strong', 'market-number sector-average', '—');
    const series = el('span', 'sector-series');
    const distribution = el('small', 'sector-distribution');
    const meta = el('small', 'sector-coverage');
    const date = el('time'), coverage = el('span');
    const bar = el('span', 'sector-breadth');
    bar.setAttribute('aria-hidden', 'true');
    const segments = ['up', 'flat', 'down'].map((direction) => {
      const segment = el('span');
      segment.dataset.direction = direction;
      bar.append(segment);
      return segment;
    });
    meta.append(date, coverage);
    series.append(bar, distribution, meta);
    card.append(el('span', 'overview-sector-name', name), series, average);
    distribution.id = 'overview-sector-dist-' + sector;
    meta.id = 'overview-sector-meta-' + sector;
    average.id = 'overview-sector-average-' + sector;
    card.setAttribute('aria-describedby', [distribution.id, meta.id, average.id].join(' '));
    $('overview-sectors').append(card);
    sectorNodes.set(sector, {average, bar, segments, distribution, date, coverage});
  }

  const watchColumns = [
    {key: 'name', type: 'text', label: '证券'}, {key: 'symbol', type: 'text', label: '代码'},
    {key: 'price', type: 'number', label: '最新价', quoteBacked: true},
    {key: 'change', type: 'number', label: '涨跌幅', quoteBacked: true},
    {key: 'amount', type: 'number', label: '成交额', quoteBacked: true},
    {key: 'time', type: 'date', label: '行情时间', quoteBacked: true},
  ];
  const watchSort = {};
  let sortWatch, portfolioLayout, newWatchRows;
  const sortKey = $('watch-sort-key'), direction = $('watch-sort-direction'), sortAgain = $('watch-sort-reapply');
  sortKey.append(new Option('默认顺序', ''), ...watchColumns.map(col => new Option(col.label, col.key)));
  function syncWatchControls() {
    sortKey.value = watchSort.key || '';
    direction.hidden = !watchSort.key;
    sortAgain.hidden = !watchNodes.size || !watchColumns.some(col => col.key === watchSort.key && col.quoteBacked);
    const ascending = watchSort.direction === 'asc';
    direction.firstElementChild.textContent = ascending ? '↑' : '↓';
    direction.lastElementChild.textContent = ascending ? '升序' : '降序';
    direction.title = ascending ? '切换为降序' : '切换为升序';
    direction.setAttribute('aria-label', direction.title);
  }
  sortKey.onchange = () => {
    const column = watchColumns.find(col => col.key === sortKey.value);
    watchSort.key = column?.key || '';
    watchSort.direction = column ? (column.type === 'text' ? 'asc' : 'desc') : '';
    sortWatch?.();
    syncWatchControls();
  };
  direction.onclick = () => {
    watchSort.direction = watchSort.direction === 'asc' ? 'desc' : 'asc';
    sortWatch?.();
    syncWatchControls();
  };

  sortAgain.onclick = () => sortWatch?.();

  function renderWatch() {
    const stocks = marketRows(account().stocks);
    const next = JSON.stringify([account().id, stocks]);
    if (next === watchKey) return;
    watchKey = next;
    watchNodes.clear();
    sortWatch = undefined;
    $('watch-sort-tools').hidden = !stocks.length;
    const target = $('overview-watch-data');
    if (!stocks.length) {
      target.replaceChildren(el('p', 'market-empty', '当前市场暂无自选股。'));
      syncWatchControls();
      return;
    }
    const grid = table(el, '我的自选行情', watchColumns.map(col => col.label));
    grid.table.className = 'watch-quotes';
    grid.table.setAttribute('role', 'table');
    for (const stock of stocks) {
      const row = el('tr');
      const name = el('th'); name.scope = 'row';
      const title = button(preferredName(stock.symbol), 'watch-stock-link', null, () => openStock(stock.symbol));
      name.append(title);
      const code = el('td', 'watch-code', displayTicker(stock.symbol));
      const priceText = el('strong', 'market-number'), currency = el('small', 'card-meta');
      const quote = el('td', 'watch-price');
      quote.append(priceText, currency);
      const change = el('span', 'market-number stock-change-badge'), move = el('td', 'watch-change');
      move.append(change);
      const amount = el('td', 'watch-amount'), turnover = el('span', 'market-number');
      amount.append(el('span', 'watch-amount-label', '成交额 '), turnover);
      const stamp = el('time'), time = el('td', 'watch-time');
      time.append(stamp);
      row.append(name, code, quote, move, amount, time);
      row.addEventListener('click', event => {
        if (!event.target.closest('button') && !window.getSelection()?.toString()) openStock(stock.symbol);
      });
      grid.body.append(row);
      watchNodes.set(stock.symbol, {row, title, priceText, currency, change, turnover, stamp});
    }
    sortWatch = makeSortable(grid.table, watchColumns, watchSort);
    newWatchRows = true;
    grid.table.tHead.addEventListener('click', syncWatchControls);
    syncWatchControls();
    target.replaceChildren(grid.table);
  }

  function renderPortfolio() {
    const rows = marketRows(portfolio?.positions ?? []);
    const wallets = (portfolio?.wallets ?? []).filter(item => item.currency === marketCurrency());
    const hasSnapshot = rows.length > 0 || wallets.length > 0;
    const label = `模拟盘 · ${marketName()}`;
    $('overview-paper-status').textContent = portfolioStatus === 'loading'
      ? label + (hasSnapshot ? ' · 正在更新' : ' · 正在读取持仓')
      : portfolioStatus === 'error'
        ? label + (hasSnapshot ? ' · 更新失败，显示上次数据' : ' · 暂时无法读取持仓')
        : `${label} · ${!wallets.length ? '尚未设置该币种的模拟资金' : rows.length ? rows.length + ' 只' : '暂无持仓'}`;
    const layout = JSON.stringify([account().id, selectedMarket, wallets]);
    if (portfolioLayout === layout) return;
    portfolioLayout = layout;
    portfolioNodes = [];
    const content = $('overview-paper');
    content.replaceChildren();
    for (const wallet of wallets.length ? wallets : [null]) {
      const ledger = el('div', 'overview-ledger');
      const heading = el('div', 'overview-ledger-heading');
      const equity = el('strong', 'market-number', '—');
      const equityLabel = el('span', '', '合计权益 ');
      equityLabel.append(equity);
      heading.append(el('strong', '', wallet?.currency ?? marketCurrency()), equityLabel);
      const metrics = el('dl', 'overview-ledger-metrics');
      const fields = Object.fromEntries([
        ['unrealized', '浮动盈亏'], ['total', '总盈亏'], ['today', '今日盈亏'],
      ].map(([key, title]) => {
        const metric = el('div'), node = el('dd', 'market-number', '—');
        node.dataset.pnl = key;
        metric.append(el('dt', '', title), node);
        metrics.append(metric);
        return [key, node];
      }));
      const coverage = el('p', 'market-caption');
      const todayNote = el('p', 'market-caption');
      ledger.append(heading, metrics, coverage, todayNote);
      content.append(ledger);
      if (wallet) portfolioNodes.push({wallet, equity, fields, coverage, todayNote});
    }
  }

  function syncPortfolioOwner() {
    if (portfolioOwner === account().id) return;
    portfolioOwner = account().id;
    portfolio = null;
    portfolioStatus = 'loading';
    renderPortfolio();
  }

  function update() {
    syncPortfolioOwner();
    renderWatch();
    const indexTimes = [];
    const sources = new Set();
    for (const [symbol, refs] of indexNodes) {
      const quote = quotes.get(symbol);
      refs.value.textContent = price(quote?.price);
      refs.value.classList.toggle('market-placeholder', !Number.isFinite(quote?.price));
      const delta = Number.isFinite(quote?.price) && Number.isFinite(quote?.previous_close) ? quote.price - quote.previous_close : null;
      setSigned(refs.change, quote?.change_pct, (pct) => delta == null ? percent(pct)
        : `${delta > 0 ? '+' : ''}${number(delta)} 点 · ${percent(pct)}`);
      refs.change.classList.toggle('market-placeholder', quote?.change_pct == null);
      const hasRange = Number.isFinite(quote?.low) && Number.isFinite(quote?.high) && quote.high >= quote.low;
      refs.low.textContent = hasRange ? price(quote.low) : '日内区间 —';
      refs.high.textContent = hasRange ? price(quote.high) : '';
      refs.track.hidden = !hasRange;
      const hasMarker = hasRange && Number.isFinite(quote.price) && quote.high > quote.low;
      refs.track.toggleAttribute('data-marked', hasMarker);
      if (hasMarker) {
        const position = (quote.price - quote.low) / (quote.high - quote.low);
        refs.track.style.setProperty('--position', (Math.min(1, Math.max(0, position)) * 100) + '%');
      }
      refs.range.title = hasRange ? `日内区间 · 最低 ${price(quote.low)}，最高 ${price(quote.high)}` : '未取得日内区间';
      refs.range.setAttribute('aria-label', refs.range.title);
      const time = marketStamp(quote);
      const provider = providerLabel(quote?.source);
      if (time) sources.add(`${time.slice(0, 10)} · ${provider}`);
      indexTimes.push({stamp: refs.stamp, quote, time, provider});
    }
    // Share only the date and source. Each index keeps its own market-local time and freshness.
    const shared = sources.size === 1 ? [...sources][0] : '';
    if (indexSource.textContent !== shared) indexSource.textContent = shared;
    for (const {stamp, quote, time, provider} of indexTimes) {
      const status = quote?.cached_at ? ' · 本机缓存' : quote?.stale ? ' · 快照' : '';
      if (time) stamp.dateTime = quote.as_of;
      else stamp.removeAttribute('datetime');
      const full = time ? `${time} · ${provider}${status}` : '暂无报价';
      stamp.textContent = time && shared ? time.slice(11) + status : full;
      stamp.title = full;
    }
    for (const [symbol, refs] of watchNodes) {
      const quote = watchQuotes.get(symbol);
      refs.title.textContent = preferredName(symbol);
      refs.priceText.textContent = price(quote?.price);
      refs.priceText.classList.toggle('market-placeholder', !Number.isFinite(quote?.price));
      refs.currency.textContent = quote?.quote_currency ?? quote?.currency ?? '';
      setSigned(refs.change, quote?.change_pct);
      refs.turnover.textContent = quantity(quote?.turnover_amount);
      const time = marketStamp(quote);
      refs.stamp.dateTime = time ? quote.as_of : '';
      refs.stamp.textContent = time ? time.slice(5) + (quote.cached_at ? ' · 本机缓存' : quote.stale ? ' · 快照' : '') : '暂无报价';
      refs.stamp.title = time ? `${time} · ${providerLabel(quote.source)}` : '';
      setSortValues(refs.row, [refs.title.textContent, displayTicker(symbol), quote?.price, quote?.change_pct,
        quote?.turnover_amount, quote?.as_of]);
    }
    // Quote updates change the values in place. Apply the saved sort only
    // when building a new row set, or when the user explicitly sorts it.
    if (newWatchRows) {
      newWatchRows = false;
      sortWatch?.();
    }
    const breadth = marketBreadth([...watchNodes.keys()], watchQuotes);
    // Lucian UX/UI Prompt #099 · MIT License (c) 2026 Seokwoooo. https://lucianlabs.dev/uxui-prompt/
    breadthRings.hidden = !breadth.count;
    breadthCounts.hidden = !breadth.count;
    for (const ring of breadthRings.children) {
      ring.style.setProperty('--breadth-angle', (breadth.count ? breadth[ring.dataset.breadth] / breadth.count : 0) + 'turn');
    }
    if (breadth.count) {
      for (const counter of breadthCounts.querySelectorAll('b')) counter.textContent = breadth[counter.dataset.breadthCount];
      breadthDate.textContent = `${breadth.date} · 同日 ${breadth.count}/${watchNodes.size}`;
    } else {
      breadthDate.textContent = watchNodes.size ? '暂缺同日涨跌幅' : '';
    }
    for (const [sector, refs] of sectorNodes) {
      const sample = catalog[sector] ?? [];
      const b = marketBreadth(sample.map(({symbol}) => symbol), quotes);
      setSigned(refs.average, b.average);
      refs.bar.hidden = !b.count;
      for (const segment of refs.segments) segment.style.flexGrow = b[segment.dataset.direction];
      const distribution = b.count ? `涨 ${b.up} · 平 ${b.flat} · 跌 ${b.down}`
        : sample.length ? '暂无同日报价' : '未取得样本';
      const coverage = `覆盖 ${b.count}/${sample.length}`;
      refs.date.hidden = !b.date;
      refs.coverage.hidden = !sample.length;
      if (refs.date.dateTime !== b.date) {
        refs.date.dateTime = b.date;
        refs.date.textContent = b.date;
      }
      if (refs.distribution.textContent !== distribution) refs.distribution.textContent = distribution;
      if (refs.coverage.textContent !== coverage) refs.coverage.textContent = coverage;
    }
    const positions = marketRows(portfolio?.positions ?? []);
    for (const {wallet, equity, fields, coverage, todayNote} of portfolioNodes) {
      const pnl = accountPnl(wallet, positions, portfolio?.daily?.[wallet.currency], quotes);
      equity.textContent = number(pnl.equity == null ? null : pnl.equity / 100);
      for (const [key, node] of Object.entries(fields)) setSigned(node, pnl[key], signedMoney);
      coverage.textContent = pnl.positions ? [
        `持仓估值 ${pnl.valued}/${pnl.positions}`,
        pnl.quoteAt && `最早报价快照 ${marketStamp(pnl.quoteAt)}`,
      ].filter(Boolean).join(' · ') : '当前无持仓';
      if (!Number.isFinite(wallet.net_contributions)) coverage.textContent += ' · 净入金记录待核对';
      const dailyQuote = pnl.todayQuote && marketStamp(pnl.todayQuote);
      todayNote.textContent = [
        `今日 ${pnl.day}（市场当地）`,
        !pnl.dailyReady ? '今日账本暂未取得'
          : pnl.missing ? `${pnl.missing} 只标的缺少当日报价或昨收`
            : [dailyQuote && dailyQuote !== marketStamp(pnl.quoteAt) && `最早报价快照 ${dailyQuote}`, '成交含费'].filter(Boolean).join(' · '),
      ].join(' · ');
    }
  }

  function refresh() {
    if (indexMarket !== selectedMarket) {
      indexMarket = selectedMarket;
      renderIndices();
      syncIndexControls();
      renderPortfolio();
    }
    $('overview-sectors').closest('section').hidden = indexMarket !== 'CN';
    const owner = account();
    $('overview-account').textContent = `${owner.name} · ${marketRows(owner.stocks).length} 只本市场自选`;
    const runs = researchRuns(workspace.threads, owner.id, workspace.reportFiles).filter(({turn}) => runSymbols(turn).some(inMarket)).slice(0, 4);
    const nextReportKey = JSON.stringify(runs.map(({turn, question}) =>
      [turn.id, question, turn.completedAt, turn.reportFile, turn.skill?.name]));
    if (nextReportKey !== reportKey) {
      reportKey = nextReportKey;
      $('overview-reports').replaceChildren(runs.length ? overviewReportsList(el, runs, openReport)
        : el('p', 'market-empty', '当前市场暂无关联研究。'));
    }
    update();
  }

  function setPortfolio(owner, snapshot) {
    if (owner !== account().id || (owner === portfolioOwner && portfolio === snapshot)) return;
    syncPortfolioOwner();
    portfolio = snapshot;
    renderPortfolio();
    update();
  }

  function setPortfolioStatus(owner, status) {
    if (owner !== account().id) return;
    syncPortfolioOwner();
    if (portfolioStatus === status) return;
    portfolioStatus = status;
    renderPortfolio();
    update();
  }

  return {refresh, update, setPortfolio, setPortfolioStatus,
    paperQuoteSymbols: () => portfolioOwner === account().id
      ? (portfolio?.daily?.[marketCurrency()]?.trades ?? []).filter(({shares}) => shares < 0).map(({symbol}) => symbol)
      : [],
    symbols: () => [...indexNodes.keys(), ...marketRows(Object.values(catalog).flat()).map(({symbol}) => symbol)],
  };
}

export function createStockDetail({workspace, account, quotes, catalog, preferredName, renderIcons,
  openReport, addWatch, openMind, openResearch, openChanResearch, openTrade, paperPosition}) {
  const history = $('detail-history');
  const volumePeriod = $('detail-volume-period'), volumeStatus = $('detail-volume-status');
  const trade = $('detail-trade');
  const unsignedPercent = amount => Number.isFinite(amount) ? number(amount) + '%' : '—';
  const providerLabels = Object.freeze({
    tencent: '腾讯财经', eastmoney: '东方财富', sina: '新浪财经', baostock: 'Baostock',
    akshare: 'AkShare', yahoo: 'Yahoo Finance', yfinance: 'yfinance', coingecko: 'CoinGecko',
    fred: 'FRED', apilot: 'AlphaPilot/apilot',
  });
  const providersByMarket = Object.freeze({
    CN: {day: ['tencent', 'eastmoney', 'sina', 'baostock', 'akshare', 'apilot', 'yfinance', 'fred'], line: ['tencent', 'eastmoney'], minute: ['tencent', 'eastmoney']},
    US: {day: ['tencent', 'yahoo', 'apilot', 'yfinance', 'coingecko', 'fred'], line: ['tencent', 'yahoo'], minute: ['tencent', 'yahoo']},
    HK: {day: ['tencent', 'eastmoney', 'yahoo', 'yfinance', 'fred'], line: ['tencent', 'yahoo'], minute: ['tencent', 'yahoo']},
    JP: {day: ['tencent', 'yahoo', 'yfinance', 'fred'], line: ['tencent', 'yahoo'], minute: ['tencent', 'yahoo']},
    KR: {day: ['tencent', 'yahoo', 'yfinance', 'fred'], line: ['tencent', 'yahoo'], minute: ['tencent', 'yahoo']},
    SG: {day: ['tencent', 'yahoo', 'yfinance', 'fred'], line: ['tencent', 'yahoo'], minute: ['tencent', 'yahoo']},
  });
  let windowRows = [], bookSortRows, plottedPeriod;
  const bookSort = {}, historySort = {};
  const reorderBook = $('detail-book-reorder');
  reorderBook.addEventListener('click', () => bookSortRows?.());
  mountMarketSegments($('detail-tabs'));
  mountMarketSegments($('detail-periods'));
  const company = createCompanyTabs({el, button, table, load: fetchMarket, onDisclosures: showDisclosures});
  const chart = createMarketChart($('detail-canvas'), $('detail-point'), $('detail-chart-readout'), (rows) => {
    windowRows = rows;
    company.setMarketWindow(rows[0].time.slice(0, 10), rows.at(-1).time.slice(0, 10));
    $('detail-history-caption').textContent = `当前窗口 · ${rows.length} 条`;
    if (history.open) renderHistory();
  }, openChanResearch);
  let symbol, period = 'day', provider = '', chartLoad, disclosureLoad, books, metricNodes = new Map();
  const metricSets = [
    ['detail-snapshot', [['开盘','open',price], ['最高','high',price], ['最低','low',price], ['昨收','previous_close',price]]],
    ['detail-volume-metrics', [['成交量','volume',quantity], ['成交额','turnover_amount',quantity],
      ['量比','relative_volume',number], ['换手率','turnover_pct',unsignedPercent]]],
    ['detail-quote-stats', [['振幅','amplitude_pct',percent], ['涨停价','limit_up',price], ['跌停价','limit_down',price]]],
    ['detail-valuation', [['市盈率','pe',number], ['市净率','pb',number], ['总市值','market_cap',quantity], ['流通市值','float_cap',quantity]]],
  ];
  for (const [id, fields] of metricSets) {
    $(id).append(...fields.map(([label, key, format]) => {
      const entry = el('div'), value = el('dd', 'market-number');
      entry.append(el('dt', '', label), value); metricNodes.set(key, {value, format});
      return entry;
    }));
  }

  function book() {
    const grid = table(el, '盘口档位', ['档位', '买价', '买量', '卖价', '卖量']);
    books = [];
    for (let index = 0; index < (mainland(symbol) ? 5 : 1); index++) {
      const row = el('tr'), depth = el('th', '', String(index + 1)); depth.scope = 'row';
      const levels = Array.from({length: 4}, () => el('td', 'market-number', '—'));
      row.append(depth, ...levels); grid.body.append(row); books.push(levels);
    }
    bookSortRows = books.length > 1 ? makeSortable(grid.table, [
      {key: 'level', type: 'number', first: 'asc'}, {key: 'bid', type: 'number'}, {key: 'bidSize', type: 'number'},
      {key: 'ask', type: 'number'}, {key: 'askSize', type: 'number'},
    ], bookSort) : null;
    reorderBook.hidden = true;
    grid.table.tHead.addEventListener('click', () => {
      reorderBook.hidden = !bookSort.key || bookSort.key === 'level';
    });
    $('detail-book').replaceChildren(indexNames.has(symbol) ? el('p', 'market-empty', '指数提供行情与成交数据。') : grid.scroll);
  }

  function update() {
    if (!symbol) return;
    const quote = quotes.get(symbol), isIndex = indexNames.has(symbol);
    $('detail-title').textContent = indexNames.get(symbol) || preferredName(symbol);
    $('detail-meta').textContent = `${displayTicker(symbol)} · ${isIndex ? '指数' : regionName(symbol)}${quote ? ' · ' + (isIndex ? '点' : quote.quote_currency ?? quote.currency) : ''}`;
    $('detail-price').textContent = price(quote?.price);
    const delta = quote ? quote.price - quote.previous_close : null;
    $('detail-change').textContent = quote ? `${delta > 0 ? '+' : ''}${price(delta)}　${percent(quote.change_pct)}` : '—';
    $('detail-change').dataset.sign = sign(delta);
    const stamp = marketStamp(quote);
    const quoteStatus = stamp ? `${stamp} 当地时间${quote.cached_at ? ' · 本机缓存' : quote.stale ? ' · 最新可用快照' : ''}`
      : workspace.sources.quotes ? '暂无报价时点' : '报价通道已关闭';
    const provider = providerLabel(quote?.source);
    $('detail-as-of').textContent = stamp ? `${quoteStatus} · ${provider}` : quoteStatus;
    $('detail-volume-as-of').textContent = quoteStatus;
    for (const [key, {value, format}] of metricNodes) {
      const item = quote?.[key], formatted = format(item);
      const currency = quote?.quote_currency ?? quote?.currency;
      const unit = key === 'volume' && !isIndex ? '股' : ['turnover_amount', 'market_cap', 'float_cap'].includes(key) ? currency : '';
      value.textContent = formatted + (Number.isFinite(item) && unit ? ' ' + unit : '');
      value.classList.toggle('market-placeholder', !Number.isFinite(item));
    }
    for (const [index, levels] of (books ?? []).entries()) {
      const bid = quote?.bid?.[index], ask = quote?.ask?.[index];
      setSortValues(levels[0].parentElement, [index + 1, bid?.price, bid?.size, ask?.price, ask?.size]);
      for (const [cell, text] of [[levels[0], price(bid?.price)], [levels[1], quantity(bid?.size)],
        [levels[2], price(ask?.price)], [levels[3], quantity(ask?.size)]]) {
        cell.textContent = text;
        cell.classList.toggle('market-placeholder', text === '—');
      }
    }
    const watched = account().stocks.some((item) => item.symbol === symbol);
    $('detail-watch').disabled = watched;
    $('detail-watch').querySelector('span').textContent = watched ? '已在自选' : '加入自选';
    const held = isIndex ? null : paperPosition(symbol);
    const caption = held ? `模拟持仓 ${quantity(held.quantity)} 股` : '当前账户暂无模拟持仓';
    if ($('detail-paper-position').textContent !== caption) $('detail-paper-position').textContent = caption;
  }

  let historyGrid, historyMode;
  function renderHistory() {
    const isLine = plottedPeriod === 'line';
    const fields = isLine ? ['close', 'volume'] : ['open', 'high', 'low', 'close', 'volume'];
    if (!historyGrid || historyMode !== isLine) {
      historyMode = isLine;
      const headers = isLine ? ['时间', '价格', '成交量'] : ['日期', '开盘', '最高', '最低', '收盘', '成交量'];
      historyGrid = table(el, '窗口内行情数据', headers);
      const columns = [{key: 'time', type: 'date'}, ...fields.map(key => ({key, type: 'number'}))];
      if (!columns.some(col => col.key === historySort.key)) Object.assign(historySort, {key: '', direction: ''});
      historyGrid.sort = makeSortable(historyGrid.table, columns, historySort);
      $('detail-history-table').replaceChildren(historyGrid.scroll);
    }
    const rows = windowRows.slice().reverse().map(point => {
      const row = el('tr'), day = el('th', '', point.time.slice(0, 16).replace('T', ' '));
      day.scope = 'row';
      row.append(day, ...fields.map(key => {
        const value = point[key];
        const cell = el('td', 'market-number', key === 'volume' ? quantity(value) : price(value));
        cell.classList.toggle('market-placeholder', !Number.isFinite(value));
        return cell;
      }));
      setSortValues(row, [point.time, ...fields.map(key => point[key])]);
      return row;
    });
    historyGrid.body.replaceChildren(...rows);
    historyGrid.sort();
  }

  function availableProviders() {
    const market = marketFor(symbol);
    const group = period === 'line' ? 'line' : /^m\d/.test(period) ? 'minute' : 'day';
    return providersByMarket[market]?.[group] ?? [];
  }

  function renderProviderOptions() {
    const select = $('detail-provider');
    const options = availableProviders();
    const current = options.includes(provider) ? provider : '';
    provider = current;
    select.replaceChildren(
      new Option('自动回退', ''),
      ...options.map(id => new Option(providerLabels[id] ?? id, id))
    );
    select.value = current;
    select.closest('label').hidden = !options.length;
  }

  function loadChart({silent = false} = {}) {
    chartLoad?.abort();
    const controller = new AbortController(); chartLoad = controller;
    const intraday = period === 'line' || /^m\d/.test(period);
    const channel = intraday ? 'intraday' : 'daily';
    $('detail-adjust').disabled = intraday || regional(symbol);
    $('detail-adjust').closest('label').hidden = regional(symbol);
    // 静默刷新保留当前图表与历史表，避免推送触发的自动重载闪烁。
    if (!silent) {
      $('detail-history').hidden = $('detail-chart-source').hidden = true;
      chart.update(null);
      windowRows = [];
      volumePeriod.textContent = periods[period];
      volumeStatus.textContent = '正在读取该周期成交量…';
    }
    const status = $('detail-chart-status'), retry = $('detail-chart-retry');
    if (!silent) {
      retry.hidden = true;
      status.removeAttribute('data-error');
    }
    if (!workspace.sources[channel]) {
      chartLoad = null;
      company.setMarketWindow();
      status.textContent = '行情通道已关闭，可在设置中启用。';
      volumeStatus.textContent = '行情通道已关闭。';
      return;
    }
    if (!silent) status.textContent = '正在读取行情…';
    const params = {symbol, period, adjustment: regional(symbol) ? 'raw' : $('detail-adjust').value};
    if (provider) params.provider = provider;
    fetchMarket('series', params, controller.signal).then((result) => {
      if (chartLoad !== controller) return;
      if (!result.rows.length) {
        if (silent && windowRows.length) return;
        chart.update(null);
        company.setMarketWindow();
        status.textContent = '行情源未提供此周期的数据。';
        return;
      }
      plottedPeriod = intraday && result.rows.every(row => !Number.isFinite(row.open)) ? 'line' : period;
      volumePeriod.textContent = plottedPeriod === period ? periods[period] : '分时替代';
      chart.update({...result, period: plottedPeriod, account: account().id, keepWindow: silent, volumeUnit: indexNames.has(symbol) ? '' : '股'});
      const last = result.rows.at(-1).time.slice(0, 16).replace('T',' ');
      const basis = result.adjustment === 'qfq' ? '前复权' : '不复权';
      retry.hidden = true;
      status.removeAttribute('data-error');
      const providerName = provider ? (providerLabels[provider] ?? provider) : '自动回退';
      status.textContent = `${result.rows.length} ${plottedPeriod === 'line' ? '个分时点' : '根 K 线'} · 截至 ${last} · ${basis}`
        + (period === 'week' || period === 'month' ? ' · 按已有日线合成' : '')
        + (plottedPeriod !== period ? ' · 分时替代' : '')
        + (result.stale ? ' · 本机仓库缓存' : '')
        + ` · 数据源：${providerName}`;
      const source = $('detail-chart-source');
      const sourceUrl = result.source?.split(' +warehouse')[0];
      source.hidden = !/^https?:\/\//i.test(sourceUrl ?? '');
      if (!source.hidden) source.href = sourceUrl;
      $('detail-history').hidden = false;
    }).catch((error) => {
      if (chartLoad !== controller || controller.signal.aborted) return;
      if (!silent) {
        status.textContent = error.message;
        status.dataset.error = 'true';
        volumeStatus.textContent = '暂未取得成交量，可在走势图重试。';
        retry.hidden = false;
      }
      if (!silent || !windowRows.length) company.setMarketWindow();
    }).finally(() => {
      if (chartLoad === controller) chartLoad = null;
    });
  }

  // 推送触发的图表自动刷新，限制频率并避开后台标签页，减少对行情源的重复请求。
  let lastChartRefresh = 0;
  function refreshChart() {
    if (!symbol || chartLoad || document.visibilityState === 'hidden') return;
    const now = Date.now();
    if (now - lastChartRefresh < 15_000) return;
    lastChartRefresh = now;
    loadChart({silent: true});
  }

  function showDisclosures() {
    if (disclosureLoad || !mainland(symbol)) return;
    const controller = new AbortController(); disclosureLoad = controller;
    const holder = $('detail-disclosures'), financials = $('detail-financials');
    holder.replaceChildren(el('p', 'market-empty', '正在读取巨潮资讯公告…'));
    financials.replaceChildren(el('p', 'market-empty', '正在读取财报…'));
    function disclosureList(items, emptyMessage) {
      if (!items?.length) return el('p', 'market-empty', emptyMessage);
      const list = el('ul', 'market-disclosures');
      for (const item of items) {
        const entry = el('li'), link = el('a', '', item.title);
        link.href = item.url; link.target = '_blank'; link.rel = 'noopener noreferrer';
        entry.append(el('time', '', item.date), link); list.append(entry);
      }
      return list;
    }
    fetchMarket('disclosures', {symbol}, controller.signal).then((result) => {
      if (disclosureLoad !== controller) return;
      holder.replaceChildren(disclosureList(result.items, '巨潮资讯未返回该标的的近期公告。'));
      financials.replaceChildren(disclosureList(result.financials,
        result.financials === null ? '财报列表暂不可用。' : '巨潮资讯未返回该标的的近期财报。'));
    }).catch((error) => {
      if (disclosureLoad === controller && !controller.signal.aborted) {
        disclosureLoad = null;
        for (const [target, message] of [[holder, error.message], [financials, '财报列表暂不可用。']]) {
          target.replaceChildren(el('p', 'market-empty', message), button('重新读取', 'button', null, showDisclosures));
        }
      }
    });
  }

  function resetDisclosures() {
    disclosureLoad?.abort();
    disclosureLoad = null;
    const cn = mainland(symbol), hk = symbol.endsWith('.HK');
    const reference = {JP: ['东京证券交易所', 'https://www.jpx.co.jp/english/listing/co-search/'],
      KR: ['韩国交易所 KIND', 'https://kind.krx.co.kr/corpgeneral/corpList.do?method=loadInitPage'],
      SG: ['新加坡交易所公告', 'https://www.sgx.com/securities/company-announcements']}[marketFor(symbol)];
    const [name, url] = cn ? ['巨潮资讯', `https://www.cninfo.com.cn/new/fulltextSearch?keyWord=${symbol.slice(2)}`]
      : hk ? ['港交所披露', 'https://www.hkexnews.hk/homelcititlesearch.html']
        : reference ?? ['SEC EDGAR', `https://www.sec.gov/cgi-bin/browse-edgar?CIK=${encodeURIComponent(symbol)}&owner=exclude&action=getcompany`];
    for (const id of ['detail-issuer', 'detail-financial-issuer']) {
      const issuer = $(id);
      issuer.href = url;
      issuer.textContent = name;
    }
    $('detail-disclosures').replaceChildren(...(cn ? [] : [el('p', 'market-empty', '在披露平台查看发行人公告。')]));
    $('detail-financials').replaceChildren(...(cn ? [] : [el('p', 'market-empty', '在披露平台查阅财报原件。')]));
  }

  function show(next) {
    const changed = symbol !== next;
    symbol = next;
    if (changed) {
      period = 'day';
      provider = '';
    }
    const isIndex = indexNames.has(symbol);
    $('detail-actions').hidden = $('detail-reports-section').hidden = trade.hidden = isIndex;
    resetDisclosures();
    company.show(symbol, isIndex);
    if (changed || !books) {
      Object.assign(bookSort, {key: '', direction: ''});
      book();
    }
    update();
    const buttons = Object.entries(periods).filter(([name]) => regional(symbol) ? ['day', 'week', 'month'].includes(name)
      : !/^m\d/.test(name) || mainland(symbol)).map(([key, title]) => {
      const control = button(title.replace(' 分钟', '分'), 'button', null, () => {
        period = key;
        renderProviderOptions();
        for (const item of $('detail-periods').children) item.setAttribute('aria-pressed', String(item === control));
        loadChart();
      });
      control.title = title;
      control.setAttribute('aria-label', title);
      control.setAttribute('aria-pressed', String(period === key));
      return control;
    });
    $('detail-periods').replaceChildren(...buttons);
    renderProviderOptions();
    const runs = relatedStockReports(workspace, account(), catalog, symbol).slice(0, 6);
    $('detail-reports').replaceChildren(runs.length ? reportsList(el, button, runs, openReport) : el('p', 'market-empty', '当前账户暂无这只证券的研究报告。'));
    loadChart();
    renderIcons();
  }

  $('detail-adjust').addEventListener('change', loadChart);
  $('detail-provider').addEventListener('change', () => {
    provider = $('detail-provider').value;
    loadChart();
  });
  $('detail-chart-retry').addEventListener('click', () => {
    $('detail-chart-status').focus({preventScroll: true});
    loadChart();
  });
  history.addEventListener('toggle', () => { if (history.open && windowRows.length) renderHistory(); });
  $('detail-watch').addEventListener('click', async () => { if (symbol && await addWatch(symbol)) update(); });
  $('detail-mind').addEventListener('click', () => openMind(symbol));
  $('detail-research').addEventListener('click', () => openResearch(symbol));
  $('detail-paper-buy').addEventListener('click', () => openTrade(symbol, 'buy'));
  $('detail-paper-sell').addEventListener('click', () => openTrade(symbol, 'sell'));
  return {show, update, refreshChart, current: () => symbol, leave() { chartLoad?.abort(); disclosureLoad?.abort(); company.leave(); }};
}
