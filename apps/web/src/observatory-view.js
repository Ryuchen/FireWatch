// Multi-asset observatory workspace: asset-class segments, true market breadth,
// watchlist grouped tables, board strength ranking with drill-down, ETF/futures/
// crypto/commodity lists and the asset detail drawer. Reuses the existing
// market-table styling and the navigation stock-detail drill-down.
import {$, el, button} from './dom.js';
import {price, percent, quantity} from './market-state.js';
import {displayTicker} from './state.js';
import {researchHeaders} from './identity.js';
import {
  ASSET_CLASSES, upperCode, groupWatchByIndustry, groupWatchBySector, sortRows, sortBoards,
  formatFuturesChange, formatCryptoPrice, formatCommodityPrice, sourcesComparisonRows,
  linkageSpreadText, breadthRatio, assetListColumns, degradedText,
} from './multi-asset-view.js';

const STOCK_PANEL_IDS = Object.freeze(['observatory-breadth', 'observatory-watch-groups', 'observatory-boards', 'observatory-members']);

const pageSize = 50;

async function request(path, {params, body, signal} = {}) {
  const timeout = AbortSignal.timeout(12000);
  const response = await fetch('/api/market/' + path + (params ? '?' + new URLSearchParams(params) : ''), {
    method: body ? 'POST' : 'GET',
    headers: {...researchHeaders(), ...(body ? {'Content-Type': 'application/json'} : {})},
    body: body ? JSON.stringify(body) : undefined,
    signal: signal ? AbortSignal.any([signal, timeout]) : timeout,
  });
  const data = await response.json().catch(() => null);
  if (!response.ok) throw new Error(data?.detail?.message || data?.detail || '市场观测数据暂不可用，请稍后重试。');
  return data;
}

function signedCell(value, format = percent) {
  const cell = el('span', 'market-number stock-change-badge', format(value));
  cell.dataset.sign = value > 0 ? 'up' : value < 0 ? 'down' : '';
  return cell;
}

function numberCell(value, format = quantity) {
  const cell = el('span', 'market-number', format(value));
  if (!Number.isFinite(value)) cell.classList.add('market-placeholder');
  return cell;
}

function tableShell(name, columns) {
  const scroll = el('div', 'market-table-scroll observatory-table-scroll');
  scroll.setAttribute('role', 'region');
  scroll.setAttribute('aria-label', name);
  scroll.tabIndex = 0;
  const table = el('table', 'market-table observatory-table');
  const head = el('thead'), heading = el('tr'), body = el('tbody');
  for (const column of columns) {
    const cell = el('th', '', column.label);
    cell.scope = 'col';
    if (column.sortable) {
      cell.dataset.sortKey = column.key;
      cell.tabIndex = 0;
      cell.setAttribute('aria-sort', 'none');
    }
    heading.append(cell);
  }
  head.append(heading);
  table.append(el('caption', 'sr-only', name), head, body);
  scroll.append(table);
  return {scroll, table, body, heading};
}

export function createObservatory({account, preferredName, openStock}) {
  let assetClass = 'stocks';
  let boardKind = 'industry';
  let boardSort = {key: 'change_pct', direction: 'desc'};
  let watchMode = 'industry';
  let assetOffset = 0;
  let assetCategory = 'all';
  let futuresScope = 'main';
  let overviewData = null, enrichData = null, boardRows = [], memberData = null;
  let overviewLoad, enrichLoad, boardLoad, memberLoad, assetLoad, detailLoad;
  let overviewLoadedAt = 0, enrichSignature = '';
  const watchCells = new Map();

  function showError(target, message, retry) {
    target.replaceChildren();
    const banner = el('div', 'observatory-error');
    banner.setAttribute('role', 'alert');
    banner.append(el('p', '', message), button('重试', 'button', null, retry));
    target.append(banner);
  }

  function syncAssetSegments() {
    const isStocks = assetClass === 'stocks';
    for (const control of $('asset-class-segments').children) {
      control.setAttribute('aria-pressed', String(control.dataset.asset === assetClass));
    }
    $('workspace-market').hidden = !isStocks;
    $('overview-observation').hidden = !isStocks;
    for (const id of STOCK_PANEL_IDS) {
      $(id).hidden = !isStocks;
    }
    for (const item of ASSET_CLASSES) {
      if (item.id === 'stocks') continue;
      $('asset-list-' + item.id).hidden = item.id !== assetClass;
    }
  }

  async function loadOverview() {
    overviewLoad?.abort();
    const controller = overviewLoad = new AbortController();
    const target = $('observatory-breadth-body');
    target.replaceChildren(el('p', 'market-empty', '正在读取全市场宽度…'));
    try {
      const data = await request('observatory/overview', {params: {market: 'CN'}, signal: controller.signal});
      if (controller.signal.aborted) return;
      overviewData = data;
      overviewLoadedAt = Date.now();
      renderBreadth();
      renderBoards();
    } catch (error) {
      if (error?.name === 'AbortError') return;
      showError(target, error.message, loadOverview);
    }
  }

  function renderBreadth() {
    const target = $('observatory-breadth-body');
    const breadth = overviewData?.breadth;
    if (!breadth) {
      target.replaceChildren(el('p', 'market-empty', overviewData?.warnings?.join('；') || '全市场宽度暂未取得。'));
      return;
    }
    const ratio = breadthRatio(breadth);
    const bar = el('div', 'observatory-breadth-bar');
    bar.setAttribute('aria-hidden', 'true');
    for (const [key, value] of [['up', ratio.up], ['flat', ratio.flat], ['down', ratio.down]]) {
      const segment = el('span');
      segment.dataset.sign = key;
      segment.style.flexGrow = String(Math.max(value, 0.001));
      bar.append(segment);
    }
    const stats = el('dl', 'observatory-breadth-stats');
    const fields = [
      ['上涨家数', breadth.up], ['平盘家数', breadth.flat], ['下跌家数', breadth.down],
      ['涨停', breadth.limit_up], ['跌停', breadth.limit_down],
      ['中位数涨跌幅', breadth.median_pct == null ? '—' : percent(breadth.median_pct)],
      ['成交额', quantity(breadth.turnover_amount)],
      ['样本总数', breadth.total],
    ];
    for (const [label, value] of fields) {
      const entry = el('div');
      entry.append(el('dt', '', label), el('dd', 'market-number', typeof value === 'number' ? value.toLocaleString('zh-CN') : value));
      stats.append(entry);
    }
    const buckets = el('ul', 'observatory-breadth-buckets');
    for (const bucket of breadth.buckets ?? []) {
      const item = el('li');
      item.append(el('span', '', bucket.label), el('strong', 'market-number', bucket.count.toLocaleString('zh-CN')));
      buckets.append(item);
    }
    const meta = el('p', 'market-caption');
    meta.textContent = `数据时点 ${overviewData.as_of?.slice(0, 16).replace('T', ' ')} UTC · 来源 ${overviewData.source === 'MarketDataFacade' ? '多源聚合' : overviewData.source}`
      + (overviewData.stale ? ' · 展示上一次成功快照' : '');
    const warnings = el('p', 'observatory-warning');
    warnings.textContent = overviewData.warnings?.length ? '注意：' + overviewData.warnings.join('；') : '';
    target.replaceChildren(bar, stats, buckets, meta, warnings);
  }

  async function loadWatchGroups() {
    enrichLoad?.abort();
    const controller = enrichLoad = new AbortController();
    const target = $('observatory-watch-groups-body');
    const stocks = account()?.stocks ?? [];
    if (!stocks.length) {
      target.replaceChildren(el('p', 'market-empty', '当前账户暂无自选股，可在「股票池」中添加。'));
      return;
    }
    target.replaceChildren(el('p', 'market-empty', '正在补全自选行情…'));
    try {
      const data = await request('observatory/watchlist-enrich', {body: {symbols: stocks.map(({symbol}) => symbol)}, signal: controller.signal});
      if (controller.signal.aborted) return;
      enrichData = data;
      enrichSignature = (account()?.stocks ?? []).map(({symbol}) => symbol).join(',');
      renderWatchGroups();
    } catch (error) {
      if (error?.name === 'AbortError') return;
      showError(target, error.message, loadWatchGroups);
    }
  }

  function renderWatchGroups() {
    const target = $('observatory-watch-groups-body');
    const stocks = (account()?.stocks ?? []).map((stock) => ({...stock, quote: enrichData?.quotes?.[stock.symbol]}));
    const groups = watchMode === 'industry'
      ? groupWatchByIndustry(stocks, enrichData?.industries)
      : groupWatchBySector(stocks);
    watchCells.clear();
    const container = el('div', 'observatory-watch-groups');
    for (const group of groups) {
      const section = el('section', 'observatory-watch-group');
      const head = el('div', 'observatory-watch-group-head');
      const average = group.average == null ? '暂无同日报价' : `组内平均 ${percent(group.average)}`;
      head.append(el('h3', '', `${group.name} · ${group.stocks.length} 只`), el('span', 'market-caption', average));
      const grid = tableShell(group.name + ' 自选行情', [
        {key: 'name', label: '证券'}, {key: 'symbol', label: '代码'}, {key: 'price', label: '最新价'},
        {key: 'change_pct', label: '涨跌幅'}, {key: 'turnover_pct', label: '换手率'}, {key: 'turnover_amount', label: '成交额'},
      ]);
      for (const stock of group.stocks) {
        const row = el('tr');
        row.tabIndex = 0;
        const nameCell = el('th');
        nameCell.scope = 'row';
        const link = button(preferredName(stock.symbol), 'observatory-stock-link', null, () => openStock(stock.symbol));
        nameCell.append(link);
        const code = el('td', 'market-number', upperCode(stock.symbol));
        const priceCell = el('td', 'market-number', price(stock.quote?.price));
        const changeCell = el('td');
        changeCell.append(signedCell(stock.quote?.change_pct));
        const turnoverCell = el('td', 'market-number', stock.quote?.turnover_pct == null ? '—' : stock.quote.turnover_pct.toFixed(2) + '%');
        const amountCell = el('td', 'market-number', quantity(stock.quote?.turnover_amount));
        row.append(nameCell, code, priceCell, changeCell, turnoverCell, amountCell);
        row.addEventListener('click', () => openStock(stock.symbol));
        row.addEventListener('keydown', (event) => { if (event.key === 'Enter') openStock(stock.symbol); });
        grid.body.append(row);
        watchCells.set(stock.symbol, {priceCell, changeCell, turnoverCell, amountCell});
      }
      section.append(head, grid.scroll);
      container.append(section);
    }
    target.replaceChildren(container);
  }

  function updateWatchQuotes() {
    if (!enrichData || assetClass !== 'stocks') return;
    for (const [symbol, cells] of watchCells) {
      const quote = enrichData.quotes[symbol];
      cells.priceCell.textContent = price(quote?.price);
      cells.changeCell.replaceChildren(signedCell(quote?.change_pct));
      cells.turnoverCell.textContent = quote?.turnover_pct == null ? '—' : quote.turnover_pct.toFixed(2) + '%';
      cells.amountCell.textContent = quantity(quote?.turnover_amount);
    }
  }

  function renderBoards() {
    const target = $('observatory-boards-body');
    const rows = boardKind === 'industry' ? overviewData?.industries ?? [] : overviewData?.concepts ?? [];
    if (!rows.length) {
      target.replaceChildren(el('p', 'market-empty', overviewData?.warnings?.join('；') || '板块排行暂未取得。'));
      return;
    }
    const sorted = sortBoards(rows, boardSort.key, boardSort.direction);
    const grid = tableShell(boardKind === 'industry' ? '行业板块强弱排行' : '概念板块强弱排行', [
      {key: 'name', label: '板块', sortable: true},
      {key: 'change_pct', label: '涨跌幅', sortable: true},
      {key: 'up_count', label: '上涨/总数', sortable: true},
      {key: 'turnover_amount', label: '成交额', sortable: true},
      {key: 'main_inflow', label: '主力净流入', sortable: true},
      {key: 'lead', label: '领涨股'},
    ]);
    for (const board of sorted) {
      const row = el('tr');
      row.tabIndex = 0;
      const nameCell = el('th');
      nameCell.scope = 'row';
      nameCell.textContent = board.name;
      const changeCell = el('td');
      changeCell.append(signedCell(board.change_pct));
      const coverage = el('td', 'market-number', board.up_count == null || board.member_count == null
        ? '—' : `${board.up_count}/${board.member_count}`);
      const turnover = el('td', 'market-number', quantity(board.turnover_amount));
      const inflow = el('td', 'market-number', quantity(board.main_inflow));
      const lead = el('td');
      if (board.lead) {
        lead.append(button(`${board.lead.name} ${percent(board.lead.change_pct)}`, 'observatory-stock-link', null,
          () => openStock(board.lead.symbol)));
      } else {
        lead.textContent = '—';
      }
      row.append(nameCell, changeCell, coverage, turnover, inflow, lead);
      row.addEventListener('click', () => loadBoardMembers(board));
      row.addEventListener('keydown', (event) => { if (event.key === 'Enter') loadBoardMembers(board); });
      grid.body.append(row);
    }
    for (const cell of grid.heading.children) {
      const key = cell.dataset.sortKey;
      if (!key) continue;
      cell.setAttribute('aria-sort', boardSort.key === key ? (boardSort.direction === 'asc' ? 'ascending' : 'descending') : 'none');
      cell.onclick = () => {
        boardSort = boardSort.key !== key ? {key, direction: 'desc'}
          : boardSort.direction === 'desc' ? {key, direction: 'asc'} : {key: 'change_pct', direction: 'desc'};
        renderBoards();
      };
    }
    target.replaceChildren(grid.scroll);
  }

  async function loadBoardMembers(board) {
    memberLoad?.abort();
    const controller = memberLoad = new AbortController();
    const target = $('observatory-members-body');
    target.replaceChildren(el('p', 'market-empty', `正在读取「${board.name}」成分股行情…`));
    try {
      const data = await request('observatory/board-members', {params: {board: board.canonical_board_id || board.board_id, offset: 0, limit: 100}, signal: controller.signal});
      if (controller.signal.aborted) return;
      memberData = data;
      renderMembers(board);
    } catch (error) {
      if (error?.name === 'AbortError') return;
      showError(target, error.message, () => loadBoardMembers(board));
    }
  }

  function renderMembers(board) {
    const target = $('observatory-members-body');
    const rows = memberData?.rows ?? [];
    if (!rows.length) {
      target.replaceChildren(el('p', 'market-empty', `「${board.name}」暂无成分股行情。`));
      return;
    }
    const grid = tableShell(`${board.name} 成分股`, [
      {key: 'name', label: '证券'}, {key: 'symbol', label: '代码'}, {key: 'price', label: '最新价'},
      {key: 'change_pct', label: '涨跌幅'}, {key: 'turnover_amount', label: '成交额'}, {key: 'turnover_pct', label: '换手率'},
      {key: 'pe', label: '市盈率'},
    ]);
    for (const row of rows) {
      const tr = el('tr');
      tr.tabIndex = 0;
      const nameCell = el('th');
      nameCell.scope = 'row';
      nameCell.append(button(row.name, 'observatory-stock-link', null, () => openStock(row.symbol)));
      const code = el('td', 'market-number', upperCode(row.symbol));
      const priceCell = el('td', 'market-number', price(row.price));
      const changeCell = el('td');
      changeCell.append(signedCell(row.change_pct));
      const turnover = el('td', 'market-number', quantity(row.turnover_amount));
      const turnoverPct = el('td', 'market-number', row.turnover_pct == null ? '—' : row.turnover_pct.toFixed(2) + '%');
      const pe = el('td', 'market-number', row.pe == null ? '—' : row.pe.toFixed(2));
      tr.append(nameCell, code, priceCell, changeCell, turnover, turnoverPct, pe);
      tr.addEventListener('click', () => openStock(row.symbol));
      tr.addEventListener('keydown', (event) => { if (event.key === 'Enter') openStock(row.symbol); });
      grid.body.append(tr);
    }
    const meta = el('p', 'market-caption');
    meta.textContent = `共 ${memberData.total} 只成分股，本页展示 ${rows.length} 只`
      + (memberData.missing_quotes ? ` · ${memberData.missing_quotes} 只暂无报价` : '')
      + (memberData.partial ? ' · 部分行情降级' : '');
    target.replaceChildren(grid.scroll, meta);
  }

  async function loadAssetList() {
    assetLoad?.abort();
    const controller = assetLoad = new AbortController();
    const cls = assetClass;
    const category = cls === 'futures' ? futuresScope : assetCategory;
    const offset = assetOffset;
    const target = $('asset-list-' + cls + '-body');
    target.replaceChildren(el('p', 'market-empty', '正在读取资产列表…'));
    try {
      const data = await request('assets/list', {params: {
        asset_class: cls, category, sort: 'change_pct', direction: 'desc',
        offset, limit: pageSize,
      }, signal: controller.signal});
      if (controller.signal.aborted || cls !== assetClass) return;
      renderAssetList(data, cls);
    } catch (error) {
      if (error?.name === 'AbortError') return;
      showError(target, error.message, loadAssetList);
    }
  }

  function renderAssetList(data, cls = assetClass) {
    const target = $('asset-list-' + cls + '-body');
    const rows = data.rows ?? [];
    if (!rows.length) {
      target.replaceChildren(el('p', 'market-empty', '当前筛选条件下暂无资产。'));
      return;
    }
    const columns = assetListColumns(cls);
    const grid = tableShell(cls + ' 资产列表', columns.map(({key, label}) => ({key, label})));
    for (const row of rows) {
      const tr = el('tr');
      tr.tabIndex = 0;
      const nameCell = el('th');
      nameCell.scope = 'row';
      nameCell.append(button(row.name || row.symbol, 'observatory-stock-link', null, () => openAssetDetail(row.symbol, cls)));
      const cells = columns.slice(1).map(({key}) => {
        const cell = el('td', 'market-number');
        if (key === 'change_pct') cell.append(signedCell(row[key]));
        else if (key === 'symbol') cell.textContent = upperCode(row[key]);
        else if (key === 'price') cell.textContent = cls === 'crypto' ? formatCryptoPrice(row)
          : cls === 'commodity' ? formatCommodityPrice(row) : price(row[key]);
        else if (key === 'volume' || key === 'open_interest') cell.textContent = Number.isFinite(row[key]) ? Math.round(row[key]).toLocaleString('zh-CN') : '—';
        else if (key === 'turnover_amount' || key === 'main_inflow') cell.textContent = quantity(row[key]);
        else if (key === 'turnover_pct') cell.textContent = Number.isFinite(row[key]) ? row[key].toFixed(2) + '%' : '—';
        else if (key === 'high' || key === 'low' || key === 'previous_close') {
          cell.textContent = Number.isFinite(row[key]) ? row[key].toLocaleString('zh-CN', {maximumFractionDigits: cls === 'crypto' ? 4 : 2}) : '—';
        } else cell.textContent = row[key] == null || row[key] === '' ? '—' : String(row[key]);
        return cell;
      });
      tr.append(nameCell, ...cells);
      tr.addEventListener('click', () => openAssetDetail(row.symbol, cls));
      tr.addEventListener('keydown', (event) => { if (event.key === 'Enter') openAssetDetail(row.symbol, cls); });
      grid.body.append(tr);
    }
    const meta = el('p', 'market-caption');
    meta.textContent = `共 ${data.total ?? rows.length} 条 · 本页 ${rows.length} 条 · 数据时点 ${data.as_of?.slice(0, 16).replace('T', ' ')} UTC`
      + (data.partial ? ' · 部分数据降级' : '');
    target.replaceChildren();
    target.append(grid.scroll, meta);
    if (data.note || data.degraded?.length) {
      const note = el('p', data.note ? 'market-caption' : 'observatory-warning');
      note.textContent = [data.note, data.degraded?.length ? '降级源：' + degradedText(data.degraded) : ''].filter(Boolean).join('；');
      target.append(note);
    }
    const pager = el('div', 'observatory-pager');
    const prev = button('上一页', 'button', null, () => { assetOffset = Math.max(0, assetOffset - pageSize); loadAssetList(); });
    const next = button('下一页', 'button', null, () => { assetOffset += pageSize; loadAssetList(); });
    prev.disabled = assetOffset === 0;
    next.disabled = assetOffset + pageSize >= (data.total ?? 0);
    pager.append(prev, next);
    target.append(pager);
  }

  async function openAssetDetail(symbol, assetClass) {
    detailLoad?.abort();
    const controller = detailLoad = new AbortController();
    const dialog = $('asset-detail-dialog');
    const body = $('asset-detail-body');
    body.replaceChildren(el('p', 'market-empty', '正在读取资产详情…'));
    if (!dialog.open) dialog.showModal();
    try {
      const detail = await request('assets/detail', {params: {symbol, asset_class: assetClass}, signal: controller.signal});
      if (controller.signal.aborted || !dialog.open) return;
      renderAssetDetail(detail);
    } catch (error) {
      if (error?.name === 'AbortError') return;
      body.replaceChildren(el('p', 'observatory-error-text', error.message));
    }
  }

  function renderSparkline(bars) {
    const closes = bars.map(({close}) => close).filter(Number.isFinite);
    if (closes.length < 2) return el('p', 'market-empty', 'K 线数据不足，无法绘制走势。');
    const min = Math.min(...closes), max = Math.max(...closes);
    const span = max - min || 1;
    const points = closes.map((value, index) =>
      `${(index / (closes.length - 1) * 100).toFixed(1)},${(100 - (value - min) / span * 100).toFixed(1)}`).join(' ');
    const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
    svg.setAttribute('viewBox', '0 0 100 100');
    svg.setAttribute('preserveAspectRatio', 'none');
    svg.classList.add('observatory-sparkline');
    svg.setAttribute('role', 'img');
    svg.setAttribute('aria-label', '收盘价走势');
    const line = document.createElementNS('http://www.w3.org/2000/svg', 'polyline');
    line.setAttribute('points', points);
    line.setAttribute('fill', 'none');
    line.setAttribute('stroke', 'var(--accent)');
    line.setAttribute('stroke-width', '1.5');
    svg.append(line);
    return svg;
  }

  function renderAssetDetail(detail) {
    const body = $('asset-detail-body');
    body.replaceChildren();
    const quote = detail.quote ?? {};
    const head = el('div', 'observatory-detail-head');
    const classLabel = ASSET_CLASSES.find((item) => item.id === detail.asset_class)?.label || detail.asset_class;
    const unitText = detail.asset_class === 'crypto'
      ? `计价 ${quote.quote_currency || detail.currency || 'USDT'}`
      : (detail.unit_label ? `${detail.currency || ''} ${detail.unit_label}`.trim() : (detail.currency || ''));
    head.append(el('h3', '', detail.name), el('p', 'market-caption',
      `${upperCode(detail.symbol)} · ${classLabel}${unitText ? ' · ' + unitText : ''}`));
    const metrics = el('dl', 'observatory-detail-metrics');
    const fields = [
      ['最新价', price(quote.price)], ['涨跌幅', percent(quote.change_pct)],
      ['成交额', quantity(quote.turnover_amount)], ['换手率', quote.turnover_pct == null ? '—' : quote.turnover_pct.toFixed(2) + '%'],
    ];
    if (detail.asset_class === 'futures') {
      fields.push(['持仓量', quote.open_interest == null ? '—' : quote.open_interest.toLocaleString('zh-CN')],
        ['昨结算', price(quote.prev_settle)]);
    }
    for (const [label, value] of fields) {
      const entry = el('div');
      entry.append(el('dt', '', label), el('dd', 'market-number', value));
      metrics.append(entry);
    }
    body.append(head, metrics);
    if (detail.bars?.length) {
      body.append(el('h4', '', '收盘价走势'), renderSparkline(detail.bars));
    } else {
      body.append(el('p', 'observatory-error-text', detail.bars_meta?.error ? `K 线暂不可用：${detail.bars_meta.error}` : '暂无 K 线数据。'));
    }
    if (detail.asset_class === 'futures' && detail.contract) {
      const contract = el('p', 'market-caption');
      contract.textContent = `合约 ${detail.contract.instrument} · ${detail.contract.exchange || '—'} · 涨跌幅口径：较昨结算`;
      body.append(contract);
      for (const related of detail.related ?? []) {
        body.append(button(`相关标的 · ${related.label}`, 'button', null, () => {
          if (related.asset_class === 'stocks' || related.asset_class === 'index') openStock(related.symbol);
          else openAssetDetail(related.symbol, related.asset_class);
        }));
      }
    }
    if (detail.asset_class === 'crypto' && detail.sources_comparison?.length) {
      const grid = tableShell('多源报价对照', [{key: 'name', label: '数据源'}, {key: 'price', label: '价格'},
        {key: 'deviation', label: '偏离中位数'}, {key: 'reason', label: '状态'}]);
      for (const source of sourcesComparisonRows(detail)) {
        const row = el('tr');
        const nameCell = el('th');
        nameCell.scope = 'row';
        nameCell.textContent = source.name;
        const priceCell = el('td', 'market-number', source.price);
        const deviation = el('td', 'market-number', source.deviation);
        const status = el('td');
        status.textContent = source.available ? '正常' : source.reason;
        if (!source.available) status.classList.add('observatory-muted');
        row.append(nameCell, priceCell, deviation, status);
        grid.body.append(row);
      }
      body.append(el('h4', '', '多源报价对照'), grid.scroll);
    }
    if (detail.asset_class === 'commodity' && detail.linkage?.length) {
      const grid = tableShell('内外盘联动', [{key: 'label', label: '市场'}, {key: 'price', label: '最新价'},
        {key: 'change_pct', label: '涨跌幅'}, {key: 'unit_label', label: '单位'}]);
      for (const leg of detail.linkage) {
        const row = el('tr');
        const nameCell = el('th');
        nameCell.scope = 'row';
        nameCell.textContent = leg.label;
        const priceCell = el('td', 'market-number', leg.available ? price(leg.price) : '不可用');
        const changeCell = el('td');
        changeCell.append(signedCell(leg.change_pct));
        const unit = el('td', '', leg.unit_label || (leg.currency === 'CNY' ? '元' : leg.currency) || '—');
        row.append(nameCell, priceCell, changeCell, unit);
        grid.body.append(row);
      }
      body.append(el('h4', '', '内外盘联动'), grid.scroll,
        el('p', 'market-caption', linkageSpreadText(detail)),
        el('p', 'market-caption', detail.link_note ?? ''));
    }
    if (detail.partial || detail.degraded?.length) {
      body.append(el('p', 'observatory-warning', '部分数据源降级：' + (degradedText(detail.degraded) || '详情不完整')));
    }
  }

  function refresh() {
    syncAssetSegments();
    const signature = (account()?.stocks ?? []).map(({symbol}) => symbol).join(',');
    if (!overviewData || Date.now() - overviewLoadedAt > 30000) loadOverview();
    if (!enrichData || signature !== enrichSignature) loadWatchGroups();
    if (assetClass !== 'stocks') loadAssetList();
  }

  function updateQuotes() {
    updateWatchQuotes();
  }

  $('asset-class-segments').addEventListener('click', (event) => {
    const control = event.target.closest('button[data-asset]');
    if (!control || control.dataset.asset === assetClass) return;
    assetClass = control.dataset.asset;
    assetOffset = 0;
    assetCategory = 'all';
    syncAssetSegments();
    if (assetClass === 'stocks') {
      loadOverview();
      loadWatchGroups();
    } else {
      loadAssetList();
    }
  });

  $('observatory-board-kind').addEventListener('change', (event) => {
    boardKind = event.target.value;
    renderBoards();
  });

  $('observatory-watch-mode').addEventListener('change', (event) => {
    watchMode = event.target.value;
    renderWatchGroups();
  });

  $('asset-etf-category').addEventListener('change', (event) => {
    assetCategory = event.target.value;
    assetOffset = 0;
    loadAssetList();
  });

  $('asset-futures-scope').addEventListener('click', (event) => {
    const control = event.target.closest('button[data-scope]');
    if (!control) return;
    futuresScope = control.dataset.scope;
    for (const item of $('asset-futures-scope').children) {
      item.setAttribute('aria-pressed', String(item === control));
    }
    assetOffset = 0;
    loadAssetList();
  });

  $('asset-detail-close').addEventListener('click', () => $('asset-detail-dialog').close());

  return {refresh, updateQuotes};
}