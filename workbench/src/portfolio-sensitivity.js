import {runTime} from './research-state.js';
import {replaceSelectOptions} from './select-control.js';
import {displayTicker} from './state.js';

const factors = {
  hold_sessions: ['最长持有', '个交易日'],
  position_pct: ['单笔仓位', '%'],
  min_rvol: ['最低量比', '倍'],
  commission_multiple: ['佣金', '倍'],
  slippage_bps: ['单边滑点', 'bp'],
};
const periods = {full: '全区间', validation: '滚动验证期'};
const cell = (raw, text) => ({raw, text});
const level = (key, value) => value == null ? '未限定' : value + ' ' + factors[key][1];
const coverageName = strict => strict ? '全部成分行情齐备后排名' : '按可评标的排名';
const scenarioName = change => {
  const [key] = Object.keys(change);
  if (key === 'complete_ranking') return coverageName(change[key]);
  return key ? factors[key][0] + ' ' + level(key, change[key]) : '原参数';
};

function readLevels(inputs) {
  const levels = {};
  for (const [key, input] of Object.entries(inputs)) {
    const values = input.value.trim().split(/[\s,，、]+/).filter(Boolean);
    if (!values.length) continue;
    if (values.some(value => !/^\d*\.?\d+$/.test(value) || !Number.isFinite(Number(value)))) {
      input.focus();
      throw new Error(factors[key][0] + '须填写数字，多个取值用逗号分隔。');
    }
    levels[key] = values.map(Number);
  }
  return levels;
}

export function sensitivityPanel({run, el, fetchRun, isCurrent, table, stockLink, trades, disclosure, yuan, percent}) {
  const content = el('div', 'portfolio-detail-content sensitivity-panel');
  const root = disclosure('参数、成本与个股归因', content);
  const variants = {top: run.groups?.length ? '各板块同日第一名' : '样本同日第一名', all: '全部入选标的'};
  const status = el('p', 'market-caption');
  status.setAttribute('role', 'status');
  const archive = el('select');
  const archiveField = el('label', 'field', '已保存的检验');
  archiveField.hidden = true;
  archiveField.append(archive);
  const output = el('div', 'portfolio-detail-content');
  const alive = () => isCurrent() && root.isConnected;
  const path = '/' + run.id + '/sensitivity';
  let generation = 0, edits = 0, loaded = false, history = [];

  const controls = el('form', 'portfolio-detail-content');
  controls.addEventListener('input', () => { edits++; });
  const scope = el('div', 'strategy-version-bar');
  const inputs = {};
  function picker(label, choices) {
    const field = el('label', 'field', label);
    const select = el('select');
    select.append(...Object.entries(choices).map(([value, name]) => new Option(name, value)));
    field.append(select);
    scope.append(field);
    return select;
  }
  const variant = picker('检验规则', run.definition
    ? {[run.definition.spec.variant]: variants[run.definition.spec.variant]} : variants);
  const period = picker('检验区间', run.walk_forward ? periods : {full: periods.full});
  const coverageField = el('label', 'portfolio-walk-toggle');
  const coverage = el('input', 'preference-switch');
  coverage.type = 'checkbox';
  coverage.setAttribute('role', 'switch');
  coverageField.append(coverage, document.createTextNode('同时对照「' + coverageName(!run.ranking_policy) + '」'));
  function syncCoverage() {
    coverageField.hidden = coverage.disabled = variant.value !== 'top';
    if (coverage.disabled) coverage.checked = false;
  }
  variant.addEventListener('change', syncCoverage);
  syncCoverage();
  const fields = el('div', 'portfolio-fields sensitivity-fields');
  const rules = run.rules;
  const base = {hold_sessions: rules.hold_sessions, position_pct: rules.position_pct,
    min_rvol: run.definition?.spec.plan.criteria.min_rvol, commission_multiple: 1, slippage_bps: rules.slippage_bps};
  for (const [key, [title]] of Object.entries(factors)) {
    const label = el('label', 'field', title);
    const hint = el('small', 'market-caption', '原值 ' + level(key, base[key]));
    const input = el('input');
    input.name = key;
    input.setAttribute('aria-label', title + '检验值');
    input.placeholder = '可留空';
    input.autocomplete = 'off';
    input.maxLength = 90;
    inputs[key] = input;
    label.append(input, hint); fields.append(label);
  }
  inputs.hold_sessions.value = String(rules.hold_sessions === 1 ? 2 : 1);
  inputs.position_pct.value = String(rules.position_pct === 1 ? 2 : Math.max(1, Math.floor(rules.position_pct / 2)));
  inputs.commission_multiple.value = rules.minimum_commission <= 500000 &&
    [rules.buy_bps, rules.sell_bps + rules.sell_tax_bps].every(rate => rate * 2 + rules.transfer_bps + rules.slippage_bps < 10000)
    ? '2' : '0.5';
  const start = el('button', 'button button-accent', '运行检验');
  start.type = 'submit';
  const actions = el('div', 'workspace-actions');
  actions.append(start, coverageField);
  controls.append(scope, el('p', 'market-caption', '每次只改变一个参数。多个取值用逗号分隔，留空沿用原值。佣金倍数同时调整买卖费率和最低佣金。'),
    fields, actions);
  content.append(controls, archiveField, status, output);

  function chooseArchive(id) {
    const options = history.map(item => {
      const levels = Object.keys(factors).filter(key => item.config.levels[key]).map(key =>
        factors[key][0] + ' ' + item.config.levels[key].join('／') + ' ' + factors[key][1]);
      if (item.config.compare_coverage) levels.push('行情完整性');
      return new Option([runTime(item.created), variants[item.config.variant], periods[item.config.period],
        ...levels].join(' · '), item.id);
    });
    replaceSelectOptions(archive, ...options);
    archive.value = id;
    archiveField.hidden = !options.length;
  }

  function render(study, restoreInputs) {
    if (restoreInputs) {
      variant.value = study.config.variant;
      period.value = study.config.period;
      syncCoverage(); coverage.checked = Boolean(study.config.compare_coverage);
      for (const [key, input] of Object.entries(inputs)) input.value = (study.config.levels[key] || []).join('，');
    }
    const detail = el('section', 'portfolio-detail-content sensitivity-detail');
    const buttons = [];
    const baseline = study.scenarios[0];
    function select(row) {
      for (const [i, button] of buttons.entries()) button.setAttribute('aria-pressed', String(row.index === i));
      detail.replaceChildren(el('h4', '', scenarioName(row.change) + ' · 个股归因'));
      if (row.unavailable) {
        detail.append(el('p', 'market-caption', row.unavailable)); return;
      }
      const costs = row.costs;
      const accounting = el('dl', 'strategy-rule-grid sensitivity-costs');
      for (const [key, title] of Object.entries({commission: '佣金', transfer: '过户费', tax: '印花税', slippage: '滑点'})) {
        const group = el('div'); group.append(el('dt', '', title), el('dd', '', yuan(costs[key]))); accounting.append(group);
      }
      detail.append(accounting);
      if (row.incomplete_rank_days != null) {
        detail.append(el('p', 'market-caption', row.incomplete_rank_days
          ? '有 ' + row.incomplete_rank_days + ' 个交易日存在待核对的板块名次。逐笔明细可查看日期和成分。'
          : '区间内各次排名所需的成分行情均已齐备。'));
      }
      if (row.stocks.length) {
        detail.append(table(['股票', ['成交（买／卖）', 'number'], ['已实现', 'number'], ['未实现', 'number'],
          ['净盈亏', 'number'], ['收益贡献', 'number'], ['交易成本', 'number'], ['期末股数', 'number'], '估值收盘日'],
        row.stocks.map(stock => [stockLink(run, stock.symbol), cell(stock.buys + stock.sells, stock.buys + '／' + stock.sells),
          cell(stock.realized, yuan(stock.realized)), cell(stock.unrealized, yuan(stock.unrealized)), cell(stock.net, yuan(stock.net)),
          cell(stock.contribution_pp, stock.contribution_pp.toFixed(3) + ' 个百分点'), cell(stock.fees, yuan(stock.fees)),
          stock.quantity, stock.mark_date || '—']), '检验个股归因'));
        if (row.largest_share_pct != null) {
          const largest = row.stocks[0];
          detail.append(el('p', 'market-caption', (run.names[largest.symbol] || largest.symbol) + ' 占各股绝对盈亏合计的 '
            + percent(row.largest_share_pct) + '。'));
        }
      } else detail.append(el('p', 'market-caption', '本情景没有成交。'));
      const trace = el('button', 'button', '查看逐笔成交与未成交原因');
      const trail = el('div');
      trace.type = 'button';
      trace.addEventListener('click', async () => {
        trace.disabled = true;
        try {
          const data = await fetchRun(path + '/' + study.id + '/trace/' + row.index, {body: {}});
          if (!alive() || !trail.isConnected) return;
          trail.replaceChildren(trades(run, data, scenarioName(row.change) + '检验'));
          const gaps = Object.entries(data.rank_gaps || {}).flatMap(([day, groups]) => Object.entries(groups)
            .map(([group, symbols]) => [day, group, symbols.map(symbol =>
              [run.names[symbol], displayTicker(symbol)].filter(Boolean).join(' · ')).join('、')]));
          if (gaps.length) trail.append(table([['交易日', 'date'], '板块', '待核对成分'], gaps, '排名缺口明细'));
          trace.hidden = true;
        } catch (error) {
          if (alive() && trail.isConnected) trail.textContent = error.message;
        } finally { trace.disabled = false; }
      });
      const more = el('div', 'workspace-actions'); more.append(trace); detail.append(more, trail);
    }
    const rows = study.scenarios.map(row => {
      const name = scenarioName(row.change);
      const pick = el('button', 'market-link', name);
      pick.type = 'button'; pick.addEventListener('click', () => select(row)); buttons.push(pick);
      if (row.unavailable) return [pick, '资料不足', '—', '—', '—', '—', '—', '—'];
      const stats = row.stats, delta = stats.pnl - baseline.stats.pnl;
      return [pick, cell(stats.buys + stats.sells, stats.buys + '／' + stats.sells), cell(stats.pnl, yuan(stats.pnl)),
        cell(delta, yuan(delta)), cell(stats.return_pct, percent(stats.return_pct)), cell(row.drawdown, yuan(row.drawdown)),
        cell(stats.drawdown_pct, percent(stats.drawdown_pct)), cell(stats.fees, yuan(stats.fees))];
    });
    const verify = el('button', 'button', '复跑本次检验');
    verify.type = 'button';
    const message = el('p', 'market-caption'); message.setAttribute('role', 'status');
    verify.addEventListener('click', async () => {
      verify.disabled = true; message.textContent = '正在使用归档行情复跑…';
      try {
        const result = await fetchRun(path + '/' + study.id + '/verify', {body: {}});
        if (alive() && message.isConnected) message.textContent = result.verified ? '全部情景复跑一致。' : '复跑与归档有差异。';
      } catch (error) {
        if (alive() && message.isConnected) message.textContent = error.message;
      } finally { verify.disabled = false; }
    });
    const header = el('div', 'portfolio-heading');
    header.append(el('h3', '', '情景对比'), verify);
    const context = [variants[study.config.variant], ...(study.config.variant === 'top' ? [coverageName(run.ranking_policy)] : []),
      periods[study.config.period], study.start + ' 至 ' + study.end, '起始资金 ' + yuan(study.capital),
      '深证 A 指 ' + percent(study.benchmark_pct)];
    output.replaceChildren(header, el('p', 'market-caption', context.join(' · ')), message,
      table(['情景', ['买／卖', 'number'], ['净盈亏', 'number'], ['较原参数', 'number'], ['收益率', 'number'],
        ['最大回撤额', 'number'], ['最大回撤率', 'number'], ['总成本', 'number']], rows, '参数与成本情景对比'), detail);
    select(baseline);
  }

  async function loadArchive(id, initialEdits = edits) {
    const token = ++generation;
    output.replaceChildren();
    status.textContent = '正在读取检验…';
    try {
      const data = await fetchRun(path + '/' + id);
      if (alive() && token === generation) { render(data, edits === initialEdits); status.textContent = ''; }
    } catch (error) {
      if (alive() && token === generation) status.textContent = error.message;
    }
  }
  archive.addEventListener('change', () => loadArchive(archive.value));
  root.addEventListener('toggle', async () => {
    if (!root.open || loaded || !alive()) return;
    loaded = true;
    const token = ++generation;
    const initialEdits = edits;
    try {
      const records = await fetchRun(path);
      if (!alive() || token !== generation) return;
      history = records;
      if (history.length) { chooseArchive(history[0].id); await loadArchive(history[0].id, initialEdits); }
    } catch (error) {
      if (alive() && token === generation) { loaded = false; status.textContent = error.message; }
    }
  });
  controls.addEventListener('submit', async event => {
    event.preventDefault();
    let levels;
    try { levels = readLevels(inputs); } catch (error) { status.textContent = error.message; return; }
    const token = ++generation;
    const initialEdits = edits;
    start.disabled = archive.disabled = true;
    status.textContent = '正在按相同行情重算信号、成交和净值…';
    try {
      const data = await fetchRun(path, {body: {variant: variant.value, period: period.value, levels, compare_coverage: coverage.checked}});
      if (!alive() || token !== generation) return;
      render(data, edits === initialEdits);
      history = [{id: data.id, created: data.created, config: data.config}, ...history.filter(item => item.id !== data.id)];
      chooseArchive(data.id); status.textContent = '检验已保存。';
      try {
        const records = await fetchRun(path);
        if (alive() && token === generation) { history = records; chooseArchive(data.id); }
      } catch {
        if (alive() && token === generation) status.textContent = '本次检验已保存。暂时无法刷新历史列表。';
      }
    } catch (error) {
      if (alive() && token === generation) status.textContent = error.message;
    } finally { start.disabled = archive.disabled = false; }
  });
  return root;
}
