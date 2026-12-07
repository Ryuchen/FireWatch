import {clientId} from './tracking.js';
import {displayTicker} from './state.js';
import {selectedMarket} from './market-scope.js';
import {replaceSelectOptions} from './select-control.js';
import {runTime} from './research-state.js';
import {compareSortValues, makeSortable, setSortHeaders, setSortValues} from './table-sort.js';
import {orderRiskDetail} from './order-risk.js';
import {bookEvidenceText, createOrderRegister} from './paper-orders.js';
import {createAccountControls} from './paper-account-controls.js';

const $ = id => document.getElementById(id);
const variants = {all: '原规则', top: '集中度限制'};
const money = new Intl.NumberFormat('zh-CN', {style: 'currency', currency: 'CNY'});
const chinaTime = new Intl.DateTimeFormat('zh-CN', {timeZone: 'Asia/Shanghai',
  month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23'});
const awaitingData = job => job?.status === 'checking' || job?.status === 'waiting';
const symbolColumn = {key: 'symbol', type: 'text', label: '标的'};
const ranking = {key: 'rank', type: 'number', first: 'asc'};
const membershipColumns = [
  {key: 'concept', type: 'text', label: '概念'}, {key: 'date', type: 'date', label: '归档时间（上海）'}, '本次成分',
];
const orderColumns = [
  symbolColumn, {key: 'side', type: 'text', label: '方向'}, {...ranking, label: '选股排名'},
  {key: 'reference', type: 'number', label: '参考昨收'}, '信号依据', '结果',
];
const skipColumns = [symbolColumn, {...ranking, label: '排名'}, '计划筛除原因'];
const exposureColumn = {key: 'approved', type: 'number', label: '风控核准'};
const previewColumns = [symbolColumn, {key: 'state', type: 'text', label: '预检结果'},
  {key: 'quantity', type: 'number', label: '预计股数'}, {key: 'price', type: 'number', label: '预计成交价'},
  {key: 'gross', type: 'number', label: '成交金额'}, {key: 'fee', type: 'number', label: '预计费用'}];
const issueFields = [
  {key: 'day', type: 'date', label: '交易日'}, symbolColumn, '原因', '计划',
];
const roundFields = [
  symbolColumn, {key: 'opened', type: 'date', label: '买入日'}, {key: 'state', type: 'text', label: '状态'},
  {key: 'quantity', type: 'number', label: '股数'}, {key: 'cost', type: 'number', label: '含费成本'},
  {key: 'value', type: 'number', label: '市值／卖出净额'}, {key: 'profit', type: 'number', label: '净盈亏'}, '关联记录',
];
const dailyFields = [
  {key: 'date', type: 'date', label: '交易日'}, {key: 'realized', type: 'number', label: '已实现'},
  {key: 'unrealized', type: 'number', label: '持仓浮盈亏'}, {key: 'pnl', type: 'number', label: '累计净盈亏'},
  {key: 'coverage', type: 'number', label: '持仓估值覆盖'},
];


function sortableRank(row) {
  const ranks = Object.values(row.group_ranks ?? {});
  return ranks.length ? Math.min(...ranks) : (row.pending_groups?.length ? null : row.rank);
}


async function request(account, path = '', body, query = {}) {
  const client = clientId(Boolean(body));
  if (!client) return [];
  const headers = {'X-FireWatch-Client': client};
  if (body) headers['Content-Type'] = 'application/json';
  const response = await fetch(`/api/paper/strategies${path}?${new URLSearchParams({account, ...query})}`, {
    method: body ? 'POST' : 'GET', headers, body: body && JSON.stringify(body), signal: AbortSignal.timeout(body ? 90000 : 15000),
  });
  const result = await response.json();
  if (!response.ok) {
    const error = new Error(typeof result.detail === 'string' ? result.detail : '模拟策略请求未完成。');
    error.status = response.status;
    throw error;
  }
  return result;
}

export function createPaperStrategy({account, el, openPaper, openSource, openStock, openFill, onFill}) {
  const panel = $('paper-strategy-panel');
  const strategySelect = $('paper-strategy-select');
  const planSelect = $('paper-strategy-plans');
  const matching = $('paper-strategy-matching');
  const cancelDialog = $('paper-order-cancel'), cancelForm = $('paper-order-cancel-form');
  const cancelSubmit = cancelForm.querySelector('[type=submit]');
  const prepare = $('paper-strategy-prepare');
  const preview = $('paper-strategy-preview');
  const execute = $('paper-strategy-execute');
  const reload = $('paper-strategy-refresh');
  const performance = $('paper-strategy-performance');
  const performanceOutput = $('paper-strategy-performance-output');
  const dialog = $('paper-strategy-deploy');
  const form = $('paper-strategy-deploy-form');
  const adopt = form.querySelector('button[type="submit"]');
  const tableSorts = {membership: {}, order: {}, preview: {}, skipped: {}, issues: {}, rounds: {}, daily: {}};
  let owner, deployment, cancellation, strategies = [], plans = [], revision = 0, pending, pollId, previewReport;
  let performanceRevision = 0;
  const activeStrategy = () => strategies.find(row => row.id === strategySelect.value);
  const activePlan = () => plans.find(row => row.id === planSelect.value);
  const orders = createOrderRegister({el, request, context: () => ({account: account()?.id,
    strategy: owner === account()?.id && selectedMarket === 'CN' ? activeStrategy()?.id : null}),
    showPlan: showLinkedPlan, openStock, openFill});
  const accountControls = createAccountControls({el, request,
    context: () => selectedMarket === 'CN' && owner === account()?.id && panel.open && activeStrategy() ? account() : null,
    changed: async () => {
      previewReport = null;
      if (!await loadPlans(planSelect.value)) await accountControls.refresh();
      loadPerformance();
    },
  });

  function announce(message, error = false) {
    const status = $('paper-strategy-status');
    status.textContent = message;
    status.hidden = !message;
    status.dataset.error = String(error);
  }

  function controls(busy) {
    const plan = activePlan();
    prepare.disabled = busy || awaitingData(pending);
    strategySelect.disabled = reload.disabled = planSelect.disabled = busy;
    preview.hidden = execute.hidden = Boolean(plan?.outcome || plan?.all_cancelled);
    preview.disabled = execute.disabled = busy || !plan?.can_execute || !plan.orders.length;
    matching.disabled = busy || !plan || Boolean(plan.outcome || plan.expired || plan.all_cancelled);
  }

  function tableGrid(columns, label) {
    const wrap = el('div', 'portfolio-table-wrap');
    const grid = el('table');
    grid.append(el('caption', 'sr-only', label));
    const head = grid.createTHead().insertRow();
    for (const column of columns) {
      const th = el('th', '', column.label ?? column);
      th.scope = 'col';
      head.append(th);
    }
    const body = grid.createTBody();
    wrap.append(grid);
    return {wrap, grid, head, body};
  }

  function appendRows(body, rows) {
    for (const {cells, values} of rows) {
      const tr = body.insertRow();
      if (values) setSortValues(tr, values);
      for (const cell of cells) {
        const td = tr.insertCell();
        if (cell instanceof Node) td.append(cell);
        else td.textContent = cell;
      }
    }
  }

  function table(columns, rows, label, state) {
    const {wrap, grid, body} = tableGrid(columns, label);
    appendRows(body, rows);
    makeSortable(grid, columns.map(column => typeof column === 'string' ? null : column), state);
    return wrap;
  }

  function linked(text, action) {
    const button = el('button', 'market-link', text);
    button.type = 'button';
    button.addEventListener('click', action);
    return button;
  }

  function performanceTable(title, columns, rows, renderRow, state, sortValue) {
    const section = el('details', 'portfolio-details');
    const {wrap, head, body} = tableGrid(columns, title);
    const more = linked('显示更多', showMore);
    section.append(el('summary', '', `${title}（${rows.length}）`), wrap, more);
    more.hidden = true;
    let visible = 0, ordered;
    const sortable = columns.map(column => typeof column === 'string' ? null : column);

    function showMore() {
      const page = ordered.slice(visible, visible + 30);
      appendRows(body, page.map(record => ({cells: renderRow(record)})));
      visible += page.length;
      more.hidden = visible >= ordered.length;
    }

    function showFirstPage() {
      const column = sortable.find(item => item?.key === state.key);
      ordered = column ? [...rows].sort((a, b) => compareSortValues(sortValue(a, column.key), sortValue(b, column.key),
        column.type, state.direction)) : rows;
      body.replaceChildren();
      visible = 0;
      showMore();
      setSortHeaders(head, sortable, state, next => {
        Object.assign(state, next);
        showFirstPage();
      });
    }

    section.addEventListener('toggle', () => { if (section.open && !visible) showFirstPage(); });
    return section;
  }

  async function showLinkedPlan(id) {
    await loadPlans(id);
    if (activePlan()?.id === id) {
      $('paper-strategy-plan-controls').scrollIntoView({block: 'center'});
      planSelect.focus({preventScroll: true});
    }
  }

  function renderPerformance(report) {
    const {counts, summary} = report;
    const yuan = value => value == null ? '—' : money.format(value / 100);
    const caption = el('p', 'market-caption', `截至 ${report.as_of} 收盘 · 成交 ${counts.filled} 笔 · 拦截 ${counts.blocked} 笔 · 撤单 ${counts.cancelled ?? 0} 笔 · 到期未确认 ${counts.unconfirmed} 笔 · 成交费用 ${yuan(counts.fees)}`);
    if (counts.partial || counts.unfilled) caption.append(' · 其中部分成交 ' + (counts.partial ?? 0) + ' 笔 · 即时未成交 ' + (counts.unfilled ?? 0) + ' 笔');
    performanceOutput.replaceChildren(caption);
    if (counts.awaiting_close) performanceOutput.append(el('p', 'market-caption', `本交易日已成交 ${counts.awaiting_close} 笔，收盘后计入绩效。`));
    if (!report.rounds.length && !report.issues.length) {
      performanceOutput.append(el('p', 'market-caption', '尚无已纳入收盘复盘的策略成交。'));
      return;
    }
    const metrics = el('dl', 'brief-metrics');
    for (const [label, value] of [['累计净盈亏', summary.pnl], ['已实现净盈亏', summary.realized],
      ['持仓浮盈亏', summary.unrealized], ['最大收盘回撤额', summary.drawdown]]) {
      const cell = el('div');
      cell.append(el('dt', '', label), el('dd', '', yuan(value)));
      metrics.append(cell);
    }
    const coverage = summary.open ? `持仓收盘估值 ${summary.marked}/${summary.open} 只` : '当前无策略持仓';
    performanceOutput.append(metrics, el('p', 'market-caption',
      `已平仓 ${summary.closed} 次 · ${coverage} · 可核对盈亏 ${summary.complete_days}/${report.daily.length} 个交易日`));
    if (!summary.intervened && !report.issues.length && summary.complete_days < report.daily.length) {
      performanceOutput.append(el('p', 'market-caption', '历史收盘估值有缺口，全期回撤待核对。'));
    }
    if (summary.intervened) performanceOutput.append(el('p', 'market-caption',
      `${summary.intervened} 次持仓出现账户其他成交，介入后累计盈亏和全期回撤待核对。`));
    if (summary.drawdown > 0) performanceOutput.append(el('p', 'market-caption',
      `最大收盘回撤区间 · ${summary.peak_day ?? '首次建仓前'} 至 ${summary.trough_day}`));
    if (report.missing_calendar_years.length) performanceOutput.append(el('p', 'market-caption',
      `交易日历待核对 · ${report.missing_calendar_years.join('、')}`));
    if (report.issues.length) performanceOutput.append(performanceTable('待核对记录', issueFields, report.issues,
      row => [row.day, displayTicker(row.symbol), row.reason, linked('查看计划', () => showLinkedPlan(row.plan))],
      tableSorts.issues, (row, key) => key === 'symbol' ? displayTicker(row.symbol) : row[key]));

    function roundStatus(row) {
      return row.state === 'closed' ? `${row.ended} 平仓` : row.state === 'intervened' ? `${row.ended} 其他成交介入`
        : [row.mark_reason || '在仓', row.sales?.length ? '剩余 ' + row.remaining_quantity + ' 股' : ''].filter(Boolean).join(' · ');
    }
    const roundProfit = row => row.state === 'closed' ? row.realized
      : row.unrealized == null ? null : (row.realized ?? 0) + row.unrealized;

    if (report.rounds.length) performanceOutput.append(performanceTable('持仓与平仓明细', roundFields, report.rounds, row => {
      const links = el('div', 'performance-trade-links');
      links.append(linked('买入成交', () => openFill(row.buy_id)), linked('入场计划', () => showLinkedPlan(row.buy_plan)));
      if (row.sales?.length) {
        row.sales.forEach(sale => {
          const suffix = row.sales.length > 1 || row.state !== 'closed' ? ' · ' + sale.date + ' · ' + sale.quantity + ' 股' : '';
          links.append(linked('卖出成交' + suffix, () => openFill(sale.fill_id)), linked('退出计划' + suffix, () => showLinkedPlan(sale.plan)));
        });
      } else if (row.sell_id) links.append(linked('卖出成交', () => openFill(row.sell_id)), linked('退出计划', () => showLinkedPlan(row.sell_plan)));
      if (row.other_fill) links.append(linked('介入成交', () => openFill(row.other_fill)));
      return [linked(displayTicker(row.symbol), () => openStock(row.symbol)), row.opened, roundStatus(row),
        row.quantity.toLocaleString('zh-CN'), yuan(row.cost), yuan(row.state === 'closed' ? row.cost + row.realized : row.market_value),
        yuan(roundProfit(row)), links];
    }, tableSorts.rounds, (row, key) => {
      if (key === 'symbol') return displayTicker(row.symbol);
      if (key === 'state') return roundStatus(row);
      if (key === 'value') return row.state === 'closed' ? row.cost + row.realized : row.market_value;
      return key === 'profit' ? roundProfit(row) : row[key];
    }));

    if (report.daily.length) performanceOutput.append(performanceTable('每日收盘盈亏', dailyFields, report.daily.slice().reverse(),
      row => [row.date, yuan(row.realized), yuan(row.unrealized), yuan(row.pnl), row.open ? `${row.marked}/${row.open}` : '空仓'],
      tableSorts.daily, (row, key) => key === 'coverage' ? (row.open ? row.marked / row.open : null) : row[key]));
  }

  async function loadPerformance() {
    const token = ++performanceRevision;
    const strategy = activeStrategy();
    const currentOwner = owner;
    performance.hidden = !strategy;
    performanceOutput.replaceChildren();
    if (!strategy || !performance.open || !panel.open || panel.hidden) return;
    performanceOutput.textContent = '正在核对策略成交…';
    const current = () => token === performanceRevision && account()?.id === currentOwner && activeStrategy()?.id === strategy.id;
    try {
      const report = await request(currentOwner, `/${strategy.id}/performance`);
      if (current()) renderPerformance(report);
    } catch (error) {
      if (current()) performanceOutput.textContent = error.message;
    }
  }

  function rankText(row) {
    const groups = Object.entries(row.group_ranks ?? {}).map(([group, rank]) => `${group} 第 ${rank} 名`);
    return groups.join(' · ') || (row.pending_groups?.length ? '排名待核对' : row.rank ? `总排名 ${row.rank}` : '—');
  }

  function showPreparation(job) {
    pending = job;
    clearTimeout(pollId);
    const section = $('paper-strategy-preparation');
    section.hidden = !job;
    section.replaceChildren();
    if (!job) return;
    const title = {waiting: '等待完整收盘行情', checking: '正在核对行情', expired: '已过计划生成窗口', failed: '计划生成失败'};
    if (job.partial_plan) {
      title.waiting = '已保存可核对的委托，等待其余行情';
      title.expired = '补数已截止，可核对已保存的委托';
    }
    section.append(el('h3', '', title[job.status] ?? '计划进度'));
    const retry = job.retry_at ? ` · 下次重试 ${chinaTime.format(new Date(job.retry_at))} 上海时间` : '';
    section.append(el('p', 'market-caption', `信号日 ${job.signal_day} · 执行日 ${job.execution_day}${retry}`));
    if (job.message) section.append(el('p', 'market-caption', job.message));
    if (awaitingData(job)) {
      pollId = setTimeout(() => {
        if (panel.open && !panel.hidden && !$('paper-view').hidden) loadPlans(planSelect.value);
      }, 15000);
    }
  }

  function showPreview(report) {
    const section = el('section', 'paper-order-preview');
    const partial = report.orders.filter(row => row.state === 'partial_ready').length;
    const unfilled = report.orders.filter(row => row.state === 'unfilled').length;
    const ready = report.orders.filter(row => row.state === 'ready').length;
    const counts = ['可成交 ' + ready + ' 笔', ...(partial ? ['可部分成交 ' + partial + ' 笔'] : []),
      ...(unfilled ? ['即撤 ' + unfilled + ' 笔'] : []), '拦截 ' + report.orders.filter(row => row.state === 'blocked').length + ' 笔'];
    section.append(el('h3', '', '开盘预检结果'), el('p', 'market-caption',
      [chinaTime.format(new Date(report.as_of)) + ' 上海时间', ...counts].join(' · ')),
    el('p', '', `人民币现金 ${money.format(report.cash_before / 100)} → ${money.format(report.cash_after / 100)}`));
    const audited = report.orders.some(row => row.risk);
    const book = report.matching === 'book_ioc';
    const columns = [...previewColumns, ...(audited ? [exposureColumn] : []), ...(book ? ['盘口与余量'] : [])];
    section.append(table(columns, report.orders.map(row => {
      const ticker = displayTicker(row.symbol);
      const side = row.side === 'buy' ? '买入' : '卖出';
      const state = row.state === 'ready' ? '可' + side : row.state === 'partial_ready' ? '可部分' + side
        : row.state === 'unfilled' ? '即时撤回 · ' + row.remainder_reason : '拦截 · ' + row.blocked_reason;
      return {cells: [linked(ticker, () => openStock(row.symbol)), state, row.quantity ?? '—',
        row.price == null ? '—' : Number(row.price).toFixed(2), row.amount == null ? '—' : money.format(row.amount / 100),
        row.fee == null ? '—' : money.format(row.fee / 100), ...(audited ? [orderRiskDetail(el, row.risk)] : []),
        ...(book ? [row.book ? '委托 ' + row.requested_quantity + ' 股 · 余 ' + row.remaining_quantity + ' 股 · ' + bookEvidenceText(row) : '—'] : [])],
      values: [ticker, state, row.quantity, row.price, row.amount, row.fee, row.risk?.approved_quantity]};
    }), '开盘预检委托', tableSorts.preview));
    return section;
  }

  function showPlan() {
    const plan = activePlan();
    const result = $('paper-strategy-result');
    const samePlan = result.dataset.plan === plan?.id;
    if (!samePlan || plan?.outcome) matching.value = plan?.matching || 'open';
    const archiveOpen = samePlan && result.querySelector('.paper-membership')?.open;
    const focused = document.activeElement;
    const focusKey = samePlan && result.contains(focused) ? focused.dataset.sortKey : undefined;
    const focusTable = focusKey && focused.closest('table');
    const caption = focusTable?.caption?.textContent;
    result.dataset.plan = plan?.id ?? '';
    result.replaceChildren();
    $('paper-strategy-plan-controls').hidden = !plan;
    controls(false);
    if (!plan || plan.outcome || !plan.can_execute || previewReport?.id !== plan.id ||
        (previewReport?.revision ?? null) !== (plan.revision ?? null) ||
        (previewReport?.matching || 'open') !== matching.value) previewReport = null;
    if (!plan) return;
    const strategy = activeStrategy();
    const sameState = plan.outcome ? '已完成' : plan.all_cancelled ? '本次委托均已撤回' : plan.expired ? '执行窗口已结束' : plan.can_execute ? '可确认执行' : '等待开盘确认';
    const coverage = plan.sample ? `可排名 ${plan.eligible}/${plan.sample} 只 · 分钟线 ${plan.minute_covered}/${plan.sample} 只` : '当日板块无可选成分';
    result.append(el('h3', '', `${plan.execution_day} 开盘模拟计划`), el('p', 'market-caption',
      `${sameState} · 信号日 ${plan.signal_day} · ${coverage} · 规则 ${strategy.version.slice(0, 12)}`));
    if (matching.value === 'book_ioc') result.append(el('p', 'market-caption',
      '以开盘价为限价，买入看确认时的卖一，卖出看买一。按可成交股数撮合一次，剩余股数即时撤回。'));
    const rules = strategy.sizing_rules;
    if (rules) {
      result.append(el('p', 'market-caption', `上海时间 09:30 至 09:45 确认 · 单笔预算 ${rules.position_pct}% · 最多 ${rules.positions} 只人民币持仓 · 预留现金 ${rules.reserve_pct}%`));
      const limits = [['stock_exposure_pct', '单股'], ['group_exposure_pct', '单板块'], ['gross_exposure_pct', '总持仓']]
        .filter(([key]) => rules[key] != null).map(([key, name]) => name + ' ' + rules[key] + '%');
      if (limits.length) result.append(el('p', 'market-caption', '扣费后净值敞口上限 · ' + limits.join(' · ')));
    }
    if ((plan.outcome ?? plan.orders).some(row => Object.keys(row.group_ranks ?? {}).length > 1)
        || plan.skipped.some(row => Object.keys(row.group_ranks ?? {}).length > 1)) {
      result.append(el('p', 'market-caption', '同一标的在多个板块有排名时，按其中最高名次排序。'));
    }
    if (plan.benchmark_source) result.append(el('p', 'market-caption', `基准行情 · ${plan.benchmark_source}`));
    if (plan.require_complete_ranking) result.append(el('p', 'market-caption', '各板块行情齐备后确认第一名。'));
    if (plan.pending_data && (plan.signal_day !== pending?.signal_day || pending.message !== plan.pending_data)) {
      result.append(el('p', 'market-caption', plan.pending_data));
    }
    if (plan.catalog_membership?.length) {
      const archive = el('details', 'portfolio-details paper-membership');
      archive.open = Boolean(archiveOpen);
      archive.append(el('summary', '', '查看本次板块成分'), table(membershipColumns, plan.catalog_membership.map(point => ({
        cells: [point.name, runTime(point.observed_at),
          point.listed ? point.symbols.map(displayTicker).join('、') || '暂无成分' : '已退出目录'],
        values: [point.name, point.observed_at],
      })), '模拟计划板块成分', tableSorts.membership));
      result.append(archive);
    }
    if (previewReport) result.append(showPreview(previewReport));
    const rows = plan.outcome ?? plan.orders;
    if (rows.length) {
      const audited = rows.some(row => row.risk);
      result.append(table([...orderColumns, ...(audited ? [exposureColumn] : []), '委托操作'], rows.map(row => {
        const ticker = displayTicker(row.symbol);
        const side = row.side === 'buy' ? '买入' : '卖出';
        const actions = el('div', 'performance-trade-links');
        actions.append(linked('查看历程', () => orders.showTrail(plan.id, row.id)));
        if (plan.can_cancel && row.state !== 'cancelled') actions.append(linked('撤单', () => openCancellation(plan, row)));
        let state = row.state === 'blocked' ? (row.blocked_reason ?? row.reason) : plan.expired ? '到期未确认' : '待开盘确认';
        if (row.state === 'cancelled') state = ['已撤单', row.cancel_reason].filter(Boolean).join(' · ');
        if (row.state === 'unfilled') state = '未成交 · 撤回 ' + row.remaining_quantity + ' 股 · ' + row.remainder_reason;
        const receipt = row.fill_id ? linked((row.state === 'partial' ? '部分成交 ' : '成交 ') + row.quantity + ' 股 · ¥' + row.price,
          () => openFill(row.fill_id)) : state;
        const fill = el('div', 'paper-book-receipt'); fill.append(receipt);
        if (row.state === 'partial') fill.append(el('small', 'market-caption', '余量 ' + row.remaining_quantity + ' 股已撤回'));
        return {
          cells: [linked(ticker, () => openStock(row.symbol)), side, rankText(row),
            row.reference == null ? '—' : Number(row.reference).toFixed(2), row.relative_volume != null
              ? `${row.reason} · 前高 ${row.level.toFixed(2)} · 量比 ${row.relative_volume.toFixed(2)}`
              : row.reason,
            fill, ...(audited ? [orderRiskDetail(el, row.risk)] : []), actions],
          values: [ticker, side, sortableRank(row), row.reference, null, null, row.risk?.approved_quantity],
        };
      }), '计划和模拟成交', tableSorts.order));
    } else result.append(el('p', 'market-caption', '本次计划没有模拟委托。'));
    if (plan.skipped.length) result.append(table(skipColumns, plan.skipped.map(row => ({
      cells: [linked(displayTicker(row.symbol), () => openStock(row.symbol)), rankText(row), row.reason],
      values: [displayTicker(row.symbol), sortableRank(row)],
    })), '计划筛除记录', tableSorts.skipped));
    result.append(el('p', 'market-caption', `计划资金基准 ${money.format(plan.capital / 100)}`));
    if (focusKey) {
      const matchingTable = [...result.querySelectorAll('table')].find(grid => grid.caption?.textContent === caption);
      matchingTable?.querySelector(`[data-sort-key="${focusKey}"]`)?.focus({preventScroll: true});
    }
  }

  function setPlans(items, selected) {
    const changed = items.length !== plans.length || items.some((row, i) => row.id !== plans[i].id ||
      row.revision !== plans[i].revision || row.executed_at !== plans[i].executed_at || row.expired !== plans[i].expired);
    plans = items;
    replaceSelectOptions(planSelect, ...items.map(row => new Option(`${row.signal_day} → ${row.execution_day}`, row.id)));
    planSelect.value = items.some(row => row.id === selected) ? selected : (items[0]?.id ?? '');
    showPlan();
    if (changed || !items.length) orders.refresh();
    accountControls.refresh();
  }

  async function loadPlans(selected) {
    const strategy = activeStrategy();
    const token = ++revision;
    if (!strategy) { showPreparation(null); setPlans([]); return; }
    controls(true);
    try {
      const currentOwner = owner;
      const previousJob = pending;
      const base = `/${strategy.id}/plans`;
      const job = await request(currentOwner, `/${strategy.id}/plan-status`);
      const items = await request(currentOwner, base);
      if (token !== revision) return;
      if (selected && !items.some(row => row.id === selected)) {
        items.push(await request(currentOwner, `${base}/${selected}`));
      }
      if (token === revision) {
        const newPlan = !job && awaitingData(previousJob)
          ? items.find(row => row.signal_day === previousJob.signal_day) : null;
        showPreparation(job);
        setPlans(items, newPlan?.id ?? selected);
        announce('');
        return true;
      }
    } catch (error) {
      if (token === revision) { showPreparation(pending); announce(error.message, true); }
    } finally {
      if (token === revision) controls(false);
    }
  }

  async function refresh(selected, selectedPlan) {
    panel.hidden = selectedMarket !== 'CN';
    if (panel.hidden) { if (cancelDialog.open) cancelDialog.close(); orders.refresh(); accountControls.refresh(); return; }
    const current = account();
    if (!current) return;
    const changed = owner !== current.id;
    owner = current.id;
    if (!changed && !selected && !panel.open) return;
    if (changed) {
      if (cancelDialog.open) cancelDialog.close();
      strategies = [];
      loadPerformance();
      $('paper-strategy-controls').hidden = true;
      $('paper-strategy-empty').hidden = false;
      showPreparation(null);
      setPlans([]);
      announce('');
    }
    if (selected) panel.open = true;
    const token = ++revision;
    try {
      const items = await request(owner);
      if (token !== revision) return;
      const previous = selected ?? strategySelect.value;
      strategies = items;
      replaceSelectOptions(strategySelect, ...items.map(row => new Option(
        [row.definition ? row.definition.name + ' · V' + row.definition.revision : row.label, variants[row.variant],
          row.historical_groups ? '逐日归档成分' : row.symbols + ' 只'].join(' · '), row.id)));
      strategySelect.value = items.some(row => row.id === previous) ? previous : (items[0]?.id ?? '');
      $('paper-strategy-empty').hidden = !!items.length;
      $('paper-strategy-controls').hidden = !items.length;
      loadPerformance();
      await loadPlans(selectedPlan ?? (previous === strategySelect.value ? planSelect.value : undefined));
      if (selected && account().id === owner && strategySelect.value === selected) {
        panel.scrollIntoView({block: 'start'});
        panel.querySelector('summary').focus({preventScroll: true});
      }
    } catch (error) {
      if (token === revision) announce(error.message, true);
    }
  }

  function openDeploy(run) {
    deployment = {run, account: account().id};
    form.reset();
    form.elements.variant.options[2].textContent = run.groups?.length ? '集中度限制 · 各板块同日只取第一' : '集中度限制 · 同日只取第一';
    form.elements.variant.disabled = Boolean(run.definition);
    if (run.definition) form.elements.variant.value = run.definition.spec.variant;
    $('paper-strategy-deploy-label').textContent = [run.definition && run.definition.name + ' · V' + run.definition.revision,
      run.label || 'A 股样本', run.start + ' 至 ' + run.end].filter(Boolean).join(' · ');
    $('paper-strategy-deploy-status').textContent = '';
    dialog.showModal();
  }

  form.addEventListener('submit', async event => {
    event.preventDefault();
    const current = deployment;
    if (account().id !== current.account || adopt.disabled) return;
    adopt.disabled = true;
    $('paper-strategy-deploy-status').textContent = '';
    try {
      const saved = await request(current.account, '', {run: current.run.id, variant: form.elements.variant.value});
      if (deployment !== current || account().id !== current.account || !dialog.open) return;
      dialog.close();
      openPaper();
      await refresh(saved.id);
    } catch (error) {
      if (deployment === current && dialog.open) $('paper-strategy-deploy-status').textContent = error.message;
    } finally {
      adopt.disabled = false;
    }
  });

  strategySelect.addEventListener('change', () => { showPreparation(null); setPlans([]); loadPlans(); loadPerformance(); });
  panel.addEventListener('toggle', () => accountControls.refresh());
  planSelect.addEventListener('change', showPlan);
  reload.addEventListener('click', () => { loadPlans(planSelect.value); loadPerformance(); orders.refresh(); });
  performance.addEventListener('toggle', loadPerformance);
  $('paper-strategy-source').addEventListener('click', () => { if (activeStrategy()) openSource(activeStrategy().run); });

  function openCancellation(plan, row) {
    cancellation = {account: owner, strategy: activeStrategy().id, plan: plan.id, revision: plan.revision, order: row.id};
    cancelForm.reset();
    $('paper-order-cancel-label').textContent = [displayTicker(row.symbol), row.side === 'buy' ? '买入' : '卖出',
      plan.execution_day + ' 开盘委托'].join(' · ');
    $('paper-order-cancel-error').textContent = '';
    cancelSubmit.disabled = false;
    cancelDialog.showModal();
  }

  cancelForm.addEventListener('submit', async event => {
    event.preventDefault();
    const target = cancellation;
    const current = () => account()?.id === target.account && activeStrategy()?.id === target.strategy && activePlan()?.id === target.plan;
    if (!current() || cancelSubmit.disabled) return;
    cancelSubmit.disabled = true;
    const body = {reason: cancelForm.elements.reason.value.trim()};
    if (target.revision != null) body.revision = target.revision;
    try {
      const saved = await request(target.account, `/${target.strategy}/plans/${target.plan}/orders/${target.order}/cancel`, body);
      if (!current()) return;
      ++revision;
      previewReport = null;
      if (cancelDialog.open && cancellation === target) cancelDialog.close();
      setPlans(plans.map(plan => plan.id === saved.id ? saved : plan), saved.id);
      loadPerformance();
      announce('模拟委托已撤回。');
      planSelect.focus({preventScroll: true});
    } catch (error) {
      if (!current() || cancellation !== target) return;
      if (error.status === 409) {
        cancelDialog.close();
        await loadPlans(target.plan);
        if (current()) announce(error.message, true);
      } else $('paper-order-cancel-error').textContent = error.message;
    } finally { if (cancellation === target) cancelSubmit.disabled = false; }
  });

  async function runAction(action) {
    const strategy = activeStrategy();
    const plan = activePlan();
    const currentOwner = owner;
    const opening = action !== 'prepare';
    if (!strategy || (opening && !plan)) return;
    const token = ++revision;
    previewReport = null;
    showPlan();
    controls(true);
    announce(action === 'preview' ? '正在核对开盘行情与账户持仓…' : action === 'execute' ? '正在复核开盘行情并撮合…' : '正在读取收盘行情并生成计划…');
    try {
      const base = `/${strategy.id}/plans`;
      const body = opening && plan.revision != null ? {revision: plan.revision} : {};
      if (opening && matching.value !== 'open') body.matching = matching.value;
      const result = await request(currentOwner, opening ? `${base}/${plan.id}/${action}` : base, body);
      if (token !== revision || account()?.id !== currentOwner || activeStrategy()?.id !== strategy.id ||
          (opening && activePlan()?.id !== plan.id)) return;
      if (action === 'preview') {
        previewReport = result;
        showPlan();
        announce('预检已完成。确认模拟成交时将重新核对行情和账户余额。');
        return;
      }
      if (awaitingData(result)) {
        showPreparation(result);
        announce('已登记取数，行情齐备后生成计划。');
        return;
      }
      showPreparation(result.preparation ?? null);
      setPlans([result, ...plans.filter(row => row.id !== result.id)].sort((a, b) => b.signal_day.localeCompare(a.signal_day)), result.id);
      if (action === 'execute') { onFill(); loadPerformance(); }
      announce(action === 'execute' ? '模拟成交结果已记入台账。' : '下一交易日计划已保存。');
    } catch (error) {
      if (token === revision) {
        if (opening && error.status === 409) {
          await loadPlans(plan.id);
          if (account()?.id !== currentOwner || activeStrategy()?.id !== strategy.id || activePlan()?.id !== plan.id) return;
        }
        announce(error.message, true);
      }
    } finally {
      if (token === revision) controls(false);
    }
  }

  prepare.addEventListener('click', () => runAction('prepare'));
  matching.addEventListener('change', () => { previewReport = null; showPlan(); });
  preview.addEventListener('click', () => runAction('preview'));
  execute.addEventListener('click', () => runAction('execute'));
  return {refresh, openDeploy};
}
