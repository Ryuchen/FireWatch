import {runTime} from './research-state.js';
import {replaceSelectOptions} from './select-control.js';

const factors = {
  hold_sessions: ['最长持有', '个交易日', 'hold_sessions'],
  position_pct: ['单笔仓位', '%', 'position_pct'],
  min_rvol: ['最低量比', '倍', 'min_rvol'],
  commission_multiple: ['佣金', '倍', 'commission_multiple'],
  slippage_bps: ['单边滑点', 'bp', 'slippage_bps'],
};
const objectives = {
  pnl: '累计盈亏',
  return_pct: '收益率',
  sharpe: 'Sharpe',
  max_drawdown_pct: '最大回撤',
  profit_factor: '盈亏比',
  win_rate: '胜率',
};
const cell = (raw, text) => ({raw, text});

function readGrid(inputs) {
  const grid = {};
  for (const [key, input] of Object.entries(inputs)) {
    const values = input.value.trim().split(/[\s,，、]+/).filter(Boolean).map(Number);
    if (values.length) grid[key] = values;
  }
  const keys = Object.keys(grid);
  if (!keys.length || keys.length > 2) throw new Error('请选择 1 至 2 个网格参数并填写取值。');
  for (const values of Object.values(grid)) {
    if (values.length < 2 || values.some(v => !Number.isFinite(v))) throw new Error('每个参数至少 2 个有效数字取值。');
  }
  return grid;
}

function scoreText(score, objective) {
  if (!Number.isFinite(score)) return '不可用';
  if (objective === 'max_drawdown_pct') return (score * -1).toFixed(2) + '%';
  if (objective === 'sharpe' || objective === 'profit_factor' || objective === 'win_rate') return score.toFixed(3);
  if (objective === 'return_pct') return score.toFixed(2) + '%';
  return score.toLocaleString();
}

function scenarioLabel(change) {
  const parts = Object.entries(change).map(([key, value]) => `${factors[key][0]} ${value}${factors[key][1]}`);
  return parts.join(' · ') || '原参数';
}

function heatmap(grid, objective) {
  const keys = Object.keys(grid[0].change);
  if (keys.length !== 2) return null;
  const [a, b] = keys;
  const aValues = [...new Set(grid.map(row => row.change[a]))].sort((x, y) => x - y);
  const bValues = [...new Set(grid.map(row => row.change[b]))].sort((x, y) => x - y);
  const rows = bValues.map(bv => aValues.map(av => {
    const row = grid.find(r => r.change[a] === av && r.change[b] === bv);
    return row ? {score: row.score, change: row.change, stats: row.stats} : null;
  }));
  return {a, b, aValues, bValues, rows};
}

export function robustnessPanel({run, el, table, disclosure, yuan, percent, fetchRun, isCurrent}) {
  const content = el('div', 'portfolio-detail-content robustness-panel');
  const root = disclosure('稳健性实验室（双因素网格）', content);
  const status = el('p', 'market-caption');
  status.setAttribute('role', 'status');
  const output = el('div', 'portfolio-detail-content');
  const alive = () => isCurrent() && root.isConnected;
  const path = '/' + run.id + '/robustness';
  let generation = 0;

  const controls = el('form', 'portfolio-detail-content');
  const factorSelect = el('select');
  factorSelect.multiple = true;
  factorSelect.size = 5;
  factorSelect.append(...Object.entries(factors).map(([value, [name]]) => new Option(name, value)));
  const factorField = el('label', 'field', '网格参数（按 Ctrl/Cmd 多选，1–2 个）');
  factorField.append(factorSelect);

  const inputs = {};
  const inputFields = el('div', 'portfolio-fields robustness-grid-fields');
  for (const [key, [title, unit]] of Object.entries(factors)) {
    const label = el('label', 'field', `${title}取值（${unit}）`);
    const input = el('input');
    input.name = key;
    input.placeholder = '2, 5, 10';
    input.autocomplete = 'off';
    inputs[key] = input;
    label.append(input);
    inputFields.append(label);
  }

  const training = el('input');
  training.type = 'number';
  training.min = 20;
  training.value = run.walk_forward ? String(run.walk_forward.training_sessions || '') : '';
  training.name = 'training_sessions';
  const trainingField = el('label', 'field', '训练窗（交易日）');
  trainingField.append(training);

  const testing = el('input');
  testing.type = 'number';
  testing.min = 5;
  testing.value = run.walk_forward ? String(run.walk_forward.test_sessions || '') : '';
  testing.name = 'test_sessions';
  const testingField = el('label', 'field', '验证窗（交易日）');
  testingField.append(testing);

  const objective = el('select');
  objective.append(...Object.entries(objectives).map(([value, name]) => new Option(name, value)));
  objective.value = 'sharpe';
  const objectiveField = el('label', 'field', '选择目标');
  objectiveField.append(objective);

  const minTrades = el('input');
  minTrades.type = 'number';
  minTrades.min = 0;
  minTrades.value = '5';
  minTrades.name = 'min_trades';
  const minTradesField = el('label', 'field', '最少交易数');
  minTradesField.append(minTrades);

  const tail = el('input');
  tail.type = 'number';
  tail.min = 0;
  tail.max = 60;
  tail.value = '';
  tail.placeholder = '可选';
  tail.name = 'truncated_tail_sessions';
  const tailField = el('label', 'field', '截断尾期（交易日）');
  tailField.append(tail);

  const start = el('button', 'button button-accent', '运行稳健性实验');
  start.type = 'submit';
  const actions = el('div', 'workspace-actions');
  actions.append(start);

  controls.append(
    el('p', 'market-caption', '原回测须包含滚动验证区间。在训练期扫描参数网格，按目标选出最优组合后在验证期回测。'),
    factorField, inputFields,
    el('div', 'portfolio-fields', trainingField, testingField, objectiveField, minTradesField, tailField),
    actions
  );
  content.append(controls, status, output);

  factorSelect.addEventListener('change', () => {
    for (const key of Object.keys(factors)) {
      inputFields.children[Object.keys(factors).indexOf(key)].hidden = ![...factorSelect.selectedOptions].some(o => o.value === key);
    }
  });
  factorSelect.dispatchEvent(new Event('change'));

  function announce(message, error = false) {
    status.textContent = message;
    status.dataset.error = String(error);
  }

  function renderHeatmap(data) {
    const map = heatmap(data.grid, data.objective);
    if (!map) return null;
    const {a, b, aValues, bValues, rows} = map;
    const section = el('div', 'portfolio-detail-content robustness-heatmap');
    section.append(el('h4', '', `${factors[a][0]} × ${factors[b][0]} 热力图`));
    const head = [factors[b][0] + '＼' + factors[a][0], ...aValues.map(v => v + factors[a][1])];
    const body = rows.map((row, i) => [bValues[i] + factors[b][1], ...row.map(cell => {
      if (!cell) return cell;
      const selected = JSON.stringify(cell.change) === JSON.stringify(data.selected.change);
      const text = scoreText(cell.score, data.objective);
      return {raw: cell.score, text, className: selected ? 'robustness-selected-cell' : ''};
    })]);
    section.append(table(head, body, 'robustness-heatmap-table'));
    return section;
  }

  function renderGridTable(data) {
    const head = [['参数组合', 'text'], ['目标分', 'number'], ['累计盈亏', 'number'], ['收益率', 'number'], ['回撤', 'number'], ['交易数', 'number']];
    const body = data.grid.map(row => {
      const selected = row.index === data.selected.index;
      return [
        {raw: scenarioLabel(row.change), text: (selected ? '★ ' : '') + scenarioLabel(row.change)},
        cell(row.score, scoreText(row.score, data.objective)),
        cell(row.stats.pnl, yuan(row.stats.pnl)),
        cell(row.stats.return_pct, percent(row.stats.return_pct)),
        cell(row.stats.drawdown_pct, percent(row.stats.drawdown_pct)),
        cell(row.closed, String(row.closed)),
      ];
    });
    return table(head, body, 'robustness-grid-table');
  }

  function render(report) {
    output.replaceChildren();
    const summary = el('div', 'portfolio-detail-content');
    summary.append(
      el('p', 'market-caption', `训练期：${report.training.start} 至 ${report.training.end}（${report.training.sessions} 日）`),
      el('p', 'market-caption', `验证期：${report.testing.start} 至 ${report.testing.end}（${report.testing.sessions} 日）`),
      el('p', 'market-caption', `选择目标：${objectives[report.objective]} · 最优组合：${scenarioLabel(report.selected.change)}`)
    );
    const heat = renderHeatmap(report);
    const gridTable = renderGridTable(report);
    const testSummary = el('div', 'portfolio-detail-content');
    testSummary.append(
      el('h4', '', '验证期结果'),
      el('p', 'market-caption', `累计盈亏 ${yuan(report.test_stats.pnl)} · 收益率 ${percent(report.test_stats.return_pct)} · 最大回撤 ${percent(report.test_stats.drawdown_pct)}`)
    );
    if (report.truncated_check) {
      testSummary.append(el('p', 'market-caption',
        `截断最后 ${report.truncated_check.tail_sessions} 日复跑：收益率 ${percent(report.truncated_check.truncated_return_pct)}，` +
        `与完整验证期差异 ${percent(report.truncated_check.return_delta_pct)}。`));
    }
    output.append(summary, heat, gridTable, testSummary);
  }

  async function submit(event) {
    event.preventDefault();
    const gen = ++generation;
    try {
      const selected = [...factorSelect.selectedOptions].map(o => o.value);
      if (selected.length < 1 || selected.length > 2) throw new Error('请选择 1 至 2 个网格参数。');
      const grid = {};
      for (const key of selected) {
        const values = inputs[key].value.trim().split(/[\s,，、]+/).filter(Boolean).map(Number);
        if (values.length < 2 || values.some(v => !Number.isFinite(v))) throw new Error(`${factors[key][0]} 至少填 2 个数字。`);
        grid[key] = values;
      }
      const payload = {
        grid,
        training_sessions: Number(training.value),
        test_sessions: Number(testing.value),
        objective: objective.value,
        min_trades: Number(minTrades.value),
      };
      if (tail.value) payload.truncated_tail_sessions = Number(tail.value);
      announce('正在运行稳健性实验…');
      const report = await fetchRun(path, {body: payload});
      if (gen !== generation || !alive()) return;
      render(report);
      announce('稳健性实验完成。');
    } catch (error) {
      if (gen !== generation || !alive()) return;
      announce(error.message, true);
    }
  }

  controls.addEventListener('submit', submit);
  return root;
}
