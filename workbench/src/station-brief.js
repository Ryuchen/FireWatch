import {clientId} from './tracking.js';
import {displayTicker, sectorNames} from './state.js';
import {runTime} from './research-state.js';
import {number, percent, price, quantity, sign} from './market-state.js';

const $ = (id) => document.getElementById(id);
const titles = {pre: '盘前观察计划', post: '盘后复盘'};
const markets = {CNY: 'A 股', HKD: '港股', USD: '美股'};
const money = (cents) => cents == null ? '—' : number(cents / 100);
const signedMoney = (cents) => cents == null ? '—' : (cents > 0 ? '+' : '') + money(cents);

export function createStationBrief({workspace, account, el, button, option, persist, preferredName, openStock, openMind, openFill}) {
  const form = $('station-brief-form');
  const output = $('station-brief-output');
  const status = $('station-brief-status');
  const progress = $('station-brief-progress');
  const selector = $('station-brief-select');
  const submits = [...form.querySelectorAll('button[type="submit"]')];
  let owner, selected, active, modelAvailable = false;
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
    header.append(title, el('small', '', '生成于 ' + runTime(report.generated_at) + ' 上海时间'));
    const dates = Object.entries(report.market_dates).map(([key, value]) => `${markets[key]} ${value.date || '暂无收盘数据'}`);
    const coverage = report.observations.filter((row) => row.watch && row.aligned).length;
    fragment.append(header, el('p', 'market-caption', [
      ...dates, `自选行情覆盖 ${coverage}/${report.watch_count}`, `${report.holding_count} 只模拟持仓`,
    ].join(' · ')));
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
    const name = el('h5', '', `${preferredName(row.symbol)} · ${displayTicker(row.symbol)}`);
    const groups = [row.held && '持仓', row.watch && '自选', ...row.boards.map((id) => sectorNames[id] ?? id)].filter(Boolean);
    entry.append(name, el('small', '', [row.date, ...groups].filter(Boolean).join(' · ')));
    if (!row.aligned) entry.append(el('p', 'brief-note', row.date ? '收盘日期与市场报告日不同，等待可比行情。' : '暂无可用收盘数据，待核对。'));
    else {
      const volume = row.volume_ratio == null ? '' : ` · 成交量 ${number(row.volume_ratio)} 倍（前 20 日中位数）`;
      const range = row.range_low != null && row.range_high != null;
      const crossed = range && (row.close > row.range_high || row.close < row.range_low);
      const direction = row.close > row.range_high ? '上沿' : '下沿';
      const limits = range ? `前 20 个交易日区间 ${price(row.range_low)} – ${price(row.range_high)}` : '前 20 日行情不足';
      const info = el('p', 'brief-price-line');
      info.append(`收盘 ${price(row.close)} · `, row.change_pct == null ? '缺少可比昨收' : signed(percent(row.change_pct), row.change_pct), volume);
      entry.append(info, el('p', '', report.kind === 'pre'
        ? (crossed ? `复核收盘能否维持在区间${direction}之外，并核对成交量。` : '观察价格接近区间边界时的收盘位置和量能。') + ` ${limits}。`
        : (crossed ? `收盘已越过区间${direction}。` : range ? '收盘位于此前区间内。' : '') + ` ${limits}。`));
      if (row.source && URL.canParse(row.source)) {
        const url = new URL(row.source);
        if (url.protocol === 'https:' && ['ifzq.gtimg.cn', 'web.ifzq.gtimg.cn'].includes(url.hostname) && !url.port && !url.username && !url.password) {
          const source = el('a', 'market-source', '日线来源');
          source.href = url.href;
          source.target = '_blank';
          source.rel = 'noopener noreferrer';
          entry.append(source);
        }
      }
    }
    entry.append(links(row.symbol, row.fill_id));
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
      const card = el('article');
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
        item.append(el('p', '', message));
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

  function render(report) {
    output.replaceChildren();
    if (!report) return null;
    const fragment = document.createDocumentFragment();
    const title = reportHead(report, fragment);
    if (report.model?.status === 'done') {
      const section = block('模型行情解读', fragment);
      section.append(el('small', 'market-caption', report.model.name), el('p', 'brief-narrative', report.model.text));
    } else if (report.model?.status && report.model.status !== 'off') {
      fragment.append(el('p', 'brief-note', {
        no_data: '本次没有可供模型补充的公开行情。',
        unconfigured: '当前没有可用的模型配置。本次使用本地计算。',
        unavailable: '模型解读暂不可用。本次报告使用本地计算。',
      }[report.model.status]));
    }
    portfolioReadout(report, fragment);
    boardReadout(report, fragment);
    stockReadout(report, fragment);
    tradeReadout(report, fragment);
    output.append(fragment);
    return title;
  }

  function listReports() {
    return workspace.stationBriefs.filter((entry) => entry.owner === owner).map((entry) => entry.report);
  }

  function updateReports() {
    const reports = listReports();
    const report = reports.find((item) => item.kind === selected) ?? reports[0];
    selected = report?.kind;
    selector.replaceChildren(...reports.map((item) => option(item.kind, titles[item.kind])));
    if (selected) selector.value = selected;
    $('station-brief-switch').hidden = !reports.length;
    return render(report);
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
    form.elements.model.checked = false;
    status.textContent = '';
    status.removeAttribute('data-error');
    busy(false);
    updateReports();
  }

  form.addEventListener('submit', async (event) => {
    event.preventDefault();
    if (active) return;
    refresh();
    const kind = event.submitter?.value;
    if (!Object.hasOwn(titles, kind)) return;
    const current = account();
    const task = new AbortController();
    active = task;
    busy(true);
    status.removeAttribute('data-error');
    status.textContent = `正在读取收盘行情和模拟台账，生成${titles[kind]}…`;
    const board = form.elements.board.value;
    try {
      const response = await fetch('/api/station/briefs?' + new URLSearchParams({account: current.id}), {
        method: 'POST', headers: {'Content-Type': 'application/json', 'X-FireWatch-Client': clientId(true)},
        signal: AbortSignal.any([task.signal, AbortSignal.timeout(60000)]),
        body: JSON.stringify({kind, watch: current.stocks.map(({symbol}) => symbol),
          boards: board === 'all' ? Object.keys(sectorNames) : [board],
          daily: workspace.sources.daily, model: modelAvailable && form.elements.model.checked}),
      });
      const data = await response.json();
      if (!response.ok) throw new Error(typeof data.detail === 'string' ? data.detail : '报告生成失败，请重试。');
      if (active !== task || account().id !== current.id) return;
      workspace.stationBriefs = [{owner, report: data}, ...workspace.stationBriefs.filter(
        (entry) => entry.owner !== owner || entry.report.kind !== kind)];
      selected = kind;
      const saved = persist();
      const heading = updateReports();
      status.textContent = saved ? `${titles[kind]}已生成。` : '报告已生成，浏览器存储不可用。';
      if (document.activeElement === event.submitter) heading?.focus();
    } catch (error) {
      if (active !== task || task.signal.aborted) return;
      status.dataset.error = 'true';
      status.textContent = error.name === 'TimeoutError' ? '取数超时，请重试。'
        : error instanceof TypeError ? '无法连接观测台服务，请检查本地后端。' : error.message;
    } finally {
      if (active === task) { active = null; busy(false); }
    }
  });

  selector.addEventListener('change', () => {
    selected = selector.value;
    updateReports();
  });
  return {
    refresh,
    setModel(config) {
      modelAvailable = Boolean(config?.model && config.id !== 'rules');
      $('station-model-control').hidden = $('station-model-note').hidden = !modelAvailable;
      if (!modelAvailable) form.elements.model.checked = false;
    },
  };
}
