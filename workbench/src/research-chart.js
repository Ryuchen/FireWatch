import {displayTicker} from './state.js';

const $ = (id) => document.getElementById(id);
const metrics = {
  rvol: {label: '量比', unit: '倍', rule: 'min_rvol', reference: 1.5},
  excess_5: {label: '近 5 期超额', unit: '个百分点', rule: 'min_excess_5', reference: 0},
};

export function candidateBars(result, previous, visible, metric, order) {
  const rule = metrics[metric];
  const reference = result.plan?.criteria?.[rule.rule] ?? rule.reference;
  const comparable = (row, date) => row.state !== 'excluded' && row.date === date && Number.isFinite(row[metric]);
  const baseline = new Map((previous?.rows ?? []).filter((row) => comparable(row, previous.trading_date))
    .map((row) => [row.symbol, row[metric]]));
  const entries = result.rows.filter((row) => visible.has(row.symbol) && comparable(row, result.trading_date))
    .map((row) => ({row, value: row[metric], prior: baseline.get(row.symbol)}));
  const factor = order === 'low' ? 1 : -1;
  entries.sort((a, b) => factor * (a.value - b.value) || (a.row.rank ?? 0) - (b.row.rank ?? 0));
  const shown = entries.slice(0, 12);
  const values = shown.flatMap(({value, prior}) => prior === undefined ? [value] : [value, prior]);
  const min = Math.min(0, reference, ...values);
  const max = Math.max(0, reference, ...values);
  const scale = Math.max(1, Math.abs(min), Math.abs(max));
  const span = max / scale - min / scale;
  const at = (value) => span ? (value / scale - min / scale) / span * 100 : 0;
  return {shown, eligible: entries.length, reference, min, max, at};
}

function valueText(metric, value, digits = 2) {
  const plus = metric === 'excess_5' && value > 0 ? '+' : '';
  return plus + value.toLocaleString('zh-CN', {maximumFractionDigits: digits, minimumFractionDigits: digits});
}

export function createCandidateChart({el, locateRow}) {
  let result, previous, visible = new Set(), selected;
  const panel = $('candidate-chart');
  const list = $('chart-list');

  function select(entry, metric) {
    selected = entry?.row.symbol;
    for (const button of list.querySelectorAll('button')) {
      button.setAttribute('aria-pressed', String(button.dataset.symbol === selected));
    }
    $('chart-table-link').hidden = !entry;
    const detail = $('chart-inspect');
    if (!entry) {
      detail.textContent = '';
      return;
    }
    const {row, prior, value} = entry;
    const {label, unit} = metrics[metric];
    detail.textContent = [
      [row.name, displayTicker(row.symbol)].filter(Boolean).join(' '),
      `本次${label} ${valueText(metric, value)} ${unit}`,
      prior === undefined ? '' : `对照 ${valueText(metric, prior)} ${unit}`,
    ].filter(Boolean).join(' · ');
  }

  function render() {
    if (!panel.open || !result) return;
    const metric = $('chart-metric').value;
    const {label, unit} = metrics[metric];
    const order = $('chart-order').value;
    const data = candidateBars(result, previous, visible, metric, order);
    $('chart-axis').hidden = !data.shown.length;
    $('chart-min').textContent = valueText(metric, data.min);
    $('chart-max').textContent = valueText(metric, data.max);
    const priorCount = data.shown.filter((entry) => entry.prior !== undefined).length;
    $('chart-caption').textContent = data.shown.length
      ? `${label} · ${result.trading_date} · 显示 ${data.shown.length}/${data.eligible} 只有可比数值的标的`
        + ` · 虚线 ${valueText(metric, data.reference)} ${unit}`
        + (priorCount ? ` · 竖线为对照日 ${previous.trading_date}，覆盖 ${priorCount} 只` : '')
      : `当前筛选暂无同日可比较的${label}。`;
    const nodes = data.shown.map((entry) => {
      const {row, value, prior} = entry;
      const item = el('li');
      const trigger = el('button', 'chart-row');
      trigger.type = 'button';
      trigger.dataset.symbol = row.symbol;
      trigger.dataset.value = String(value);
      trigger.dataset.direction = value < 0 ? 'negative' : 'positive';
      const label = el('strong', 'chart-label', row.name || displayTicker(row.symbol));
      const track = el('span', 'chart-track');
      track.setAttribute('aria-hidden', 'true');
      track.style.setProperty('--zero', data.at(0) + '%');
      track.style.setProperty('--reference', data.at(data.reference) + '%');
      const fill = el('span', 'chart-fill');
      fill.style.insetInlineStart = data.at(Math.min(value, 0)) + '%';
      fill.style.inlineSize = Math.abs(data.at(value) - data.at(0)) + '%';
      track.append(fill);
      if (prior !== undefined) {
        const marker = el('span', 'chart-prior');
        marker.style.insetInlineStart = data.at(prior) + '%';
        track.append(marker);
      }
      trigger.append(label, track, el('span', 'chart-value', valueText(metric, value) + ' ' + unit));
      trigger.addEventListener('click', () => select(entry, metric));
      item.append(trigger);
      return item;
    });
    list.replaceChildren(...nodes);
    select(data.shown.find(({row}) => row.symbol === selected), metric);
  }

  panel.addEventListener('toggle', render);
  $('chart-order').addEventListener('change', render);
  $('chart-metric').addEventListener('change', render);
  $('chart-table-link').addEventListener('click', () => { if (selected) locateRow(selected); });
  return {update(next, baseline, symbols) {
    result = next;
    previous = baseline;
    visible = symbols;
    render();
  }};
}
