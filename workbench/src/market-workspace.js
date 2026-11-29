import {selectedMarket, inMarket, marketRows, marketCurrency, runSymbols} from './market-scope.js';
import {displayTicker, marketFor, markets, sectorNames} from './state.js';
import {createMarketChart} from './market-chart.js';
import {indices, indexNames, marketBreadth, marketStamp, number, percent, price, quantity, relatedStockReports, sign} from './market-state.js';
import {markedPortfolio} from './paper-state.js';
import {researchRuns, runTime} from './research-state.js';
import {createCompanyTabs} from './company-tabs.js';

const $ = (id) => document.getElementById(id);
const mainland = (symbol) => /^(sh|sz|bj)\d{6}$/.test(symbol);
const periods = {line: '分时', day: '日 K', week: '周 K', month: '月 K', m15: '15 分钟', m30: '30 分钟', m60: '60 分钟'};
const regional = (symbol) => ['JP', 'KR', 'SG'].includes(marketFor(symbol));
const regionName = (symbol) => markets[marketFor(symbol)][0];

async function fetchMarket(path, params, signal) {
  const response = await fetch(`/api/market/${path}?${new URLSearchParams(params)}`, {signal});
  const data = await response.json();
  if (!response.ok) throw new Error(data.detail || '行情暂不可用');
  return data;
}

function setSigned(node, value, format = percent) {
  node.textContent = format(value);
  node.dataset.sign = sign(value);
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
  return {scroll, body};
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

export function createMarketOverview({workspace, account, quotes, watchQuotes, catalog, preferredName, el, button, openStock,
  openReport, openPool}) {
  const watchNodes = new Map(), indexNodes = new Map(), sectorNodes = new Map(), positionNodes = new Map();
  let portfolio, portfolioOwner, watchKey, portfolioNodes = new Map();
  const indexTrack = $('overview-indices');
  let indexMarket = selectedMarket;
  function renderIndices() {
    indexNodes.clear();
    indexTrack.replaceChildren();
    for (const [symbol, name] of indices.filter(([ticker]) => marketFor(ticker) === indexMarket)) {
      const item = el('li');
      const card = button('', 'market-index', null, () => openStock(symbol), '查看 ' + name);
      const heading = el('span', 'market-index-head');
      heading.append(el('span', 'market-index-name', name), el('span', 'card-chip', displayTicker(symbol)));
      const value = el('strong', 'market-number', '—');
      const change = el('span', 'market-number stock-change-badge', '—');
      const details = el('span', 'index-details');
      const fields = {};
      for (const [key, label] of [['previous_close', '昨收'], ['open', '今开'], ['low', '最低'], ['high', '最高']]) {
        const row = el('span');
        fields[key] = el('b', 'market-number', '—');
        row.append(el('small', '', label), fields[key]);
        details.append(row);
      }
      const stamp = el('time', 'card-meta');
      card.append(heading, value, change, details, stamp);
      item.append(card);
      indexTrack.append(item);
      indexNodes.set(symbol, {value, change, fields, stamp});
    }
    indexTrack.scrollTo({left: 0, behavior: 'instant'});
  }
  renderIndices();
  const previousIndex = $('indices-prev'), nextIndex = $('indices-next');
  function syncIndexControls() {
    const {scrollLeft, scrollWidth, clientWidth} = indexTrack;
    previousIndex.setAttribute('aria-disabled', String(scrollLeft <= 1));
    nextIndex.setAttribute('aria-disabled', String(scrollLeft + clientWidth >= scrollWidth - 1));
  }
  for (const [control, direction] of [[previousIndex, -1], [nextIndex, 1]]) {
    control.addEventListener('click', () => {
      if (control.getAttribute('aria-disabled') === 'true') return;
      const [first, second] = indexTrack.children;
      const step = second.getBoundingClientRect().left - first.getBoundingClientRect().left;
      indexTrack.scrollBy({left: direction * step});
    });
  }
  indexTrack.addEventListener('scroll', syncIndexControls, {passive: true});
  new ResizeObserver(syncIndexControls).observe(indexTrack);
  syncIndexControls();
  for (const [sector, name] of Object.entries(sectorNames)) {
    const card = button('', 'overview-sector', null, () => openPool(sector), '查看 ' + name + ' 样本');
    const average = el('strong', 'market-number', '—'), coverage = el('small'), distribution = el('small', 'sector-distribution');
    const bar = el('span', 'sector-breadth');
    bar.setAttribute('aria-hidden', 'true');
    const segments = ['up', 'flat', 'down'].map((direction) => {
      const segment = el('span');
      segment.dataset.direction = direction;
      bar.append(segment);
      return segment;
    });
    card.append(el('span', 'overview-sector-name', name), average, bar, distribution, coverage);
    $('overview-sectors').append(card);
    sectorNodes.set(sector, {average, bar, segments, distribution, coverage});
  }

  function renderWatch() {
    const stocks = marketRows(account().stocks);
    const next = JSON.stringify([account().id, stocks]);
    if (next === watchKey) return;
    watchKey = next;
    watchNodes.clear();
    const cards = el('ul', 'overview-stock-cards');
    for (const stock of stocks) {
      const row = el('li');
      const card = button('', 'overview-stock-card', null, () => openStock(stock.symbol));
      const ticker = el('span', 'overview-stock-identity');
      const title = el('strong', '', preferredName(stock.symbol));
      ticker.append(title, el('small', '', displayTicker(stock.symbol)));
      const numbers = el('span', 'overview-stock-numbers');
      const priceText = el('strong', 'market-number'), currency = el('span', 'card-meta');
      const quote = el('span', 'stock-card-price');
      quote.append(priceText, currency);
      const change = el('span', 'market-number stock-change-badge', '—');
      const footer = el('span', 'overview-stock-meta');
      const turnover = el('span', 'market-number'), stamp = el('time');
      footer.append(turnover, stamp);
      numbers.append(quote, change);
      card.append(ticker, numbers, footer);
      row.append(card);
      cards.append(row);
      watchNodes.set(stock.symbol, {title, priceText, currency, change, turnover, stamp});
    }
    $('overview-watch').replaceChildren(stocks.length ? cards : el('p', 'market-empty', '当前市场暂无自选股。'));
  }

  function renderPositions() {
    portfolioNodes = new Map();
    positionNodes.clear();
    if (!portfolio?.wallets.some(wallet => wallet.currency === marketCurrency())) {
      $('overview-paper').replaceChildren(el('p', 'market-empty', '当前市场尚未设置模拟资金。'));
      return;
    }
    const summary = el('dl', 'overview-wallets');
    for (const wallet of portfolio.wallets.filter(item => item.currency === marketCurrency())) {
      const item = el('div');
      const value = el('dd', 'market-number'), coverage = el('small'), performance = el('small', 'overview-wallet-performance');
      item.append(el('dt', '', wallet.currency + ' 权益'), value, performance, coverage);
      summary.append(item);
      portfolioNodes.set(wallet.currency, {wallet, value, coverage, performance});
    }
    const grid = table(el, '模拟持仓摘要', ['证券', '股数', '市值', '浮动盈亏']);
    for (const item of marketRows(portfolio.positions).slice(0, 6)) {
      const row = el('tr'), ticker = el('th');
      ticker.scope = 'row';
      ticker.append(button(preferredName(item.symbol), 'market-text-link', null, () => openStock(item.symbol)), el('small', '', item.currency));
      const value = el('td', 'market-number'), gain = el('td', 'market-number');
      row.append(ticker, el('td', 'market-number', quantity(item.quantity)), value, gain); grid.body.append(row);
      positionNodes.set(item.symbol, {value, gain});
    }
    $('overview-paper').replaceChildren(summary, positionNodes.size ? grid.scroll : el('p', 'market-empty', '暂无模拟持仓。'));
  }

  function update() {
    if (portfolioOwner !== account().id) { portfolio = null; portfolioOwner = account().id; renderPositions(); }
    renderWatch();
    for (const [symbol, refs] of indexNodes) {
      const quote = quotes.get(symbol);
      refs.value.textContent = price(quote?.price);
      const delta = quote && Number.isFinite(quote.previous_close) ? quote.price - quote.previous_close : null;
      setSigned(refs.change, quote?.change_pct, (pct) => delta == null ? percent(pct)
        : `${delta > 0 ? '+' : ''}${number(delta)} 点 · ${percent(pct)}`);
      for (const [key, node] of Object.entries(refs.fields)) node.textContent = price(quote?.[key]);
      const time = marketStamp(quote);
      refs.stamp.dateTime = time ? quote.as_of : '';
      const provider = quote?.source === 'yahoo' ? 'Yahoo Finance' : '腾讯财经';
      refs.stamp.textContent = time ? `${time.slice(5)} · ${provider}${quote.stale ? ' · 快照' : ''}` : '暂无报价';
      refs.stamp.title = time;
    }
    for (const [symbol, refs] of watchNodes) {
      const quote = watchQuotes.get(symbol);
      refs.title.textContent = preferredName(symbol);
      refs.priceText.textContent = price(quote?.price);
      refs.currency.textContent = quote?.quote_currency ?? quote?.currency ?? '';
      setSigned(refs.change, quote?.change_pct);
      refs.turnover.textContent = quote?.turnover_amount == null ? '' : `成交额 ${quantity(quote.turnover_amount)}`;
      const time = marketStamp(quote);
      refs.stamp.dateTime = time ? quote.as_of : '';
      refs.stamp.textContent = time ? time.slice(5) + (quote.stale ? ' · 快照' : '') : '暂无报价';
      refs.stamp.title = time;
    }
    const breadth = marketBreadth([...watchNodes.keys()], watchQuotes);
    $('overview-breadth').textContent = breadth.count ? `${breadth.date} · 上涨 ${breadth.up} · 下跌 ${breadth.down} · 持平 ${breadth.flat} · 覆盖 ${breadth.count}/${watchNodes.size}` : '等待自选行情';
    for (const [sector, refs] of sectorNodes) {
      const sample = catalog[sector] ?? [];
      const b = marketBreadth(sample.map(({symbol}) => symbol), quotes);
      setSigned(refs.average, b.average);
      refs.bar.hidden = !b.count;
      for (const segment of refs.segments) segment.style.flexGrow = b[segment.dataset.direction];
      refs.distribution.textContent = b.count ? `涨 ${b.up} · 平 ${b.flat} · 跌 ${b.down}` : '';
      refs.coverage.textContent = b.date ? `${b.date.slice(5)} · 覆盖 ${b.count}/${sample.length}` : '暂无同日样本';
    }
    const {totals, bySymbol} = markedPortfolio(portfolio?.positions ?? [], quotes);
    for (const [currency, refs] of portfolioNodes) {
      const marked = totals.get(currency);
      refs.value.textContent = marked && marked.coverage !== marked.count ? '—' : number((refs.wallet.cash + (marked?.value ?? 0)) / 100);
      refs.performance.textContent = marked && marked.coverage === marked.count ? `浮动盈亏 ${signedMoney(marked.unrealized)}` : '';
      refs.performance.dataset.sign = sign(marked?.unrealized);
      refs.coverage.textContent = marked ? [`已估值 ${marked.coverage}/${marked.count} 只`,
        marked.date && marked.dailyCoverage === marked.count ? `${marked.date.slice(5)} 变动 ${signedMoney(marked.daily)}` : '',
      ].filter(Boolean).join(' · ') : '暂无持仓';
    }
    for (const [symbol, refs] of positionNodes) {
      const mark = bySymbol.get(symbol);
      refs.value.textContent = number(mark.value == null ? null : mark.value / 100);
      setSigned(refs.gain, mark.unrealized, signedMoney);
    }
  }

  function refresh() {
    if (indexMarket !== selectedMarket) {
      indexMarket = selectedMarket;
      renderIndices();
      syncIndexControls();
      renderPositions();
    }
    $('overview-sectors').closest('section').hidden = indexMarket !== 'CN';
    const owner = account();
    $('overview-account').textContent = `${owner.name} · ${marketRows(owner.stocks).length} 只本市场自选`;
    const runs = researchRuns(workspace.threads, owner.id, workspace.reportFiles).filter(({turn}) => runSymbols(turn).some(inMarket)).slice(0, 4);
    $('overview-reports').replaceChildren(runs.length ? reportsList(el, button, runs, openReport) : el('p', 'market-empty', '当前市场暂无关联研究。'));
    update();
  }

  function setPortfolio(owner, snapshot) {
    if (owner !== account().id || (owner === portfolioOwner && portfolio === snapshot)) return;
    portfolioOwner = owner;
    portfolio = snapshot;
    renderPositions();
    update();
  }

  return {refresh, update, setPortfolio, symbols: () => [...indexNodes.keys(),
    ...marketRows(Object.values(catalog).flat()).map(({symbol}) => symbol)]};
}

export function createStockDetail({workspace, account, quotes, catalog, preferredName, el, button, renderIcons,
  openReport, addWatch, openMind, openResearch, openChanResearch, openTrade, paperPosition}) {
  const history = $('detail-history');
  let windowRows = [];
  const company = createCompanyTabs({el, button, table, load: fetchMarket, onDisclosures: showDisclosures});
  const chart = createMarketChart($('detail-canvas'), $('detail-point'), $('detail-chart-readout'), (rows) => {
    windowRows = rows;
    company.setMarketWindow(rows[0].time.slice(0, 10), rows.at(-1).time.slice(0, 10));
    $('detail-history-caption').textContent = `当前窗口 · 最近 ${Math.min(rows.length, 30)} 条`;
    if (history.open) renderHistory();
  }, openChanResearch);
  let symbol, period = 'day', chartLoad, disclosureLoad, books, metricNodes = new Map();
  const metricSets = [
    ['detail-snapshot', [['开盘','open',price], ['最高','high',price], ['最低','low',price], ['昨收','previous_close',price],
      ['成交量','volume',quantity], ['成交额','turnover_amount',quantity]]],
    ['detail-quote-stats', [['换手率','turnover_pct',percent], ['振幅','amplitude_pct',percent], ['量比','relative_volume',number],
      ['涨停价','limit_up',price], ['跌停价','limit_down',price]]],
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
    $('detail-as-of').textContent = quote ? `${marketStamp(quote)} 当地时间 · ${quote.source === 'yahoo' ? 'Yahoo Finance' : '腾讯财经'}${quote.stale ? ' · 最新可用快照' : ''}`
      : workspace.sources.quotes ? '等待报价' : '报价通道已关闭';
    for (const [key, {value, format}] of metricNodes) {
      const item = quote?.[key];
      value.textContent = format(item) + (item != null && quote.currency && ['turnover_amount','market_cap','float_cap'].includes(key) ? ' ' + quote.currency : '');
    }
    for (const [index, levels] of (books ?? []).entries()) {
      const bid = quote?.bid?.[index], ask = quote?.ask?.[index];
      for (const [cell, text] of [[levels[0], price(bid?.price)], [levels[1], quantity(bid?.size)],
        [levels[2], price(ask?.price)], [levels[3], quantity(ask?.size)]]) cell.textContent = text;
    }
    const watched = account().stocks.some((item) => item.symbol === symbol);
    $('detail-watch').disabled = watched;
    $('detail-watch').querySelector('span').textContent = watched ? '已在自选' : '加入自选';
    const held = isIndex ? null : paperPosition(symbol);
    const caption = held ? `模拟持仓 ${quantity(held.quantity)} 股` : '当前账户暂无模拟持仓';
    if ($('detail-paper-position').textContent !== caption) $('detail-paper-position').textContent = caption;
  }

  function renderHistory() {
    const isLine = period === 'line';
    const grid = table(el, '窗口内行情数据', isLine ? ['时间', '价格', '成交量'] : ['日期', '开盘', '最高', '最低', '收盘', '成交量']);
    for (const row of windowRows.slice(-30).reverse()) {
      const entry = el('tr'), day = el('th', '', row.time.slice(0, 16).replace('T', ' '));
      day.scope = 'row';
      const values = isLine ? [price(row.close), quantity(row.volume)]
        : [price(row.open), price(row.high), price(row.low), price(row.close), quantity(row.volume)];
      entry.append(day, ...values.map((value) => el('td', 'market-number', value)));
      grid.body.append(entry);
    }
    $('detail-history-table').replaceChildren(grid.scroll);
  }

  function loadChart() {
    chartLoad?.abort();
    const controller = new AbortController(); chartLoad = controller;
    const intraday = period === 'line' || /^m\d/.test(period);
    const channel = intraday ? 'intraday' : 'daily';
    $('detail-adjust').disabled = intraday || regional(symbol);
    $('detail-adjust').closest('label').hidden = regional(symbol);
    $('detail-history').hidden = $('detail-chart-source').hidden = true;
    chart.update(null);
    windowRows = [];
    const status = $('detail-chart-status');
    if (!workspace.sources[channel]) {
      company.setMarketWindow();
      status.textContent = '行情通道已关闭，可在设置中启用。';
      return;
    }
    status.textContent = '正在读取行情…';
    fetchMarket('series', {symbol, period, adjustment: regional(symbol) ? 'raw' : $('detail-adjust').value}, controller.signal).then((result) => {
      if (chartLoad !== controller) return;
      chart.update({...result, account: account().id});
      if (!result.rows.length) {
        company.setMarketWindow();
        status.textContent = '行情源未提供此周期的数据。';
        return;
      }
      const last = result.rows.at(-1).time.slice(0, 16).replace('T',' ');
      const basis = result.adjustment === 'qfq' ? '前复权' : '不复权';
      status.textContent = `${result.rows.length} ${period === 'line' ? '个分时点' : '根 K 线'} · 截至 ${last} · ${basis}`
        + (period === 'week' || period === 'month' ? ' · 按已有日线合成' : '');
      const source = $('detail-chart-source');
      if (result.source) source.href = result.source;
      source.hidden = !result.source;
      $('detail-history').hidden = false;
    }).catch((error) => {
      if (chartLoad !== controller || controller.signal.aborted) return;
      status.textContent = error.message;
      company.setMarketWindow();
    });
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
    if (changed) period = 'day';
    const isIndex = indexNames.has(symbol);
    $('detail-actions').hidden = $('detail-reports-section').hidden = $('detail-trade').hidden = isIndex;
    resetDisclosures();
    company.show(symbol, isIndex);
    book();
    update();
    const buttons = Object.entries(periods).filter(([name]) => regional(symbol) ? ['day', 'week', 'month'].includes(name)
      : !/^m\d/.test(name) || mainland(symbol)).map(([key, title]) => {
      const control = button(title, 'button', null, () => {
        period = key;
        for (const item of $('detail-periods').children) item.setAttribute('aria-pressed', String(item === control));
        loadChart();
      });
      control.setAttribute('aria-pressed', String(period === key));
      return control;
    });
    $('detail-periods').replaceChildren(...buttons);
    const runs = relatedStockReports(workspace, account(), catalog, symbol).slice(0, 6);
    $('detail-reports').replaceChildren(runs.length ? reportsList(el, button, runs, openReport) : el('p', 'market-empty', '当前账户暂无这只证券的研究报告。'));
    loadChart();
    renderIcons();
  }

  $('detail-adjust').addEventListener('change', loadChart);
  history.addEventListener('toggle', () => { if (history.open && windowRows.length) renderHistory(); });
  $('detail-watch').addEventListener('click', () => { if (symbol && addWatch(symbol)) update(); });
  $('detail-mind').addEventListener('click', () => openMind(symbol));
  $('detail-research').addEventListener('click', () => openResearch(symbol));
  $('detail-paper-buy').addEventListener('click', () => openTrade(symbol, 'buy'));
  $('detail-paper-sell').addEventListener('click', () => openTrade(symbol, 'sell'));
  return {show, update, current: () => symbol, leave() { chartLoad?.abort(); disclosureLoad?.abort(); company.leave(); }};
}
