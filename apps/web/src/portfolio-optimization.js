import {createStockCapsulePicker, symbolResolve, symbolSearch} from './stock-capsules.js';
import {researchHeaders} from './identity.js';
import { $, el, button } from './dom.js';
import { money } from './format.js';

const percent = (value, digits = 2) => {
  if (value === null || value === undefined || Number.isNaN(value)) return '—';
  return `${(value * 100).toFixed(digits)}%`;
};
const num = (value, digits = 2) => (value === null || value === undefined || Number.isNaN(value) ? '—' : value.toFixed(digits));

const parseJson = (text, fallback = null) => {
  if (!text || !text.trim()) return fallback;
  try { return JSON.parse(text); } catch { return fallback; }
};

async function request(path = '', body = null) {
  const headers = {...researchHeaders()};
  if (body) headers['Content-Type'] = 'application/json';
  const response = await fetch(`/api/research/portfolio-optimization${path}`, {
    method: body ? 'POST' : 'GET',
    headers,
    body: body ? JSON.stringify(body) : undefined,
    signal: AbortSignal.timeout(body ? 120000 : 15000),
  });
  const data = await response.json().catch(() => ({}));
  if (!response.ok) throw new Error(typeof data.detail === 'string' ? data.detail : `请求失败（${response.status}）`);
  return data;
}

function horizontalBars(weights, labels) {
  const wrap = el('div', 'po-weight-bars');
  const entries = Object.entries(weights).sort((a, b) => b[1] - a[1]);
  const max = Math.max(...entries.map(([, v]) => v), 0.01);
  for (const [symbol, value] of entries) {
    const row = el('div', 'po-bar-row');
    row.append(el('span', 'po-bar-label', labels?.[symbol] || symbol));
    const track = el('div', 'po-bar-track');
    const fill = el('div', 'po-bar-fill');
    fill.style.width = `${Math.max(value / max * 100, 0.5)}%`;
    track.append(fill);
    row.append(track, el('span', 'po-bar-value', percent(value)));
    wrap.append(row);
  }
  return wrap;
}

function frontierSvg(points) {
  if (!points || points.length < 2) return el('p', 'po-empty', '暂无有效前沿数据');
  const width = 360, height = 240, pad = 40;
  const xs = points.map((p) => p.volatility), ys = points.map((p) => p.expected_return);
  const minX = Math.min(...xs) * 0.92, maxX = Math.max(...xs) * 1.05;
  const minY = Math.min(...ys) * 0.92, maxY = Math.max(...ys) * 1.05;
  const x = (v) => pad + ((v - minX) / (maxX - minX || 1)) * (width - pad * 2);
  const y = (v) => height - pad - ((v - minY) / (maxY - minY || 1)) * (height - pad * 2);
  const ns = 'http://www.w3.org/2000/svg';
  const svg = document.createElementNS(ns, 'svg');
  svg.setAttribute('viewBox', `0 0 ${width} ${height}`);
  svg.setAttribute('class', 'po-frontier');
  svg.setAttribute('role', 'img');
  svg.setAttribute('aria-label', '有效前沿示意图');

  const axisX = document.createElementNS(ns, 'line');
  axisX.setAttribute('x1', pad); axisX.setAttribute('y1', height - pad);
  axisX.setAttribute('x2', width - pad); axisX.setAttribute('y2', height - pad);
  axisX.setAttribute('stroke', 'currentColor'); axisX.setAttribute('opacity', '0.25');
  const axisY = document.createElementNS(ns, 'line');
  axisY.setAttribute('x1', pad); axisY.setAttribute('y1', pad);
  axisY.setAttribute('x2', pad); axisY.setAttribute('y2', height - pad);
  axisY.setAttribute('stroke', 'currentColor'); axisY.setAttribute('opacity', '0.25');
  svg.append(axisX, axisY);

  const poly = document.createElementNS(ns, 'polyline');
  poly.setAttribute('points', points.map((p) => `${x(p.volatility)},${y(p.expected_return)}`).join(' '));
  poly.setAttribute('fill', 'none'); poly.setAttribute('stroke', 'currentColor');
  poly.setAttribute('stroke-width', '2'); poly.setAttribute('opacity', '0.7');
  svg.append(poly);

  for (const p of points) {
    const c = document.createElementNS(ns, 'circle');
    c.setAttribute('cx', x(p.volatility)); c.setAttribute('cy', y(p.expected_return));
    c.setAttribute('r', '3'); c.setAttribute('fill', 'currentColor');
    svg.append(c);
  }
  const labelX = document.createElementNS(ns, 'text');
  labelX.setAttribute('x', width - pad); labelX.setAttribute('y', height - 6);
  labelX.setAttribute('font-size', '10'); labelX.setAttribute('fill', 'currentColor');
  labelX.textContent = '波动率 →';
  const labelY = document.createElementNS(ns, 'text');
  labelY.setAttribute('x', 4); labelY.setAttribute('y', pad - 8);
  labelY.setAttribute('font-size', '10'); labelY.setAttribute('fill', 'currentColor');
  labelY.textContent = '收益 →';
  svg.append(labelX, labelY);
  return svg;
}

const presetScenarios = [
  {name: 'A股大跌20%', shocks: {__ALL__: -0.2}},
  {name: '股债双杀（股-15%，债-3%）', shocks: {}},
  {name: '利率上行50bp', shocks: {}},
];

export function createPortfolioOptimization({account}) {
  const root = $('portfolio-optimization-view');
  if (!root) return {refresh() {}, selectSymbols() {}};

  const form = $('po-form');
  const fields = form.elements;
  const methodSelect = $('po-method');
  const statusEl = $('po-status');
  const resultsEl = $('po-results');
  const blFields = $('po-bl-fields');
  const rebalanceFields = $('po-rebalance-fields');
  const stressFields = $('po-stress-fields');
  let labels = {};
  const accId = () => typeof account === 'function' ? account().id : account;
  const picker = createStockCapsulePicker({
    box: $('po-symbols-box'), input: $('po-symbols-input'), hiddenInput: fields.symbols,
    suggestBox: $('po-symbols-suggest'), search: q => symbolSearch(accId(), q), resolve: text => symbolResolve(accId(), text),
    defaultHint: '点击资产预设或搜索名称加入标的胶囊（至少 2 个）',
  });

  const methodLabels = {
    min_variance: '最小方差', max_sharpe: '最大夏普', risk_parity: '风险平价',
    black_litterman: 'Black-Litterman', kelly: 'Kelly 长期增长',
  };

  async function loadModels() {
    try {
      const data = await request('/models');
      for (const [key, meta] of Object.entries(data.models || {})) {
        if (![...methodSelect.options].some((o) => o.value === key)) {
          const opt = el('option', '', meta.title || key);
          opt.value = key;
          methodSelect.append(opt);
        }
      }
      const presetsWrap = $('po-presets');
      presetsWrap.replaceChildren();
      for (const preset of data.presets || []) {
        const btn = button(preset.name, 'po-preset-chip', '', () => {
          void picker.addText(preset.name);
        });
        btn.type = 'button';
        presetsWrap.append(btn);
      }
    } catch (error) {
      statusEl.textContent = `模型列表加载失败：${error.message}`;
    }
  }

  function updateVisibility() {
    const method = methodSelect.value;
    blFields.hidden = method !== 'black_litterman';
    rebalanceFields.hidden = false;
    stressFields.hidden = false;
  }

  methodSelect.addEventListener('change', updateVisibility);
  updateVisibility();

  form.addEventListener('submit', async (event) => {
    event.preventDefault();
    const submit = form.querySelector('button[type="submit"]');
    submit.disabled = true;
    statusEl.textContent = '正在计算组合权重与风险指标…';
    resultsEl.hidden = true;
    try {
      const symbols = fields.symbols.value.split(/[\s,，、]+/).map((s) => s.trim()).filter(Boolean);
      const method = methodSelect.value;
      const body = {
        symbols,
        method,
        lookback_days: Number(fields.lookback_days.value) || 252,
        risk_free_rate: Number(fields.risk_free_rate.value || 0) / 100,
        portfolio_value: Number(fields.portfolio_value.value) || null,
        commission_rate: Number(fields.commission_rate.value || 0) / 10000,
      };
      if (method === 'black_litterman') {
        body.market_weights = parseJson(fields.market_weights.value, {}) || {};
        body.views = parseJson(fields.views.value, []) || [];
        body.risk_aversion = Number(fields.risk_aversion.value || 2.5);
        body.tau = Number(fields.tau.value || 0.05);
      }
      const currentWeights = parseJson(fields.current_weights.value, null);
      const prices = parseJson(fields.prices.value, null);
      if (currentWeights && prices) body.current_weights = currentWeights;
      if (prices) body.prices = prices;
      const scenarios = parseJson(fields.scenarios.value, null);
      if (scenarios) body.scenarios = scenarios;

      const data = await request('/optimize', body);
      labels = Object.fromEntries((data.symbols || []).map((s) => [s, data.names?.[s] || s]));
      renderResults(data);
      statusEl.textContent = `样本 ${data.sample_start} 至 ${data.sample_end} · 共 ${data.sample_sessions} 个交易日`;
      resultsEl.hidden = false;
    } catch (error) {
      statusEl.textContent = `计算失败：${error.message}`;
      resultsEl.hidden = false;
      resultsEl.replaceChildren(el('div', 'po-error', `无法完成组合优化：${error.message}`));
    } finally {
      submit.disabled = false;
    }
  });

  function renderResults(data) {
    resultsEl.replaceChildren();
    const m = data.metrics || {};
    const cards = el('div', 'po-metric-cards');
    for (const [title, value] of [
      ['预期年化收益', percent(m.expected_return)],
      ['年化波动率', percent(m.volatility)],
      ['夏普比率', num(m.sharpe)],
      ['分散化比率', num(m.diversification_ratio)],
      ['有效押注数', num(m.effective_bets, 1)],
      ['最大单资产权重', percent(m.max_weight)],
    ]) {
      const card = el('div', 'po-metric-card');
      card.append(el('span', 'po-metric-label', title), el('strong', 'po-metric-value', value));
      cards.append(card);
    }
    resultsEl.append(cards);

    if (data.metrics?.var_cvar) {
      const vc = data.metrics.var_cvar;
      const row = el('div', 'po-var-row');
      row.append(
        el('span', 'po-caption', `95% VaR（日 / 年化）：${percent(vc.var_daily)} / ${percent(vc.var_annualized)}`),
        el('span', 'po-caption', `95% CVaR（日 / 年化）：${percent(vc.cvar_daily)} / ${percent(vc.cvar_annualized)}`),
      );
      resultsEl.append(row);
    }

    const grid = el('div', 'po-grid');
    const weightsPanel = el('section', 'panel market-block po-panel');
    weightsPanel.append(el('h3', '', `${data.method_title || methodLabels[data.method] || data.method} 配置权重`), horizontalBars(data.weights || {}, labels));
    const frontierPanel = el('section', 'panel market-block po-panel');
    frontierPanel.append(el('h3', '', '有效前沿参考'), frontierSvg(data.frontier));
    grid.append(weightsPanel, frontierPanel);
    resultsEl.append(grid);

    if (data.rebalance) renderRebalance(data.rebalance);
    if (data.stress && data.stress.length) renderStress(data.stress);
  }

  function renderRebalance(rebalance) {
    const panel = el('section', 'panel market-block po-panel');
    panel.append(el('h3', '', '调仓清单'), el('p', 'po-caption',
      `组合市值 ${money.format(rebalance.portfolio_value || 0)} · 预计换手金额 ${money.format(rebalance.total_trade_value || 0)} · 估算佣金 ${money.format(rebalance.estimated_total_fee || 0)}`));
    const table = el('table', 'po-table');
    const thead = el('thead');
    const tr = el('tr');
    for (const h of ['标的', '当前权重', '目标权重', '操作方向', '调仓金额', '调仓股数', '估算费用']) tr.append(el('th', '', h));
    thead.append(tr);
    const tbody = el('tbody');
    for (const row of rebalance.orders || []) {
      const r = el('tr');
      r.append(
        el('td', '', row.symbol),
        el('td', '', percent(row.current_weight)),
        el('td', '', percent(row.target_weight)),
        el('td', row.direction === 'buy' ? 'po-buy' : row.direction === 'sell' ? 'po-sell' : '', row.direction === 'buy' ? '买入' : row.direction === 'sell' ? '卖出' : '持有'),
        el('td', '', money.format(row.trade_value || 0)),
        el('td', '', num(row.trade_shares, 0)),
        el('td', '', money.format(row.estimated_fee || 0)),
      );
      tbody.append(r);
    }
    table.append(thead, tbody);
    panel.append(table);
    resultsEl.append(panel);
  }

  function renderStress(stress) {
    const panel = el('section', 'panel market-block po-panel');
    panel.append(el('h3', '', '压力测试结果'));
    const wrap = el('div', 'po-stress-grid');
    for (const item of stress) {
      const card = el('div', 'po-stress-card');
      card.append(el('strong', '', item.name), el('div', item.portfolio_return >= 0 ? 'po-buy po-stress-value' : 'po-sell po-stress-value', percent(item.portfolio_return)));
      wrap.append(card);
    }
    panel.append(wrap);
    resultsEl.append(panel);
  }

  loadModels();
  return {refresh() {}};
}
