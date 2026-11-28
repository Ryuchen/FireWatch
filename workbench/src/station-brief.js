import {displayTicker, evidenceUrl, markets, sectorNames} from './state.js';
import {runTime} from './research-state.js';
import {number, percent, price, quantity, sign} from './market-state.js';
import {boardScope, createStationSchedule, stationRequest} from './station-schedule.js';
import {replaceSelectOptions} from './select-control.js';

const $ = (id) => document.getElementById(id);
const titles = {pre: '盘前观察计划', post: '盘后复盘'};
const marketNames = Object.fromEntries(Object.values(markets).map(([name, currency]) => [currency, name]));
const historyClock = new Intl.DateTimeFormat('zh-CN', {timeStyle: 'medium', timeZone: 'Asia/Shanghai'});
const money = (cents) => cents == null ? '—' : number(cents / 100);
const signedMoney = (cents) => cents == null ? '—' : (cents > 0 ? '+' : '') + money(cents);

export function createStationBrief({workspace, account, el, button, option, preferredName, openStock, openMind, openFill, openResearch,
  runtime, refreshRuntime}) {
  const form = $('station-brief-form');
  const output = $('station-brief-output');
  const status = $('station-brief-status');
  const progress = $('station-brief-progress');
  const selector = $('station-brief-select');
  const submits = [...form.querySelectorAll('button[type="submit"]')];
  const more = $('station-history-more');
  const schedule = createStationSchedule({account, workspace, option});
  const cached = new Map();
  let owner, selected, active, listTask, detailTask, before, optionKey, history = [], modelAvailable = false;
  form.elements.board.append(...Object.entries(sectorNames).map(([key, name]) => option(key, name)));

  function signed(text, value) {
    const node = el('span', 'market-number', text);
    node.dataset.sign = sign(value);
    return node;
  }

  function metrics(fields) {
    const list = el('dl', 'brief-metrics');
    for (const [label, value, raw] of fields) {
      const cell = el('div'), detail = el('dd');
      detail.append(signed(value, raw));
      cell.append(el('dt', '', label), detail);
      list.append(cell);
    }
    return list;
  }

  function links(symbol, fill, detailed = true) {
    const actions = el('div', 'brief-links');
    if (symbol) {
      actions.append(button('个股', 'button', null, () => openStock(symbol), '查看个股 ' + displayTicker(symbol)));
      if (detailed) actions.append(button('脑图', 'button', null, () => openMind(symbol), '定位选股脑图 ' + displayTicker(symbol)));
    }
    if (Number.isSafeInteger(fill)) actions.append(button('成交', 'button', null, () => openFill(fill), '定位模拟成交 #' + fill));
    return actions;
  }

  function block(title, parent) {
    const section = el('section', 'brief-section');
    section.append(el('h4', '', title));
    parent.append(section);
    return section;
  }

  function reportHead(report, fragment) {
    const header = el('header', 'brief-report-head');
    const title = el('h3', '', titles[report.kind]);
    title.tabIndex = -1;
    const headline = el('div', 'brief-headline');
    headline.append(title, el('span', 'card-chip', report.origin === 'scheduled' ? '定时生成' : '手动生成'));
    const symbols = [...new Set(report.observations.filter((row) => row.watch || row.boards?.length).map((row) => row.symbol))].slice(0, 6);
    if (symbols.length) headline.append(button('复核本次观测', 'button', 'messages-square', () => openResearch(report, symbols)));
    const stamp = el('time', 'card-meta', `${runTime(report.generated_at)} 上海时间`);
    if (runTime(report.generated_at)) stamp.dateTime = new Date(report.generated_at).toISOString();
    const dates = Object.entries(report.market_dates).map(([key, value]) => [(marketNames[key] ?? key) + '收盘', value.date || '暂无数据']);
    const coverage = report.observations.filter((row) => row.watch && row.aligned).length;
    header.append(headline, stamp, metrics([
      ...(report.session_day ? [['交易日', report.session_day]] : []),
      ['自选行情覆盖', `${coverage}/${report.watch_count}`], ['模拟持仓', `${report.holding_count} 只`], ...dates,
    ]));
    fragment.append(header);
    if (!report.daily_enabled) fragment.append(el('p', 'brief-note', '日 K 线通道已关闭。此报告保留模拟账面数据。'));
    return title;
  }

  function boardReadout(report, parent) {
    if (!report.sectors.length) return;
    const section = block('板块样本', parent);
    const list = el('ul', 'brief-board-list');
    for (const board of report.sectors) {
      const tile = el('li');
      tile.append(el('h5', '', sectorNames[board.name] ?? board.name),
        signed(percent(board.average), board.average),
        el('small', '', `收盘可比 ${board.covered}/${board.count} · 涨 ${board.up} · 跌 ${board.down}`));
      const members = [];
      if (board.leader) members.push(['样本领涨', board.leader]);
      if (board.laggard && board.laggard !== board.leader) members.push(['样本末位', board.laggard]);
      for (const [name, symbol] of members) {
        tile.append(button(`${name} · ${preferredName(symbol)}`, 'market-text-link', null, () => openStock(symbol)));
      }
      list.append(tile);
    }
    section.append(list);
  }

  function observation(report, row) {
    const entry = el('li', 'brief-observation');
    const header = el('header', 'brief-stock-head');
    header.append(el('h5', '', preferredName(row.symbol)), el('small', 'market-number', displayTicker(row.symbol)));
    entry.append(header);
    const groups = [row.held && '持仓', row.watch && '自选', ...row.boards.map((id) => sectorNames[id] ?? id)].filter(Boolean);
    if (groups.length) {
      const tags = el('div', 'brief-stock-tags');
      tags.append(...groups.map((group) => el('span', 'card-chip', group)));
      entry.append(tags);
    }
    const footer = el('footer', 'brief-card-foot');
    if (row.date) {
      const stamp = el('time', 'card-meta', row.date);
      stamp.dateTime = row.date;
      footer.append(stamp);
    }
    if (!row.aligned) entry.append(el('p', 'brief-note', row.date ? '收盘日期与市场报告日不同，等待可比行情。' : '暂无可用收盘数据，待核对。'));
    else {
      const range = row.range_low != null && row.range_high != null;
      const crossed = range && (row.close > row.range_high || row.close < row.range_low);
      const direction = row.close > row.range_high ? '上沿' : '下沿';
      const limits = range ? `前 20 个交易日区间 ${price(row.range_low)} – ${price(row.range_high)}` : '前 20 日行情不足';
      entry.append(metrics([['收盘价', price(row.close)], ['涨跌幅', percent(row.change_pct), row.change_pct],
        ...(row.volume_ratio == null ? [] : [['量能 / 20 日中位数', number(row.volume_ratio) + ' 倍']]),
      ]), el('p', 'brief-analysis', report.kind === 'pre'
        ? (crossed ? `复核收盘能否维持在区间${direction}之外，并核对成交量。` : '观察价格接近区间边界时的收盘位置和量能。') + ` ${limits}。`
        : (crossed ? `收盘已越过区间${direction}。` : range ? '收盘位于此前区间内。' : '') + ` ${limits}。`));
      if (row.source && URL.canParse(row.source)) {
        const url = new URL(row.source);
        if (evidenceUrl(row.source, {provider: 'yahoo', channel: 'daily'})) {
          const source = el('a', 'market-source', '日线来源');
          source.href = url.href;
          source.target = '_blank';
          source.rel = 'noopener noreferrer';
          footer.append(source);
        }
      }
    }
    footer.append(links(row.symbol, row.fill_id));
    entry.append(footer);
    return entry;
  }

  function stockReadout(report, parent) {
    if (!report.observations.length) return;
    const section = block(report.kind === 'pre' ? '下一交易时段观察项' : '收盘结论', parent);
    section.append(el('p', 'market-caption', '按交易市场的最新可得收盘日对齐。日线采用不复权价格。'));
    const list = el('ul', 'brief-observation-list');
    list.append(...report.observations.slice(0, 6).map((row) => observation(report, row)));
    section.append(list);
    if (report.observations.length > 6) {
      const more = el('details', 'brief-more');
      const rest = el('ul', 'brief-observation-list');
      rest.append(...report.observations.slice(6).map((row) => observation(report, row)));
      more.append(el('summary', '', `查看其余 ${report.observations.length - 6} 只标的`), rest);
      section.append(more);
    }
  }

  function portfolioReadout(report, parent) {
    const section = block('模拟持仓盈亏与风险', parent);
    if (!report.wallets.length) {
      section.append(el('p', 'market-empty', '当前账户尚未设置模拟资金。'));
      return;
    }
    const wallets = el('div', 'brief-board-list');
    for (const wallet of report.wallets) {
      const card = el('article', 'brief-wallet');
      card.append(el('h5', '', wallet.currency + ' 模拟账本'),
        metrics([
          ['合计权益', money(wallet.equity)],
          ['累计已实现', signedMoney(wallet.realized), wallet.realized],
          ['浮动盈亏', signedMoney(wallet.unrealized), wallet.unrealized],
          ['总盈亏', signedMoney(wallet.total_return), wallet.total_return],
          ['持仓日变动', signedMoney(wallet.daily_move), wallet.daily_move],
        ]),
        el('small', '', [wallet.date, `估值 ${wallet.priced}/${wallet.positions}`, `同口径日变动 ${wallet.daily_priced}/${wallet.positions}`].filter(Boolean).join(' · ')));
      wallets.append(card);
    }
    section.append(wallets, el('p', 'market-caption', '金额按币种分列。持仓日变动按当前股数计算，按已覆盖标的汇总。'));
    if (report.risks.length) {
      const list = el('ul', 'brief-risk-list');
      for (const risk of report.risks) {
        const item = el('li');
        const name = risk.symbol ? preferredName(risk.symbol) : '';
        const message = {
          coverage: `${risk.currency} 缺少 ${risk.missing}/${risk.count} 只持仓的同日收盘。该币种总权益与浮动盈亏暂缺。`,
          daily_gap: `${risk.currency} 有 ${risk.missing}/${risk.count} 只已估值的持仓缺少可比上一日收盘。`,
          concentration: `${name} 占 ${risk.currency} 持仓市值 ${number(risk.pct)}%，达到 40% 集中度观察线。`,
          drawdown: `${name} 较模拟成本浮亏 ${number(-risk.pct)}%，达到 8% 亏损观察线。`,
        }[risk.code];
        const label = {coverage: '估值不完整', daily_gap: '行情缺口', concentration: '集中度', drawdown: '成本浮亏'}[risk.code];
        const detail = el('div', 'brief-risk-detail');
        const badge = el('span', 'card-chip', label);
        badge.dataset.tone = 'warning';
        detail.append(badge, el('p', '', message));
        item.append(detail);
        if (risk.symbol) item.append(links(risk.symbol, risk.fill_id));
        list.append(item);
      }
      section.append(list);
    } else if (report.holding_count) {
      section.append(el('p', 'brief-note', '本次未触发集中度、成本浮亏和数据缺口观察规则。'));
    }
    if (!report.positions.length) return;
    const details = el('details', 'brief-more');
    const list = el('ul', 'brief-observation-list');
    for (const row of report.positions) {
      const entry = el('li', 'brief-observation');
      entry.append(el('h5', '', `${preferredName(row.symbol)} · ${row.currency}`),
        el('small', '', `${quantity(row.quantity)} 股 · 成本 ${money(row.basis)}${row.date ? ' · ' + row.date : ''}`),
        metrics([['持仓市值', money(row.value)], ['浮动盈亏', signedMoney(row.unrealized), row.unrealized],
          ['成本回报', percent(row.return_pct), row.return_pct], ['同币种仓重', row.weight_pct == null ? '—' : number(row.weight_pct) + '%']]),
        links(row.symbol, row.fill_id));
      list.append(entry);
    }
    details.append(el('summary', '', `逐股盈亏与仓重（${report.positions.length}/${report.holding_count}）`), list);
    section.append(details);
  }

  function tradeReadout(report, parent) {
    if (!report.fills.length) return;
    const section = block('近期模拟成交', parent);
    const list = el('ul', 'brief-trade-list');
    for (const fill of report.fills) {
      const item = el('li');
      const info = el('div');
      info.append(el('strong', '', preferredName(fill.symbol)),
        el('small', '', `${runTime(fill.filled_at)} 上海时间 · ${fill.side === 'buy' ? '买入' : '卖出'} ${quantity(fill.quantity)} 股 · ${fill.price} ${fill.currency}`));
      if (fill.realized != null) info.append(signed('已实现 ' + signedMoney(fill.realized) + ' ' + fill.currency, fill.realized));
      item.append(info, links(fill.symbol, fill.id, false));
      list.append(item);
    }
    section.append(list);
  }

  function conditionsReadout(report, parent) {
    const comparison = report.comparison;
    if (!comparison && !report.conditions?.length) return;
    const section = block(comparison ? '对照盘前计划' : '待核对条件', parent);
    if (comparison?.status === 'missing_plan') {
      section.append(el('p', 'market-caption', report.session_day ? '该交易日没有可对照的开市前计划。' : '缺少可对照的 A 股收盘交易日。'));
      return;
    }
    const checks = comparison?.checks ?? report.conditions;
    if (comparison) {
      section.append(button('查看当天盘前计划', 'button', null, () => openSaved(String(comparison.plan_id))),
        el('p', 'market-caption', '盘前计划生成于 ' + runTime(comparison.plan_time)));
      const count = (status) => checks.filter((item) => item.status === status).length;
      const summary = metrics([['已触发', String(count('triggered'))], ['待跟踪', String(count('follow'))], ['未核实', String(count('unverified'))]]);
      summary.classList.add('brief-comparison-metrics');
      section.append(summary);
    }
    if (!checks.length) {
      section.append(el('p', 'market-caption', '盘前没有足够日线生成可核对条件。'));
      return;
    }
    const groups = Map.groupBy(checks, (condition) => condition.symbol);
    const list = el('ul', 'brief-observation-list brief-condition-list');
    const labels = {upper: '收盘高于', lower: '收盘低于', volume: '成交量至少'};
    const statuses = {triggered: '已触发', follow: '待跟踪', unverified: '未核实'};
    for (const [symbol, rows] of groups) {
      const item = el('li', 'brief-observation');
      const header = el('header', 'brief-stock-head');
      header.append(el('h5', '', preferredName(symbol)), el('small', '', '阈值基准日 ' + rows[0].basis_day));
      item.append(header);
      const conditions = el('dl', 'brief-trigger-metrics');
      for (const row of rows) {
        const format = row.code === 'volume' ? (value) => quantity(value) + ' 股' : price;
        const line = el('div'), value = el('dd');
        value.append(el('span', 'market-number', format(row.threshold)));
        if (row.status) {
          const state = el('strong', 'card-chip', statuses[row.status]);
          state.dataset.condition = row.status;
          if (row.actual != null) value.append(el('small', 'card-meta', `实际 ${format(row.actual)}`));
          value.append(state);
        }
        line.append(el('dt', '', labels[row.code]), value);
        conditions.append(line);
      }
      const actions = el('footer', 'brief-card-foot');
      actions.append(links(symbol, rows[0].fill_id ?? report.observations.find((row) => row.symbol === symbol)?.fill_id));
      item.append(conditions, actions);
      list.append(item);
    }
    const details = el('details', 'brief-more');
    details.open = groups.size <= 8;
    details.append(el('summary', '', `逐股核对（${groups.size} 只）`), list);
    section.append(details);
  }

  function render(report) {
    output.replaceChildren();
    if (!report) return null;
    const fragment = document.createDocumentFragment();
    const title = reportHead(report, fragment);
    if (report.model?.status === 'done') {
      const section = block('模型行情解读', fragment);
      section.append(el('small', 'market-caption', [report.model.agent?.name, report.model.name].filter(Boolean).join(' · ')),
        el('p', 'brief-narrative', report.model.text));
    } else if (report.model?.status && report.model.status !== 'off') {
      fragment.append(el('p', 'brief-note', {
        no_data: '本次没有可供模型补充的公开行情。',
        unconfigured: '当前没有可用的模型配置。本次使用本地计算。',
        unavailable: '模型解读暂不可用。本次报告使用本地计算。',
      }[report.model.status]));
    }
    conditionsReadout(report, fragment);
    portfolioReadout(report, fragment);
    boardReadout(report, fragment);
    stockReadout(report, fragment);
    tradeReadout(report, fragment);
    output.append(fragment);
    return title;
  }

  function remember(report) {
    const id = String(report.id);
    cached.set(id, report);
    if (!history.some((item) => item.id === report.id)) {
      history = [{id: report.id, kind: report.kind, session_day: report.session_day, origin: report.origin,
        created_at: report.generated_at}, ...history].sort((a, b) => b.id - a.id);
    }
  }

  function updateOptions() {
    const legacy = workspace.stationBriefs.filter((entry) => entry.owner === owner).map(({report}) => report);
    for (const report of legacy) cached.set('legacy-' + report.kind, report);
    const options = [
      ...history.map((item) => option(String(item.id), [item.session_day || '未定交易日', titles[item.kind],
        item.origin === 'scheduled' ? '定时' : '手动', historyClock.format(new Date(item.created_at))].join(' · '))),
      ...legacy.map((item) => option('legacy-' + item.kind, titles[item.kind] + ' · 旧版浏览器记录')),
    ];
    const key = JSON.stringify(options.map(({value, textContent}) => [value, textContent]));
    if (key !== optionKey) {
      optionKey = key;
      replaceSelectOptions(selector, ...options);
    }
    if (selected && selector.value !== selected) selector.value = selected;
    $('station-brief-switch').hidden = !options.length;
    more.hidden = before == null;
    return options[0]?.value;
  }

  async function openSaved(id) {
    const current = owner, task = Symbol();
    detailTask = task;
    selected = id;
    if (cached.has(id)) {
      updateOptions();
      render(cached.get(id));
      return;
    }
    output.replaceChildren(el('p', 'market-caption', '正在读取历史报告…'));
    try {
      const report = await stationRequest(current, '/briefs/' + id);
      if (detailTask !== task || owner !== current) return;
      if (!report) throw new Error('无法读取历史报告。');
      remember(report);
      updateOptions();
      render(report);
    } catch (error) {
      if (detailTask === task && owner === current) output.replaceChildren(el('p', 'brief-note', error.message));
    }
  }

  async function loadHistory(older = false) {
    if (listTask) return;
    const current = owner, task = Symbol();
    listTask = task;
    more.disabled = true;
    try {
      const cursor = older ? before : undefined;
      const result = await stationRequest(current, '/briefs', {before: cursor});
      if (listTask !== task || owner !== current) return;
      if (result) {
        const found = new Map([...history, ...result.reports].map((row) => [row.id, row]));
        history = [...found.values()].sort((a, b) => b.id - a.id);
        if (older || before === undefined) before = result.before;
      }
      const first = updateOptions();
      if (!selected && first) void openSaved(first);
    } catch (error) {
      if (owner === current && !active) status.textContent = '暂时无法读取报告历史。';
    } finally {
      if (listTask === task) {
        listTask = null;
        more.disabled = false;
      }
    }
  }

  function busy(value) {
    progress.hidden = !value;
    output.setAttribute('aria-busy', String(value));
    for (const control of submits) control.setAttribute('aria-disabled', String(value));
  }

  function refresh() {
    const next = account().id;
    if (owner === next) return;
    owner = next;
    active?.abort();
    active = null;
    selected = null;
    detailTask = listTask = null;
    before = undefined;
    history = [];
    cached.clear();
    form.elements.model.checked = false;
    status.textContent = '';
    status.removeAttribute('data-error');
    busy(false);
    render(null);
    updateOptions();
    void schedule.refresh({populate: true});
    void loadHistory();
  }

  form.addEventListener('submit', async (event) => {
    event.preventDefault();
    if (active) return;
    refresh();
    const kind = event.submitter?.value;
    if (!Object.hasOwn(titles, kind)) return;
    const useModel = modelAvailable && form.elements.model.checked;
    const route = useModel ? runtime() : null;
    if (useModel && !route) {
      status.dataset.error = 'true';
      status.textContent = '研究运行环境尚未读取，请稍后重试。';
      void refreshRuntime();
      return;
    }
    const current = account();
    const task = new AbortController();
    active = task;
    busy(true);
    status.removeAttribute('data-error');
    status.textContent = `正在读取收盘行情和模拟台账，生成${titles[kind]}…`;
    const board = form.elements.board.value;
    try {
      const data = await stationRequest(current.id, '/briefs', {
        method: 'POST',
        signal: AbortSignal.any([task.signal, AbortSignal.timeout(60000)]),
        body: {kind, watch: current.stocks.map(({symbol}) => symbol), boards: boardScope(board),
          daily: workspace.sources.daily, model: useModel, ...(route ? {expected_runtime: route} : {})},
      });
      if (active !== task || account().id !== current.id) return;
      detailTask = null;
      remember(data);
      selected = String(data.id);
      updateOptions();
      const heading = render(data);
      status.textContent = `${titles[kind]}已保存到报告历史。`;
      if (document.activeElement === event.submitter) heading?.focus();
    } catch (error) {
      if (active !== task || task.signal.aborted) return;
      if (error.status === 409) void refreshRuntime();
      status.dataset.error = 'true';
      status.textContent = error.name === 'TimeoutError' ? '取数超时，请重试。'
        : error instanceof TypeError ? '无法连接观测台服务，请检查本地后端。' : error.message;
    } finally {
      if (active === task) { active = null; busy(false); }
    }
  });

  selector.addEventListener('change', () => openSaved(selector.value));
  more.addEventListener('click', () => loadHistory(true));
  setInterval(() => {
    if (document.hidden || $('overview-view').hidden) return;
    void loadHistory();
    void schedule.refresh();
  }, 15000);
  return {
    refresh,
    enter() { refresh(); void loadHistory(); },
    syncScope: schedule.syncScope,
    setModel(config) {
      modelAvailable = Boolean(config?.model && config.id !== 'rules');
      $('station-model-control').hidden = $('station-model-note').hidden = !modelAvailable;
      if (!modelAvailable) form.elements.model.checked = false;
      else $('station-model-note').textContent = `发送所选标的和公开行情至 ${config.name}。模拟持仓、盈亏与成交留在本机。`;
    },
  };
}
