import {clientId} from './tracking.js';
import {displayTicker} from './state.js';
import {replaceSelectOptions} from './select-control.js';
import {runTime} from './research-state.js';
import {makeSortable, setSortValues} from './table-sort.js';
import {createStrategyLibrary, ruleChanges, versionLabel, versionRef} from './strategy-library.js';
import {orderRiskDetail} from './order-risk.js';
import {sensitivityPanel} from './portfolio-sensitivity.js';
import {robustnessPanel} from './portfolio-robustness.js';
import {riskAnalysisPanel, kronosForecastPanel} from './portfolio-quant-tools.js';
import {createPortfolioPerformance} from './portfolio-performance.js';
import {createStockCapsulePicker, symbolResolve, symbolSearch} from './stock-capsules.js';
import { $, el } from './dom.js';
import { money } from './format.js';

const variants = {all: '原规则 · 所有确认信号', top: '集中度限制 · 同日只取第一'};
const calendar = new Intl.DateTimeFormat('sv-SE', {timeZone: 'Asia/Shanghai'});
const yuan = cents => money.format(cents / 100);
const percent = value => `${value.toFixed(2)}%`;
const parseSymbols = text => text.trim().split(/[\s,，、]+/).filter(Boolean);
const sortCell = (raw, text) => ({raw, text});

async function request(account, path = '', {body, create = false} = {}) {
  const client = clientId(create);
  if (!client) return [];
  const headers = {'X-FireWatch-Client': client};
  if (body) headers['Content-Type'] = 'application/json';
  const response = await fetch(`/api/research/portfolio-backtests${path}?${new URLSearchParams({account})}`, {
    method: body ? 'POST' : 'GET', headers, body: body ? JSON.stringify(body) : undefined,
    signal: AbortSignal.timeout(body ? 120000 : 15000),
  });
  const data = await response.json();
  if (!response.ok) {
    const error = new Error(typeof data.detail === 'string' ? data.detail : '回测请求未完成。');
    error.status = response.status;
    throw error;
  }
  return data;
}

export function createPortfolioBacktest({account, openStock, connectPaper, openResearch}) {
  const form = $('portfolio-form');
  const fields = form.elements;
  const accIdOf = () => typeof account === 'function' ? account().id : account;
  const searchSymbols = q => symbolSearch(accIdOf(), q);
  const resolveSymbols = text => symbolResolve(accIdOf(), text);
  const today = Date.now();
  fields.start.value = calendar.format(new Date(today - 32 * 86400000));
  fields.end.value = calendar.format(new Date(today - 86400000));
  fields.end.max = calendar.format(new Date(today));

  const results = $('portfolio-results');
  const historyList = $('portfolio-history');
  const submit = form.querySelector('button[type="submit"]');
  const advanced = $('portfolio-advanced');
  const conceptPanel = $('portfolio-concepts');
  const conceptRows = $('portfolio-concept-rows');
  const conceptAdd = $('portfolio-concept-add');
  const boardQuery = $('portfolio-board-query');
  const boardFeedback = $('portfolio-board-feedback');
  const boardMatches = $('portfolio-board-matches');
  const walkFields = $('portfolio-walk-fields');
  const sortByRun = new Map();
  let owner, revision = 0, boardSearchId = 0, tableSorts;
  const performanceReport = createPortfolioPerformance({table, disclosure, yuan, percent});
  const library = createStrategyLibrary({account, request, el, openResearch,
    onSelect(item, applySample) {
      const strict = fields.require_complete_ranking;
      if (item) strict.checked = item.spec.require_complete_ranking;
      else if (strict.disabled) strict.checked = strict.defaultChecked;
      strict.disabled = Boolean(item);
      if (item?.source && (applySample === 'research' || (applySample && !conceptRows.childElementCount && !fields.symbols.value.trim()))) {
        conceptRows.replaceChildren(); clearSearch();
        fields.symbols.value = item.source.symbols.map(displayTicker).join(' ');
        void samplePicker.setText(fields.symbols.value);
        fields.label.value = item.name;
        updateGroupControls();
      }
      updateAdvancedSelection();
    },
    onVersions() {
      const picker = results.querySelector('[data-compare-version]');
      if (picker) library.populate(picker, picker.value, '选择对照版本');
    },
  });

  function announce(message, error = false) {
    const status = $('portfolio-status');
    status.textContent = message;
    status.hidden = !message;
    status.dataset.error = String(error);
  }

  function updateOptions(history, selected = '') {
    const options = [new Option('选择回测记录', '')];
    options.push(...history.map(run => new Option([run.label || 'A 股样本', run.strategy_label,
      run.start + ' 至 ' + run.end].filter(Boolean).join(' · '), run.id)));
    replaceSelectOptions(historyList, ...options);
    historyList.value = selected;
    $('portfolio-history-field').hidden = !history.length;
  }

  function updateAdvancedSelection() {
    const groups = conceptRows.childElementCount;
    const file = fields.dataset.files[0];
    const labels = [];
    if (groups) labels.push(`${groups} 个概念板块`);
    if (fields.require_complete_ranking.checked) labels.push('完整成分排名');
    if (fields.walk_enabled.checked) labels.push('滚动验证');
    if (file) labels.push(file.name);
    $('portfolio-advanced-selection').textContent = labels.join(' · ');
  }

  function updateGroupControls() {
    const count = conceptRows.childElementCount;
    $('portfolio-symbol-field').hidden = fields.symbols.disabled = count > 0;
    samplePicker.setDisabled(count > 0);
    conceptAdd.disabled = count >= 20;
    conceptPanel.querySelector('summary').textContent = count ? `概念板块（${count} 组）` : '按概念板块分组';
    updateAdvancedSelection();
  }

  const samplePicker = createStockCapsulePicker({
    box: $('portfolio-symbols-box'), input: $('portfolio-symbols-input'),
    hiddenInput: fields.symbols, suggestBox: $('portfolio-symbols-suggest'),
    search: searchSymbols, resolve: resolveSymbols,
    defaultHint: '点选候选胶囊加入标的；全部移除时回测使用本账户 A 股自选',
  });

  function addGroup(group = {}) {
    const existing = [...conceptRows.children].find(row => group.catalog_board
      ? row.dataset.catalogBoard === group.catalog_board : group.name && !row.dataset.catalogBoard && row.dataset.catalogName === group.name);
    if (!existing && conceptRows.childElementCount >= 20) {
      announce('每次回测最多添加 20 个概念板块。', true);
      return;
    }
    const row = el('div', 'portfolio-concept-row');
    const remove = el('button', 'button', '移除');
    remove.type = 'button';
    let groupPicker = null;
    remove.addEventListener('click', () => {
      groupPicker?.destroy();
      row.remove();
      updateGroupControls();
      (group.catalog_board ? boardQuery : conceptAdd).focus();
    });
    if (group.catalog_board) {
      row.classList.add('portfolio-archived-group');
      row.dataset.catalogBoard = group.catalog_board;
      const label = el('div');
      label.append(el('strong', '', group.name), el('p', 'market-caption', '逐日归档成分 · ' + group.catalog_board));
      remove.setAttribute('aria-label', '移除' + group.name);
      row.append(label, remove);
      if (existing) existing.replaceWith(row);
      else conceptRows.append(row);
      updateGroupControls();
      advanced.open = conceptPanel.open = true;
      remove.focus();
      return;
    }
    const name = el('input');
    name.required = true;
    name.maxLength = 80;
    name.placeholder = '例如：港口';
    name.dataset.groupName = '';
    name.value = group.name ?? '';
    const codes = el('input');
    codes.type = 'hidden';
    codes.dataset.groupSymbols = '';
    const typeInput = el('input');
    typeInput.type = 'text';
    typeInput.placeholder = '输入成分股名称搜索…';
    typeInput.autocomplete = 'off';
    const box = el('div', 'stock-capsule-box');
    box.append(typeInput);
    const suggest = el('div', 'stock-suggest-list');
    suggest.hidden = true;
    const status = el('p', 'stock-capsule-status', '成分股以胶囊展示');
    const nameField = el('label', 'field', '板块名称');
    const codesField = el('div', 'field');
    codesField.append(el('label', '', 'A 股成分股名称（可多选）'), box, codes, suggest, status);
    nameField.append(name);
    groupPicker = createStockCapsulePicker({
      box, input: typeInput, hiddenInput: codes, suggestBox: suggest,
      search: searchSymbols, resolve: resolveSymbols,
      defaultHint: '点选候选加入成分股胶囊',
    });
    if ((group.symbols ?? []).length) void groupPicker.setText(group.symbols.join(' '));
    row.append(nameField, codesField, remove);
    if (group.as_of) {
      row.dataset.catalogName = group.name;
      row.dataset.asOf = group.as_of;
      if (group.observed_at) row.dataset.observedAt = group.observed_at;
      const source = el('p', 'market-caption', `固定目录成分 · ${runTime(group.observed_at) || group.as_of} · ${group.symbols.length} 只`);
      function edited() {
        delete row.dataset.catalogName;
        delete row.dataset.asOf;
        delete row.dataset.observedAt;
        source.textContent = '手工指定的固定成分';
      }
      name.addEventListener('input', edited, {once: true});
      codes.addEventListener('input', edited, {once: true});
      row.append(source);
    }
    if (existing) existing.replaceWith(row);
    else conceptRows.append(row);
    updateGroupControls();
    advanced.open = conceptPanel.open = true;
    name.focus();
  }

  conceptAdd.addEventListener('click', () => addGroup());

  function clearSearch() {
    boardSearchId++;
    boardMatches.replaceChildren();
    boardMatches.hidden = boardFeedback.hidden = true;
  }

  async function searchBoards() {
    if (!fields.start.reportValidity()) return;
    clearSearch();
    const token = boardSearchId;
    const params = new URLSearchParams({market: 'CN', kind: 'gn', session_start: fields.start.value, q: boardQuery.value.trim(), limit: '12'});
    boardFeedback.hidden = false;
    boardFeedback.textContent = '正在读取历史目录…';
    try {
      const response = await fetch('/api/catalog/boards?' + params, {signal: AbortSignal.timeout(10000)});
      const data = await response.json();
      if (!response.ok) throw new Error(typeof data.detail === 'string' ? data.detail : '历史目录读取失败，请重试。');
      if (token !== boardSearchId) return;
      boardFeedback.textContent = !data.total ? `${data.as_of} 收盘前没有匹配的概念记录。${data.first_observed ? '最早归档于 ' + runTime(data.first_observed) + '。' : ''}`
        : `截至 ${data.as_of} 收盘 · ${data.total} 个匹配${data.total > data.rows.length ? '，请细化名称查看更多' : ''}`;
      for (const board of data.rows) {
        const item = el('li');
        const pick = el('button', 'button', `${board.name} · ${board.count} 只`);
        pick.type = 'button';
        pick.addEventListener('click', () => { clearSearch(); addGroup({catalog_board: board.id, name: board.name}); });
        item.append(pick);
        boardMatches.append(item);
      }
      boardMatches.hidden = !data.rows.length;
    } catch (error) {
      if (token === boardSearchId) boardFeedback.textContent = error.message || '历史目录读取失败，请重试。';
    }
  }
  $('portfolio-board-search').addEventListener('click', searchBoards);
  boardQuery.addEventListener('input', clearSearch);
  fields.start.addEventListener('input', clearSearch);
  boardQuery.addEventListener('keydown', event => {
    if (event.key === 'Enter' && !event.isComposing) { event.preventDefault(); searchBoards(); }
  });

  function updateWalkControls() {
    const enabled = fields.walk_enabled.checked;
    walkFields.hidden = !enabled;
    fields.training_sessions.disabled = fields.test_sessions.disabled = !enabled;
    submit.textContent = enabled ? '运行回测与滚动验证' : '运行两版回测';
    updateAdvancedSelection();
  }

  fields.walk_enabled.addEventListener('change', updateWalkControls);
  fields.require_complete_ranking.addEventListener('change', updateAdvancedSelection);
  fields.dataset.addEventListener('change', updateAdvancedSelection);
  form.addEventListener('invalid', (event) => {
    // A user may collapse the panel after editing a field. Reveal its validation error.
    for (let details = event.target.closest('details'); details; details = details.parentElement.closest('details')) {
      details.open = true;
    }
  }, true);

  function table(headers, rows, caption) {
    const wrapper = el('div', 'portfolio-table-wrap');
    wrapper.tabIndex = 0;
    wrapper.setAttribute('role', 'region');
    wrapper.setAttribute('aria-label', caption);
    const table = el('table');
    table.append(el('caption', 'sr-only', caption));
    const head = table.createTHead().insertRow();
    const columns = headers.map((header, index) => {
      const [label, type = 'text', first] = Array.isArray(header) ? header : [header];
      const th = el('th', '', label);
      th.scope = 'col';
      head.append(th);
      return {key: String(index), type, first};
    });
    const tbody = table.createTBody();
    for (const values of rows) {
      const row = tbody.insertRow();
      const raw = values.map(value => {
        const rendered = Object.hasOwn(value ?? {}, 'raw') ? value : null;
        const text = rendered ? rendered.text : value;
        const cell = row.insertCell();
        if (text instanceof Node) cell.append(text);
        else cell.textContent = text;
        return rendered ? rendered.raw : text instanceof Node ? cell.textContent : text;
      });
      setSortValues(row, raw);
    }
    let order = tableSorts.get(caption);
    if (!order) tableSorts.set(caption, order = {});
    makeSortable(table, columns, order);
    wrapper.append(table);
    return wrapper;
  }

  function disclosure(title, content) {
    const node = el('details', 'portfolio-details');
    node.append(el('summary', '', title), content);
    return node;
  }

  function stockLink(run, symbol) {
    const code = displayTicker(symbol);
    const name = run.names[symbol];
    const link = el('button', 'market-link', !name || name === symbol ? code : `${name} · ${code}`);
    link.type = 'button';
    link.addEventListener('click', () => openStock(symbol));
    return link;
  }

  function resultTable(arms, captionFor, title) {
    return table(['策略', ['成交总数（买／卖）', 'number'], ['净盈亏', 'number'], ['收益率', 'number'],
      ['最大回撤', 'number'], ['总成本', 'number'], ['期末持仓', 'number']],
    arms.map(({id, stats}) => [captionFor[id], sortCell(stats.buys + stats.sells, `${stats.buys}／${stats.sells}`),
      sortCell(stats.pnl, yuan(stats.pnl)), sortCell(stats.return_pct, percent(stats.return_pct)),
      sortCell(stats.drawdown_pct, percent(stats.drawdown_pct)), sortCell(stats.fees, yuan(stats.fees)),
      sortCell(stats.open_positions, `${stats.open_positions} 只`)]), title);
  }

  function versionComparison(run) {
    const panel = el('div', 'portfolio-detail-content');
    const controls = el('div', 'strategy-version-bar');
    const candidate = el('select');
    candidate.dataset.compareVersion = '';
    library.populate(candidate, '', '选择对照版本');
    const target = el('label', 'field', '对照策略版本');
    target.append(candidate);
    const baseline = el('select');
    if (!run.definition) {
      baseline.append(new Option('同日第一名', 'top'), new Option('全部入选标的', 'all'));
      const label = el('label', 'field', '原回测规则');
      label.append(baseline); controls.append(label);
    }
    const compare = el('button', 'button', '使用本次快照对比');
    compare.type = 'button';
    const feedback = el('p', 'market-caption');
    feedback.setAttribute('role', 'status');
    const message = () => { feedback.textContent = library.versions.length
      ? '沿用本次行情、成分、日期和起始资金，结果会保存到回测历史。' : '先保存一个策略版本，即可使用这份行情对比。'; };
    message();
    candidate.addEventListener('change', message);
    compare.addEventListener('click', async () => {
      if (submit.disabled) return;
      const item = library.selected(candidate.value);
      if (!item) { feedback.textContent = '请选择要对比的策略版本。'; candidate.focus(); return; }
      const id = owner, token = ++revision;
      const variant = run.definition?.spec.variant ?? baseline.value;
      compare.disabled = true; feedback.textContent = '正在使用同一份冻结行情回测…';
      try {
        const next = await request(id, '/' + run.id + '/compare-version',
          {body: {definition: versionRef(item), baseline_variant: variant}, create: true});
        if (token !== revision || account()?.id !== id) return;
        render(next); announce('版本对比已保存。');
        const history = await request(id);
        if (token === revision) updateOptions(history, next.id);
      } catch (error) {
        if (token === revision) { feedback.textContent = error.message; announce(error.message, true); }
      } finally { compare.disabled = false; }
    });
    controls.append(target, compare); panel.append(controls, feedback);
    return disclosure('用这份行情比较策略版本', panel);
  }

  function groupRank(record) {
    const groups = Object.entries(record.group_ranks ?? {});
    const ranks = groups.map(([, rank]) => rank).filter(Number.isFinite);
    const labels = groups.map(([group, rank]) => `${group} 第 ${rank} 名`);
    if (record.pending_groups?.length) labels.push(`${record.pending_groups.join('、')}待核对`);
    return sortCell(ranks.length ? Math.min(...ranks) : null, labels.join(' · ') || '—');
  }

  function factorCell(factors, key, suffix = '') {
    const value = factors?.[key];
    return sortCell(value, Number.isFinite(value) ? value.toFixed(2) + suffix : '—');
  }

  function signalTable(run, confirmed, grouped) {
    const template = run.definition?.spec?.strategy?.template ?? 'breakout';
    if (template !== 'breakout') {
      return table([['信号日', 'date'], '标的', ['总排名', 'number', 'asc'], '入场依据', ['RSI14', 'number'],
        ['DIF', 'number'], ['BOLL下轨', 'number'], ['ATR%', 'number'], ['ROC20%', 'number'], ['量比', 'number'],
        ...(grouped ? [['板块最佳名次', 'number', 'asc']] : [])],
      confirmed.map(row => [row.date, stockLink(run, row.symbol), row.rank, row.signal_reason || '—',
        factorCell(row.factors, 'strategy_rsi'), factorCell(row.factors, 'strategy_macd_dif'),
        factorCell(row.factors, 'strategy_boll_lower'), factorCell(row.factors, 'atr14_pct', '%'),
        factorCell(row.factors, 'roc20', '%'), factorCell(row.factors, 'rvol20', ' 倍'),
        ...(grouped ? [groupRank(row)] : [])]), '策略模板信号与因子');
    }
    return table([['信号日', 'date'], '标的', ['总排名', 'number', 'asc'], ['收盘', 'number'], ['突破位', 'number'], ['量比', 'number'],
      ...(grouped ? [['板块最佳名次', 'number', 'asc']] : [])],
    confirmed.map(row => [row.date, stockLink(run, row.symbol), row.rank, sortCell(row.close, row.close.toFixed(2)),
      sortCell(row.prior_high, row.prior_high.toFixed(2)), sortCell(row.rvol, `${row.rvol.toFixed(2)} 倍`),
      ...(grouped ? [groupRank(row)] : [])]), '确认放量突破信号');
  }

  function factorGuide(run) {
    if (!run.factor_catalog) return null;
    const content = el('div', 'portfolio-detail-content');
    const groups = Object.groupBy(run.factor_catalog, factor => factor.group);
    for (const [group, factors] of Object.entries(groups)) {
      content.append(el('h3', '', group), table(['指标 / 因子', '单位', '计算口径'],
        factors.map(factor => [factor.label, factor.unit, factor.description]), `${group}指标与因子`));
    }
    return disclosure(`指标与因子字典（${run.factor_catalog.length} 项）`, content);
  }

  function trades(run, variant, label) {
    const grouped = Boolean(run.groups?.length);
    const rankHeader = grouped ? [['板块最佳名次', 'number', 'asc']] : [];
    const fillRisk = variant.fills.some(row => row.risk);
    const skipRisk = variant.decisions.some(row => row.risk);
    const riskCell = row => sortCell(row.risk?.approved_quantity, orderRiskDetail(el, row.risk));
    const content = el('div', 'portfolio-detail-content');
    content.append(el('p', 'market-caption', `策略版本 ${variant.strategy_version.slice(0, 12)}`));
    if (variant.fills.length) content.append(table(
      [['成交日', 'date'], '标的', '方向', ['股数', 'number'], ['开盘价', 'number'],
        ['成本', 'number'], ['已实现盈亏', 'number'], '依据', ...rankHeader, ...(fillRisk ? [['风控核准', 'number']] : [])],
      variant.fills.map(fill => [fill.date, stockLink(run, fill.symbol), fill.side === 'buy' ? '买入' : '卖出', fill.quantity,
        sortCell(fill.price, fill.price.toFixed(2)), sortCell(fill.fees, yuan(fill.fees)),
        sortCell(fill.realized, fill.realized == null ? '—' : yuan(fill.realized)),
        sortCell(fill.reason, `${fill.reason} · ${fill.signal_date} 第 ${fill.rank} 名`),
        ...(grouped ? [groupRank(fill)] : []), ...(fillRisk ? [riskCell(fill)] : [])]), `${label}成交`));
    else content.append(el('p', 'market-caption', '这段区间没有成交。'));
    if (variant.decisions.length) content.append(table(
      [['日期', 'date'], '标的', ['总排名', 'number', 'asc'], '未成交原因', ...rankHeader, ...(skipRisk ? [['风控核准', 'number']] : [])],
      variant.decisions.map(row => [row.date, stockLink(run, row.symbol), row.rank ?? '—', row.reason,
        ...(grouped ? [groupRank(row)] : []), ...(skipRisk ? [riskCell(row)] : [])]), `${label}未成交记录`));
    return content;
  }

  function renderWalkForward(run, captions) {
    const walk = run.walk_forward;
    const labels = {...captions, walk: '每轮按训练结果选规则'};
    const section = el('section', 'portfolio-walk-result');
    const first = walk.folds[0], last = walk.folds.at(-1);
    section.append(el('h3', '', '滚动样本外验证'), el('p', 'market-caption',
      `${first.test_start} 至 ${last.test_end} · ${walk.folds.length} 轮 · 验证期深证 A 指 ${percent(walk.benchmark_pct)}`));
    if (!run.groups?.length || run.groups.some(group => !group.as_of)) {
      section.append(el('p', 'market-caption', '部分固定样本缺少成分日期。'));
    }
    section.append(resultTable([walk.selected, ...walk.alternatives], labels, '同一验证区间对比'));
    const rounds = table([['训练区间（起日）', 'date'], ['原规则净盈亏', 'number'], ['原规则回撤', 'number'],
      ['集中度规则净盈亏', 'number'], ['集中度规则回撤', 'number'], '选中规则',
      ['验证区间（起日）', 'date'], ['验证净盈亏', 'number'], ['验证收益率', 'number']],
    walk.folds.map(row => [sortCell(row.training_start, `${row.training_start} 至 ${row.training_end}`),
      sortCell(row.training.all.pnl, yuan(row.training.all.pnl)), sortCell(row.training.all.drawdown_pct, percent(row.training.all.drawdown_pct)),
      sortCell(row.training.top.pnl, yuan(row.training.top.pnl)), sortCell(row.training.top.drawdown_pct, percent(row.training.top.drawdown_pct)),
      row.selected === 'all' ? '原规则' : '集中度规则',
      sortCell(row.test_start, `${row.test_start} 至 ${row.test_end} · ${row.test_sessions} 日`),
      sortCell(row.pnl, yuan(row.pnl)), sortCell(row.return_pct, percent(row.return_pct))]), '逐轮训练与验证');
    const netValue = table([['交易日', 'date'], ['现金', 'number'], ['总资产', 'number'], ['回撤', 'number'], ['持仓', 'number']],
      walk.selected.daily.map(row => [row.date, sortCell(row.cash, yuan(row.cash)), sortCell(row.equity, yuan(row.equity)),
        sortCell(row.drawdown_pct, percent(row.drawdown_pct)), sortCell(row.positions, `${row.positions} 只`)]), '样本外每日净值');
    section.append(disclosure('逐轮选择与验证明细', rounds), disclosure('样本外每日净值', netValue),
      disclosure('样本外成交与未成交记录', trades(run, walk.selected, '滚动样本外')));
    return section;
  }

  function render(run) {
    tableSorts = sortByRun.get(run.id);
    if (!tableSorts) sortByRun.set(run.id, tableSorts = new Map());
    const grouped = Boolean(run.groups?.length);
    const captions = run.definition ? {all: '全部入选标的', top: grouped ? '各板块同日第一名' : '样本同日第一名'}
      : grouped ? {...variants, top: '集中度限制 · 各板块同日只取第一'} : variants;
    const header = el('div', 'portfolio-heading');
    const title = el('div');
    title.append(el('h2', '', run.label || 'A 股样本'), el('p', 'market-caption',
      `${run.start} 至 ${run.end} · ${run.sessions.length} 个交易日 · ${Object.keys(run.names).length} 只标的${grouped ? ` · ${run.groups.length} 个概念` : ''} · ${yuan(run.capital)}`));
    const verify = el('button', 'button', '复跑核验');
    verify.type = 'button';
    const savedOwner = owner;
    const verification = el('p', 'market-caption portfolio-verification');
    verification.setAttribute('role', 'status');
    verify.addEventListener('click', async () => {
      verify.disabled = true;
      verification.textContent = '正在使用保存的快照复跑…';
      try {
        const data = await request(savedOwner, `/${run.id}/verify`, {body: {}});
        if (savedOwner === owner) {
          verification.textContent = data.verified
            ? (run.walk_forward ? '复跑一致，行情快照与滚动验证均已核验。' : '复跑一致，行情快照和两版结果均已核验。')
            : '复跑结果与保存的记录有差异。';
        }
      } catch (error) {
        if (savedOwner === owner) verification.textContent = error.message;
      } finally {
        verify.disabled = false;
      }
    });
    const actions = el('div', 'workspace-actions');
    const connect = el('button', 'button', '接入模拟盘');
    connect.type = 'button';
    connect.addEventListener('click', () => connectPaper(run));
    actions.append(verify, connect);
    const definition = run.definition;
    if (definition?.source) {
      const source = el('button', 'button', '查看原始研究');
      source.type = 'button';
      source.addEventListener('click', () => openResearch(definition.source));
      actions.append(source);
    }
    header.append(title, actions);
    const summary = resultTable(run.variants, captions, '两版结果对比');
    const policy = run.ranking_policy ? '全部成分齐备后确认第一名' : '按可评标的确认第一名';
    const context = el('p', 'market-caption', `深证 A 指区间收益 ${percent(run.benchmark_pct)} · ${policy} · ${run.source}`);
    const missing = run.coverage.filter(row => row.missing_sessions.length || !row.minute_bars || row.warmup_bars < 20);
    const children = [header, verification];
    if (definition) {
      children.push(el('h3', 'portfolio-full-result-title', versionLabel(definition) + ' · ' + captions[definition.spec.variant]));
      if (Date.parse(definition.source?.completed_at) > Date.parse(run.sessions[0] + 'T15:00:00+08:00')) {
        children.push(el('p', 'market-caption', '研究完成时间晚于回测首日收盘。此区间的结果属于事后检验。'));
      }
    }
    if (run.comparison_base) {
      const base = run.comparison_base;
      const arm = run.variants.find(row => row.id === definition.spec.variant);
      const names = {original: base.name + (base.revision ? ' · V' + base.revision : '') + '（原回测）',
        candidate: versionLabel(definition) + '（本次）'};
      children.push(resultTable([{id: 'original', stats: base.stats}, {id: 'candidate', stats: arm.stats}], names, '同一快照版本对比'));
      const changes = ruleChanges(base.spec, definition.spec);
      const info = el('div', 'portfolio-detail-content');
      info.append(el('p', 'market-caption', '相同行情与资金 · SHA-256 ' + base.market_hash));
      if (changes.length) info.append(table(['规则', '原回测', '本次版本'], changes, '两版规则差异'));
      else info.append(el('p', 'market-caption', '两版交易规则一致。'));
      const origin = el('button', 'button', '打开原回测');
      origin.type = 'button'; origin.addEventListener('click', () => openSaved(base.run));
      const links = el('div', 'workspace-actions'); links.append(origin); info.append(links);
      children.push(disclosure('规则差异与对照来源', info));
    }
    children.push(versionComparison(run));
    if (run.walk_forward) children.push(renderWalkForward(run, captions), el('h3', 'portfolio-full-result-title', '全区间对比'));
    if (run.comparison_base) children.push(el('h3', 'portfolio-full-result-title', '本次版本的同日入场规则对照'));
    children.push(summary, context, performanceReport.render(run, captions), sensitivityPanel({run, el, table, stockLink, trades, disclosure, yuan, percent,
      isCurrent: () => savedOwner === owner, fetchRun: (path, options) => request(savedOwner, path, options)}));
    if (run.walk_forward) children.push(robustnessPanel({run, el, table, disclosure, yuan, percent,
      isCurrent: () => savedOwner === owner, fetchRun: (path, options) => request(savedOwner, path, options)}));
    children.push(riskAnalysisPanel({run, el, table, disclosure,
      request, account: () => savedOwner, percent}));
    children.push(kronosForecastPanel({run, el, table, disclosure,
      account: () => savedOwner, percent}));
    const confirmed = Object.values(run.signals).flat();
    if (confirmed.length) children.push(disclosure(`策略信号与因子（${confirmed.length} 条）`, signalTable(run, confirmed, grouped)));
    const guide = factorGuide(run);
    if (guide) children.push(guide);
    const [baseline, alternative] = run.variants;
    children.push(disclosure('每日净值与回撤', table([['交易日', 'date'], ['原规则资产', 'number'], ['原规则回撤', 'number'],
      ['第一名规则资产', 'number'], ['第一名规则回撤', 'number']],
    baseline.daily.map((row, i) => [row.date, sortCell(row.equity, yuan(row.equity)),
      sortCell(row.drawdown_pct, percent(row.drawdown_pct)), sortCell(alternative.daily[i].equity, yuan(alternative.daily[i].equity)),
      sortCell(alternative.daily[i].drawdown_pct, percent(alternative.daily[i].drawdown_pct))]), '每日净值与回撤')));
    for (const variant of run.variants) {
      const label = captions[variant.id];
      children.push(disclosure(label, trades(run, variant, label)));
    }
    const coverage = el('div', 'portfolio-detail-content');
    coverage.append(el('p', 'market-caption', `完整回测输入 SHA-256 · ${run.input_hash}`),
      el('p', 'market-caption', '同时缺少两种复权日线的交易日会单独列出，期间没有开盘撮合。缺分钟线时沿用日线排名依据。'));
    if (missing.length) coverage.append(table(['标的', ['前置日线数', 'number'], ['分钟线数', 'number'], ['缺日线（天数）', 'number']],
      missing.map(row => [stockLink(run, row.symbol), row.warmup_bars, row.minute_bars,
        sortCell(row.missing_sessions.length, row.missing_sessions.length
          ? `${row.missing_sessions.length} 日 · ${row.missing_sessions.join('、')}` : '0 日')]), '行情覆盖'));
    else coverage.append(el('p', 'market-caption', '样本在回测期内日线齐全，且均提供分钟线。'));
    const rankGaps = Object.entries(run.rank_gaps ?? {}).flatMap(([day, groups]) =>
      Object.entries(groups).map(([group, symbols]) => [day, group,
        sortCell(symbols.length, `${symbols.length} 只 · ${symbols.map(displayTicker).join('、')}`)]));
    if (rankGaps.length) coverage.append(el('h3', '', '无法确认第一名的板块'),
      table([['信号日', 'date'], '排名范围', ['行情待核对（只数）', 'number']], rankGaps, '排名缺口'));
    if (grouped) {
      const groups = el('div', 'portfolio-detail-content');
      const changing = run.groups.filter(group => group.membership);
      const fixed = run.groups.filter(group => !group.membership);
      if (changing.length) {
        groups.append(el('p', 'market-caption', '每个交易日按上海时间 15:00 及以前最近归档的成分排名。表中列出首日及随后出现的成分变化。'),
          table([['纳入回测日', 'date'], '概念', ['归档时间（上海）', 'date'], ['成分股数', 'number'], '股票代码（首项）'],
            changing.flatMap(group => group.membership.map(point => {
              const codes = point.symbols.map(displayTicker);
              return [point.date, point.name, sortCell(point.observed_at, runTime(point.observed_at) || '—'), codes.length,
                sortCell(codes[0], point.listed ? codes.join('、') || '暂无成分' : '已退出目录')];
            })), '逐日成分变更'));
      }
      if (fixed.length) {
        const firstSession = run.sessions[0];
        const firstClose = Date.parse(firstSession + 'T15:00:00+08:00');
        const rows = fixed.map(group => {
          const late = group.observed_at ? Date.parse(group.observed_at) > firstClose : group.as_of > firstSession;
          const sourceDate = runTime(group.observed_at) || group.as_of || '未注明';
          const codes = group.symbols.map(displayTicker);
          return [group.name, codes.length, sortCell(group.observed_at || group.as_of,
            sourceDate + (late ? '（晚于首日收盘）' : '')), sortCell(codes[0], codes.join('、'))];
        });
        groups.append(el('p', 'market-caption', '固定样本全程沿用同一名单。首个交易日收盘后取得的名单可能引入事后选样。'),
          table(['固定概念', ['成分股数', 'number'], ['成分日期', 'date'], '股票代码（首项）'], rows, '固定板块成分'));
      }
      children.push(disclosure('板块成分与日期', groups));
    }
    children.push(disclosure('行情覆盖与快照', coverage));
    results.replaceChildren(...children);
    results.hidden = false;
  }

  async function refresh() {
    const current = account();
    if (!current) return;
    $('portfolio-account').textContent = `${current.name} · A 股`;
    if (owner === current.id) { library.refresh(owner); return; }
    owner = current.id;
    sortByRun.clear();
    const token = ++revision;
    results.hidden = true;
    results.replaceChildren();
    fields.dataset.value = '';
    fields.label.value = '';
    fields.symbols.value = '';
    samplePicker.clear();
    fields.walk_enabled.checked = false;
    fields.require_complete_ranking.checked = fields.require_complete_ranking.defaultChecked;
    updateWalkControls();
    conceptRows.replaceChildren();
    boardQuery.value = '';
    clearSearch();
    advanced.open = conceptPanel.open = false;
    updateGroupControls();
    submit.disabled = false;
    historyList.disabled = false;
    announce('');
    updateOptions([]);
    library.refresh(owner);
    try {
      const history = await request(owner);
      if (token === revision) updateOptions(history);
    } catch (error) {
      if (token === revision) announce(error.message, true);
    }
  }

  async function openSaved(runId) {
    const token = ++revision;
    if (!runId) { results.hidden = true; announce(''); return; }
    announce('正在读取回测记录…');
    try {
      const currentOwner = owner;
      const [run, history] = await Promise.all([request(currentOwner, `/${runId}`), request(currentOwner)]);
      if (token === revision) { updateOptions(history, run.id); render(run); announce(''); }
    } catch (error) {
      if (token === revision) announce(error.message, true);
    }
  }
  historyList.addEventListener('change', () => openSaved(historyList.value));

  form.addEventListener('submit', async event => {
    event.preventDefault();
    const token = ++revision;
    const currentOwner = owner;
    const watchlist = (account()?.stocks ?? []).map(item => item.symbol).filter(symbol => /^(sh|sz|bj)\d{6}$/.test(symbol));
    const file = fields.dataset.files[0];
    const typed = fields.symbols.value.trim();
    const body = {start: fields.start.value, end: fields.end.value, capital: fields.capital.value, label: fields.label.value.trim(),
      symbols: typed ? parseSymbols(typed) : watchlist, require_complete_ranking: fields.require_complete_ranking.checked};
    const definition = library.selected();
    if (definition) {
      body.definition = versionRef(definition);
      if (file && !typed) delete body.symbols;
    }
    if (conceptRows.childElementCount) {
      body.groups = [...conceptRows.children].map(row => row.dataset.catalogBoard ? {catalog_board: row.dataset.catalogBoard} : ({
        name: row.querySelector('[data-group-name]').value.trim(),
        symbols: parseSymbols(row.querySelector('[data-group-symbols]').value),
        as_of: row.dataset.asOf,
        observed_at: row.dataset.observedAt,
      }));
    }
    if (fields.walk_enabled.checked) {
      body.walk_forward = {training_sessions: fields.training_sessions.valueAsNumber, test_sessions: fields.test_sessions.valueAsNumber};
    }
    submit.disabled = true;
    historyList.disabled = true;
    announce(body.walk_forward ? '正在读取行情并运行滚动验证…' : '正在读取行情并运行两版回测…');
    try {
      if (file) {
        if (file.size > 8 * 1024 * 1024) throw new Error('行情文件最大 8 MB。');
        try { body.dataset = JSON.parse(await file.text()); }
        catch { throw new Error('无法读取行情文件，请选择有效的 JSON 文件。'); }
        if (!body.dataset || typeof body.dataset !== 'object' || Array.isArray(body.dataset)) throw new Error('行情文件须为 JSON 对象。');
      }
      if (token !== revision) return;
      const run = await request(currentOwner, '', {body, create: true});
      if (token !== revision) return;
      render(run);
      announce('回测已保存。');
      const history = await request(currentOwner);
      if (token === revision) updateOptions(history, run.id);
    } catch (error) {
      if (token === revision) announce(error.message, true);
    } finally {
      if (token === revision) { submit.disabled = false; historyList.disabled = false; }
    }
  });

  return {refresh, addGroup, openSaved, fromResearch: library.fromResearch};
}
