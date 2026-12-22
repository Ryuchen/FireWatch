import {el, option} from './dom.js';

const SUMMARY_FIELDS = [
  ['total_return_pct', '累计收益', 'pct'],
  ['annualized_return_pct', '年化收益', 'pct'],
  ['annualized_volatility_pct', '年化波动', 'pct'],
  ['sharpe', 'Sharpe', 'number'],
  ['sortino', 'Sortino', 'number'],
  ['calmar', 'Calmar', 'number'],
  ['max_drawdown_pct', '最大回撤', 'pct'],
  ['max_drawdown_duration_sessions', '最长回撤持续', 'sessions'],
  ['positive_day_pct', '正收益交易日', 'pct'],
  ['average_exposure_pct', '平均持仓暴露', 'pct'],
  ['one_sided_turnover_pct', '区间单边换手', 'pct'],
  ['benchmark_total_return_pct', '基准累计收益', 'pct'],
  ['alpha_annualized_pct', '年化 Alpha', 'pct'],
  ['beta', 'Beta', 'number'],
  ['tracking_error_pct', '年化跟踪误差', 'pct'],
  ['information_ratio', '信息比率', 'number'],
  ['var_95_pct', '95% VaR（日）', 'pct'],
  ['cvar_95_pct', '95% CVaR（日）', 'pct'],
];
const PRIMARY_FIELDS = new Set(['total_return_pct', 'annualized_return_pct', 'max_drawdown_pct', 'sharpe',
  'sortino', 'calmar', 'annualized_volatility_pct', 'beta']);
const MONEY = new Intl.NumberFormat('zh-CN', {style: 'currency', currency: 'CNY'});

function text(value, kind = 'number') {
  if (!Number.isFinite(value)) return '—';
  if (kind === 'pct') return `${value.toFixed(2)}%`;
  if (kind === 'sessions') return `${value} 个交易日`;
  if (kind === 'money') return MONEY.format(value / 100);
  return value.toFixed(2);
}

function escapeHtml(value) {
  return String(value ?? '').replace(/[&<>"']/g, character => ({'&': '&amp;', '<': '&lt;', '>': '&gt;',
    '"': '&quot;', "'": '&#39;'}[character]));
}

function arms(run, captions) {
  const rows = Object.keys(run.performance?.variants ?? {}).map(key => ({key, label: captions[key] ?? key}));
  for (const key of Object.keys(run.performance?.walk_forward ?? {})) {
    rows.push({key: `walk:${key}`, label: key === 'walk' ? '样本外 · 滚动选择' : `样本外 · ${captions[key] ?? key}`});
  }
  return rows;
}

function reportFor(run, key) {
  if (key.startsWith('walk:')) return run.performance.walk_forward[key.slice(5)];
  return run.performance.variants[key];
}

function pointsPath(values, x, y) {
  let path = '';
  let open = false;
  values.forEach((value, index) => {
    if (!Number.isFinite(value)) { open = false; return; }
    path += `${open ? ' L' : ' M'}${x(index).toFixed(2)} ${y(value).toFixed(2)}`;
    open = true;
  });
  return path;
}

export function performanceSvg(report, kind) {
  const rows = report.series ?? [];
  const equity = kind === 'equity';
  const label = equity ? '策略与基准归一化净值' : '策略回撤曲线';
  const width = 760, height = 250, left = 54, right = 18, top = 20, bottom = 38;
  const values = rows.flatMap(row => equity
    ? [row.strategy_index, row.benchmark_index, 100]
    : [-row.drawdown_pct, 0]).filter(Number.isFinite);
  let low = Math.min(...values), high = Math.max(...values);
  if (!Number.isFinite(low) || !Number.isFinite(high)) { low = 0; high = 1; }
  if (low === high) { low -= 1; high += 1; }
  const padding = (high - low) * .08;
  low = equity ? low - padding : low;
  high += padding;
  const x = index => left + (rows.length <= 1 ? 0 : index / (rows.length - 1) * (width - left - right));
  const y = value => top + (high - value) / (high - low) * (height - top - bottom);
  const strategy = rows.map(row => equity ? row.strategy_index : -row.drawdown_pct);
  const benchmark = rows.map(row => row.benchmark_index);
  const strategyPath = pointsPath(strategy, x, y);
  const benchmarkPath = equity ? pointsPath(benchmark, x, y) : '';
  const baseline = equity ? `<path class="performance-chart-reference" d="M${left} ${y(100).toFixed(2)} H${width - right}"/>` : '';
  const firstDate = rows[0]?.date ?? '';
  const lastDate = rows.at(-1)?.date ?? '';
  return `<svg viewBox="0 0 ${width} ${height}" role="img" aria-label="${label}"><title>${label}</title>`
    + `<path class="performance-chart-axis" d="M${left} ${top} V${height - bottom} H${width - right}"/>${baseline}`
    + `<path class="performance-chart-strategy" d="${strategyPath}"/>`
    + (benchmarkPath ? `<path class="performance-chart-benchmark" d="${benchmarkPath}"/>` : '')
    + `<text x="4" y="${top + 4}">${high.toFixed(2)}${equity ? '' : '%'}</text>`
    + `<text x="4" y="${height - bottom}">${low.toFixed(2)}${equity ? '' : '%'}</text>`
    + `<text x="${left}" y="${height - 10}">${firstDate}</text>`
    + `<text x="${width - right}" y="${height - 10}" text-anchor="end">${lastDate}</text></svg>`;
}

function summaryRows(report) {
  return SUMMARY_FIELDS.map(([key, label, kind]) => [label, text(report.summary[key], kind),
    report.unavailable[key] ?? '']);
}

function tradeRows(report) {
  const trades = report.trades;
  return [
    ['已平仓 / 未平仓', `${trades.closed} / ${trades.open}`, '未平仓不计入交易胜率'],
    ['已平仓胜率', text(trades.win_rate_pct, 'pct'), report.unavailable.win_rate_pct ?? '按已平仓回合'],
    ['盈亏比', text(trades.payoff_ratio), report.unavailable.payoff_ratio ?? '平均盈利 ÷ 平均亏损绝对值'],
    ['Profit Factor', text(trades.profit_factor), report.unavailable.profit_factor ?? '总盈利 ÷ 总亏损绝对值'],
    ['每笔期望', text(trades.expectancy_cents, 'money'), report.unavailable.expectancy_cents ?? '已平仓回合净盈亏均值'],
    ['平均盈利 / 平均亏损', `${text(trades.average_win_cents, 'money')} / ${text(trades.average_loss_cents, 'money')}`, '含费用'],
    ['平均持有', text(trades.average_holding_sessions, 'sessions'), report.unavailable.average_holding_sessions ?? '按回测交易日'],
  ];
}

function dailyRows(report, yuan, percent) {
  const displayPercent = value => Number.isFinite(value) ? percent(value) : '—';
  return report.series.map(row => [row.date, yuan(row.equity), displayPercent(row.return_pct),
    Number.isFinite(row.strategy_index) ? row.strategy_index.toFixed(2) : '—', displayPercent(row.drawdown_pct),
    displayPercent(row.exposure_pct), Number.isFinite(row.benchmark_index) ? row.benchmark_index.toFixed(2) : '—',
    displayPercent(row.benchmark_return_pct)]);
}

function htmlTable(caption, headers, rows) {
  return `<table><caption>${escapeHtml(caption)}</caption><thead><tr>`
    + headers.map(header => `<th scope="col">${escapeHtml(header)}</th>`).join('')
    + `</tr></thead><tbody>${rows.map(row => `<tr>${row.map(value => `<td>${escapeHtml(value)}</td>`).join('')}</tr>`).join('')}</tbody></table>`;
}

export function performanceHtml(run, key, captions = {}) {
  const choices = arms(run, captions);
  const selected = choices.find(choice => choice.key === key) ?? choices[0];
  const report = reportFor(run, selected.key);
  const money = value => text(value, 'money');
  const percent = value => text(value, 'pct');
  const title = `${run.label || 'A 股样本'} · ${selected.label}`;
  const monthly = report.monthly.map(row => [row.month, percent(row.return_pct)]);
  const drawdowns = report.drawdowns.map(row => [row.peak_day ?? '期初', row.trough_day, row.recovery_day ?? '尚未恢复',
    percent(row.depth_pct), `${row.duration_sessions} 个交易日`,
    row.recovery_sessions == null ? '—' : `${row.recovery_sessions} 个交易日`]);
  const daily = dailyRows(report, money, percent);
  const assumptions = run.performance.assumptions;
  const strategy = run.definition?.spec?.strategy;
  const templateNames = {breakout: '放量突破', ma_cross: 'EMA 趋势交叉', rsi_reversion: 'RSI 均值回归', boll_reversion: 'BOLL 均值回归'};
  const strategyLine = strategy ? `<p>策略模板 ${escapeHtml(templateNames[strategy.template] ?? strategy.template)} · 参数 ${escapeHtml(JSON.stringify(strategy.parameters))}</p>` : '';
  const rulesDocument = strategy ? {strategy, execution_rules: run.rules} : run.rules;
  const styles = `:root{color-scheme:light dark;font-family:system-ui,sans-serif}body{max-width:1180px;margin:32px auto;padding:0 20px;color:#0a0a0a;background:#fff}main,section{background:#fff;border:1px solid #e5e5e5;border-radius:10px;padding:20px;margin-bottom:16px}h1,h2{line-height:1.25}p{line-height:1.6}svg{width:100%;height:auto;background:#fff}.performance-chart-axis{fill:none;stroke:#e5e5e5}.performance-chart-reference{fill:none;stroke:#a1a1a1;stroke-dasharray:4 4}.performance-chart-strategy{fill:none;stroke:#0062c7;stroke-width:2}.performance-chart-benchmark{fill:none;stroke:#8660aa;stroke-width:2}svg text{font-size:11px;fill:#525252}.chart-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(300px,1fr));gap:16px}table{width:100%;border-collapse:collapse;font-variant-numeric:tabular-nums;margin-bottom:22px}caption{text-align:left;font-weight:650;margin-bottom:8px}th,td{text-align:left;padding:8px;border-bottom:1px solid #e5e5e5;vertical-align:top}th{background:#f5f5f5;color:#525252}pre{white-space:pre-wrap;overflow-wrap:anywhere}@media(prefers-color-scheme:dark){body{color:#fafafa;background:#0a0a0a}main,section,svg{background:#171717;border-color:rgba(255,255,255,.1)}th{background:#262626;color:#a1a1a1}th,td{border-color:rgba(255,255,255,.1)}.performance-chart-axis{stroke:rgba(255,255,255,.12)}.performance-chart-strategy{stroke:#51a2ff}svg text{fill:#a1a1a1}}`;
  return `<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>${escapeHtml(title)}</title><style>${styles}</style></head><body><main><h1>${escapeHtml(title)}</h1>`
    + `<p>回测区间 ${escapeHtml(run.start)} 至 ${escapeHtml(run.end)} · 起始资金 ${escapeHtml(money(run.capital))}</p>`
    + `<p>策略版本 ${escapeHtml(run.definition ? `${run.definition.name} · V${run.definition.revision}` : '内置放量突破')} · 输入 SHA-256 ${escapeHtml(run.input_hash)}</p>`
    + `<p>数据来源 ${escapeHtml(run.source)}</p>${strategyLine}<p>年化按 ${assumptions.annualization_sessions} 个交易日 · 无风险利率 ${assumptions.risk_free_rate}% · VaR 置信度 ${assumptions.var_confidence * 100}%</p>`
    + `<p>模拟研究，不构成交易指令。金额按分计算；期间胜率与已平仓交易胜率分别统计。</p></main>`
    + `<section><h2>收益与风险</h2>${htmlTable('绩效指标', ['指标', '数值', '口径或不可用原因'], summaryRows(report))}</section>`
    + `<section><h2>净值与回撤</h2><div class="chart-grid"><div>${performanceSvg(report, 'equity')}</div><div>${performanceSvg(report, 'drawdown')}</div></div>`
    + htmlTable('月度收益', ['月份', '收益率'], monthly)
    + htmlTable('主要回撤区间', ['峰值日', '谷底日', '恢复日', '深度', '持续', '谷底后恢复'], drawdowns) + '</section>'
    + `<section><h2>交易统计</h2>${htmlTable('已平仓回合', ['指标', '数值', '口径或不可用原因'], tradeRows(report))}</section>`
    + `<section><h2>每日绩效数据</h2>${htmlTable('每日绩效数据', ['交易日', '权益', '日收益', '策略指数', '回撤', '暴露', '基准指数', '基准日收益'], daily)}</section>`
    + `<section><h2>策略规则</h2><pre>${escapeHtml(JSON.stringify(rulesDocument, null, 2))}</pre></section></body></html>`;
}

export function createPortfolioPerformance({table, disclosure, yuan, percent}) {
  const root = el('section', 'performance-report');
  let run, captions, selected = 'all';

  function draw() {
    const choices = arms(run, captions);
    if (!choices.some(choice => choice.key === selected)) selected = choices[0].key;
    const current = choices.find(choice => choice.key === selected);
    const report = reportFor(run, selected);
    const heading = el('div', 'performance-report-heading');
    const title = el('div');
    title.append(el('h2', '', '策略绩效与风险'), el('p', 'market-caption', `${run.start} 至 ${run.end} · 252 个交易日年化 · 无风险利率 0%`));
    const controls = el('div', 'performance-report-actions');
    const picker = el('select');
    picker.setAttribute('aria-label', '选择绩效报告策略');
    for (const choice of choices) picker.append(option(choice.key, choice.label));
    picker.value = selected;
    picker.addEventListener('change', () => { selected = picker.value; draw(); });
    const download = el('button', 'button', '导出 HTML');
    download.type = 'button';
    download.addEventListener('click', () => {
      const blob = new Blob([performanceHtml(run, selected, captions)], {type: 'text/html;charset=utf-8'});
      const url = URL.createObjectURL(blob);
      const link = el('a');
      link.href = url;
      link.download = `FireWatch-${run.id}-${selected.replace(':', '-')}.html`;
      link.click();
      setTimeout(() => URL.revokeObjectURL(url), 0);
    });
    controls.append(picker, download);
    heading.append(title, controls);
    const arm = el('p', 'market-caption performance-report-arm', current.label);
    arm.dataset.performanceArm = '';

    const metrics = el('dl', 'performance-metric-grid');
    for (const [key, label, kind] of SUMMARY_FIELDS.filter(([key]) => PRIMARY_FIELDS.has(key))) {
      const item = el('div');
      const value = el('dd', '', text(report.summary[key], kind));
      value.dataset.metric = key;
      value.title = report.unavailable[key] ?? label;
      if (key === 'total_return_pct') value.dataset.performanceTotal = '';
      item.append(el('dt', '', label), value);
      metrics.append(item);
    }
    const charts = el('div', 'performance-chart-grid');
    for (const kind of ['equity', 'drawdown']) {
      const chart = el('figure', `performance-chart ${kind === 'equity' ? 'performance-chart-equity' : 'performance-chart-drawdown'}`);
      chart.innerHTML = performanceSvg(report, kind);
      const caption = el('figcaption', 'market-caption', kind === 'equity' ? '蓝线：策略 · 紫线：基准 · 期初归一为 100' : '从权益历史峰值计算的回撤');
      chart.append(caption);
      charts.append(chart);
    }
    const summary = disclosure('收益、基准与尾部风险口径', table(['指标', '数值', '口径或不可用原因'], summaryRows(report), '完整绩效指标'));
    const monthly = table(['月份', ['收益率', 'number']], report.monthly.map(row => [row.month, percent(row.return_pct)]), '月度收益');
    const drawdowns = table([['峰值日', 'date'], ['谷底日', 'date'], ['恢复日', 'date'], ['深度', 'number'], '持续', '谷底后恢复'],
      report.drawdowns.map(row => [row.peak_day ?? '期初', row.trough_day, row.recovery_day ?? '尚未恢复', percent(row.depth_pct),
        `${row.duration_sessions} 个交易日`, row.recovery_sessions == null ? '—' : `${row.recovery_sessions} 个交易日`]), '主要回撤区间');
    const periods = el('div', 'performance-period-grid');
    periods.append(monthly, drawdowns);
    const trades = disclosure('已平仓交易统计', table(['指标', '数值', '口径或不可用原因'], tradeRows(report), '已平仓交易统计'));
    const daily = disclosure('每日绩效数据', table([['交易日', 'date'], ['权益', 'number'], ['日收益', 'number'], ['策略指数', 'number'],
      ['回撤', 'number'], ['暴露', 'number'], ['基准指数', 'number'], ['基准日收益', 'number']],
    dailyRows(report, yuan, percent), '每日绩效数据'));
    root.replaceChildren(heading, arm, metrics, charts, summary, periods, trades, daily);
  }

  return {render(next, labels) {
    run = next;
    captions = labels;
    selected = next.definition?.spec?.variant ?? 'all';
    draw();
    return root;
  }};
}
