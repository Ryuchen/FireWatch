import {test} from 'node:test';
import assert from 'node:assert/strict';
import {Window} from 'happy-dom';

function installDom() {
  const win = new Window({url: 'http://localhost/'});
  for (const key of ['document', 'navigator', 'HTMLElement', 'Element', 'Node', 'Event', 'MouseEvent']) {
    try { globalThis[key] = win[key]; }
    catch { Object.defineProperty(globalThis, key, {value: win[key], configurable: true, writable: true}); }
  }
  document.body.innerHTML = '';
}

function report(total, {missing = false} = {}) {
  return {
    version: 1,
    summary: {
      total_return_pct: total, annualized_return_pct: total * 1.2,
      annualized_volatility_pct: 12.5, sharpe: missing ? null : .85,
      sortino: 1.1, calmar: .6, max_drawdown_pct: 4.2,
      max_drawdown_duration_sessions: 3, positive_day_pct: 55,
      average_exposure_pct: 42, one_sided_turnover_pct: 18,
      alpha_annualized_pct: 1.5, beta: .8, tracking_error_pct: 6,
      information_ratio: .25, var_95_pct: 1.2, cvar_95_pct: 2.1,
      benchmark_total_return_pct: total / 2,
    },
    trades: {closed: 2, open: 1, win_rate_pct: 50, payoff_ratio: 1.4,
      profit_factor: 1.8, expectancy_cents: 12500, average_win_cents: 30000,
      average_loss_cents: -15000, average_holding_sessions: 2.5},
    series: [
      {date: '2026-01-30', equity: 10000000, return_pct: 0, strategy_index: 100,
        drawdown_pct: 0, exposure_pct: 40, benchmark_return_pct: 0, benchmark_index: 100},
      {date: '2026-02-02', equity: 10000000 + total * 50000, return_pct: total / 2,
        strategy_index: 100 + total / 2, drawdown_pct: 1.2, exposure_pct: 42,
        benchmark_return_pct: .5, benchmark_index: 100.5},
      {date: '2026-02-03', equity: 10000000 + total * 100000, return_pct: total / 2,
        strategy_index: 100 + total, drawdown_pct: 0, exposure_pct: 44,
        benchmark_return_pct: .5, benchmark_index: 101},
    ],
    monthly: [{month: '2026-01', return_pct: 0}, {month: '2026-02', return_pct: total}],
    drawdowns: [{peak_day: '2026-01-30', trough_day: '2026-02-02', recovery_day: '2026-02-03',
      depth_pct: 4.2, duration_sessions: 3, recovery_sessions: 1}],
    unavailable: missing ? {sharpe: '收益序列没有可计算的非零离散度'} : {},
  };
}

function fixture(label = '港口策略') {
  return {
    id: 'run-1', label, start: '2026-01-30', end: '2026-02-03', capital: 10000000,
    input_hash: 'abc123', source: '固定测试行情', rules: {positions: 4, hold_sessions: 3},
    definition: {name: label, revision: 2},
    performance: {
      version: 1,
      assumptions: {annualization_sessions: 252, risk_free_rate: 0, var_confidence: .95},
      variants: {all: report(2), top: report(4)},
      walk_forward: {walk: report(6), all: report(2), top: report(4)},
    },
    variants: [],
  };
}

function helpers() {
  const el = (tag, className, text) => {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  };
  const table = (headers, rows, caption) => {
    const node = el('table');
    node.append(el('caption', '', caption));
    const head = node.createTHead().insertRow();
    headers.forEach(header => { head.insertCell().textContent = Array.isArray(header) ? header[0] : header; });
    const body = node.createTBody();
    rows.forEach(values => {
      const row = body.insertRow();
      values.forEach(value => { row.insertCell().textContent = value == null ? '—' : String(value); });
    });
    return node;
  };
  const disclosure = (title, content) => {
    const node = el('details');
    node.append(el('summary', '', title), content);
    return node;
  };
  return {table, disclosure, yuan: cents => `¥${(cents / 100).toFixed(2)}`, percent: value => `${value.toFixed(2)}%`};
}

test('performance report switches every panel with the selected strategy arm', async () => {
  installDom();
  const {createPortfolioPerformance} = await import('../src/portfolio-performance.js');
  const component = createPortfolioPerformance(helpers());
  const root = component.render(fixture(), {all: '全部信号', top: '同日第一'});
  const picker = root.querySelector('select[aria-label="选择绩效报告策略"]');
  assert.ok(picker);
  assert.deepEqual([...picker.options].map(option => option.value), ['all', 'top', 'walk:walk', 'walk:all', 'walk:top']);
  assert.ok(root.textContent.includes('2.00%'));
  assert.equal(root.querySelectorAll('svg').length, 2);
  assert.equal(root.querySelectorAll('table').length >= 4, true);
  assert.ok([...root.querySelectorAll('summary')].some(node => node.textContent.includes('每日绩效数据')));

  picker.value = 'top';
  picker.dispatchEvent(new Event('change', {bubbles: true}));
  assert.ok(root.textContent.includes('4.00%'));
  assert.ok(root.querySelector('[data-performance-total]').textContent.includes('4.00%'));
  picker.value = 'walk:walk';
  picker.dispatchEvent(new Event('change', {bubbles: true}));
  assert.equal(root.querySelector('[data-performance-total]').textContent, '6.00%');
  assert.equal(root.querySelector('[data-performance-arm]').textContent, '样本外 · 滚动选择');
});

test('unavailable metrics stay explicit and never render non-finite values', async () => {
  installDom();
  const {createPortfolioPerformance} = await import('../src/portfolio-performance.js');
  const run = fixture();
  run.performance.variants.all = report(0, {missing: true});
  Object.assign(run.performance.variants.all.series[0], {return_pct: null, exposure_pct: null, benchmark_return_pct: null});
  run.performance.walk_forward = undefined;
  const root = createPortfolioPerformance(helpers()).render(run, {all: '全部信号', top: '同日第一'});
  const sharpe = root.querySelector('[data-metric="sharpe"]');
  assert.equal(sharpe.textContent, '—');
  assert.equal(sharpe.title, '收益序列没有可计算的非零离散度');
  assert.doesNotMatch(root.textContent, /NaN|Infinity/);
  assert.equal(root.querySelector('select').options.length, 2);
});

test('offline HTML escapes user content and includes provenance, assumptions and data', async () => {
  installDom();
  const {performanceHtml} = await import('../src/portfolio-performance.js');
  const run = fixture('港口 <img src=x onerror=alert(1)>');
  run.source = '行情"><script>alert(1)</script>';
  const html = performanceHtml(run, 'all', {all: '全部信号', top: '同日第一'});
  assert.match(html, /^<!doctype html>/i);
  assert.match(html, /港口 &lt;img src=x onerror=alert\(1\)&gt;/);
  assert.doesNotMatch(html, /<script\b/i);
  assert.doesNotMatch(html, /<img\b/i);
  assert.match(html, /abc123/);
  assert.match(html, /252/);
  assert.match(html, /无风险利率.*0/);
  assert.match(html, /每日绩效数据/);
  assert.match(html, /2026-02-03/);
  assert.match(html, /aria-label="策略与基准归一化净值"/);
  assert.doesNotMatch(html, /(?:src|href)=["']https?:/i);
});
