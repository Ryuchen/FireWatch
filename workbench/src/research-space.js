import {screeningReviewRows} from './ranked-review.js';
import {inMarket, selectedMarket, runSymbols} from './market-scope.js';
import {indexNames} from './market-state.js';
import {displayTicker} from './state.js';
import {matchLabels, planLabels} from './research-plan.js';
import {createCandidateChart} from './research-chart.js';
import {comparableRuns, compareRows, researchMarkdown, researchRuns, runTime, screeningResult, screeningStates} from './research-state.js';
import {reportSource} from './report-format.js';
import {archiveDraft, archiveForReport, archiveLimit, sectorLabel} from './report-archive.js';
import {replaceSelectOptions} from './select-control.js';
import {slidingSelection} from './research-controls.js';
import {compareSortValues, makeSortable, setSortValues} from './table-sort.js';

const $ = (id) => document.getElementById(id);
export const reportMaxBytes = 512 * 1024;

function number(value, {signed = false, digits = 2} = {}) {
  if (!Number.isFinite(value)) return '—';
  return (signed && value > 0 ? '+' : '') + value.toFixed(digits);
}

function fileDownload(run) {
  const data = new Blob([researchMarkdown(run)], {type: 'text/markdown;charset=utf-8'});
  const url = URL.createObjectURL(data);
  const link = document.createElement('a');
  link.href = url;
  link.download = run.turn.reportFile ?? ('FireWatch-' + (run.turn.completedAt?.slice(0, 10) ?? '研究') + '-' + run.turn.id.slice(0, 8) + '.md');
  document.body.append(link);
  link.click();
  link.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

export function createResearchSpace({workspace, catalog, el, option, persist, openConversation, showEvidence, revealEvidence,
  setTrackingSource, openMind, openStock, openSector, addWatch, stockName, reviewReport, createStrategy}) {
  const table = $('candidate-table');
  const tbody = $('research-rows');
  let current;
  let selectedAccount;
  let alternatives = [];
  let chartBaseline;
  const sort = {key: 'rank', direction: 'asc'};
  const refreshTableSort = makeSortable(table, [
    {key: 'symbol', type: 'text'},
    {key: 'rank', type: 'number', first: 'asc'},
    {key: 'close', type: 'number'},
    {key: 'rvol', type: 'number'},
    {key: 'excess_5', type: 'number'},
    {key: 'state', type: 'text'},
    {key: 'price_delta', type: 'number'},
  ], sort);
  const tabList = $('report-tabs');
  const tabs = [...tabList.querySelectorAll('[role="tab"]')];
  const syncTab = slidingSelection(tabList, '[aria-selected="true"]:not([hidden])');
  const report = $('research-report-text');
  const outline = $('report-outline');
  const sectorFilter = $('archive-sector-filter');
  const stockFilter = $('archive-stock-filter');
  const archiveForm = $('archive-form');
  let currentArchive;
  function strategySymbols() {
    if (!current || selectedMarket !== 'CN') return [];
    return [...new Set((currentArchive?.symbols ?? runSymbols(current.turn))
      .filter(symbol => /^(?:sh|sz|bj)\d{6}$/.test(symbol) && !indexNames.has(symbol)))];
  }
  let editingArchive;
  let rendered;
  const chart = createCandidateChart({el, locateRow(symbol) {
    const row = [...tbody.rows].find((item) => item.dataset.symbol === symbol && !item.hidden);
    if (row) {
      row.tabIndex = -1;
      row.focus({preventScroll: true});
      row.scrollIntoView({block: 'nearest'});
    }
  }});

  function runLabel({thread, turn, question}) {
    const stamp = runTime(turn.completedAt) || screeningResult(turn)?.trading_date;
    return [stamp, (question || thread.title).replace(/\s+/g, ' ').slice(0, 50)].filter(Boolean).join(' · ');
  }

  function filterRows() {
    const selected = $('research-filter').value;
    const match = $('research-match').value;
    const visible = new Set();
    for (const row of tbody.rows) {
      row.hidden = !inMarket(row.dataset.symbol) || (selected !== 'all' && row.dataset.state !== selected)
        || (match !== 'all' && row.dataset.match !== match);
      if (!row.hidden) visible.add(row.dataset.symbol);
    }
    $('research-agent-review').disabled = ![...tbody.rows].some(row => !row.hidden && row.dataset.rank);
    const count = visible.size;
    $('research-no-rows').hidden = count > 0;
    $('research-table-status').textContent = '表内显示 ' + count + ' 只标的';
    chart.update(screeningResult(current.turn), chartBaseline, visible);
  }

  function renderTable(result) {
    const baseline = alternatives.find(({turn}) => turn.id === $('research-baseline').value);
    const previous = baseline ? screeningResult(baseline.turn) : null;
    chartBaseline = previous;
    const differences = previous ? compareRows(result, previous) : null;
    $('research-diff-heading').hidden = !differences;
    if (!differences && sort.key === 'price_delta') Object.assign(sort, {key: 'rank', direction: 'asc'});
    $('research-baseline-caption').textContent = previous
      ? `对照日 ${previous.trading_date} → ${result.trading_date} · 收盘变化采用相同复权口径`
      : '可对照同一技能版本、研究方案、数据来源和股票池的两次运行。';
    const rows = [...result.rows].sort((a, b) => compareSortValues(a.rank, b.rank, 'number', 'asc')).map((data) => {
      const node = el('tr');
      node.dataset.symbol = data.symbol;
      node.dataset.state = data.state;
      if (data.match) node.dataset.match = data.match;
      if (Number.isFinite(data.rank)) node.dataset.rank = String(data.rank);
      const title = el('th');
      title.scope = 'row';
      const stock = el('button', 'stock-graph-link', data.name || displayTicker(data.symbol));
      stock.type = 'button';
      stock.setAttribute('aria-label', '在脑图定位 ' + stock.textContent);
      stock.addEventListener('click', () => openStock(data.symbol));
      title.append(stock);
      if (data.name && data.name !== data.symbol) title.append(el('small', '', displayTicker(data.symbol)));
      const state = el('td', 'candidate-state');
      const stateLabel = screeningStates[data.state];
      state.append(el('span', '', stateLabel ?? '未知'));
      const signal = data.reason ?? (data.comparable ? `严格多头 ${data.bullish}/${data.comparable}`
        : result.plan?.depth !== 'light' ? '分钟证据不足' : '');
      if (signal) state.append(el('small', '', signal));
      if (data.match) {
        const notes = (data.match_reasons ?? []).filter((reason) => reason !== data.reason);
        state.append(el('small', 'candidate-match', [matchLabels[data.match], ...notes].join(' · ')));
      }
      node.append(title, el('td', 'candidate-number', number(data.rank, {digits: 0})),
        el('td', 'candidate-number', number(data.close)), el('td', 'candidate-number', number(data.rvol)),
        el('td', 'candidate-number', number(data.excess_5, {signed: true})), state);
      const diff = differences?.get(data.symbol);
      if (diff) {
        const rank = Number.isFinite(diff.oldRank) && Number.isFinite(data.rank) ? `第 ${diff.oldRank} → ${data.rank} 名` : '';
        const priorState = diff.oldState && diff.oldState !== data.state ? screeningStates[diff.oldState] + ' → ' + screeningStates[data.state] : '';
        const priorMatch = diff.oldMatch && diff.oldMatch !== data.match ? matchLabels[diff.oldMatch] + ' → ' + matchLabels[data.match] : '';
        const delta = Number.isFinite(diff.priceDelta) ? '收盘 ' + number(diff.priceDelta, {signed: true}) + '%' : '';
        node.append(el('td', 'candidate-diff', [rank, priorState, priorMatch, delta].filter(Boolean).join(' · ') || '—'));
      }
      setSortValues(node, [stock.textContent, data.rank, data.close, data.rvol, data.excess_5, stateLabel, diff?.priceDelta]);
      return node;
    });
    tbody.replaceChildren(...rows);
    refreshTableSort();
    filterRows();
  }

  function noteState() {
    return current.turn.researchNotes ??= {text: '', checks: []};
  }

  function renderChecks() {
    const checks = current?.turn.researchNotes?.checks ?? [];
    $('research-open-checks').textContent = checks.filter((item) => !item.done).length + ' 项待验证';
    const entries = checks.map((item) => {
      const node = el('li');
      const label = el('label');
      const input = el('input');
      input.type = 'checkbox';
      input.checked = item.done;
      input.addEventListener('change', () => {
        item.done = input.checked;
        saveJournal(item.done ? '已标为完成' : '已重新打开');
        $('research-open-checks').textContent = checks.filter((check) => !check.done).length + ' 项待验证';
      });
      label.append(input, el('span', '', item.text));
      node.append(label);
      return node;
    });
    $('research-checks').replaceChildren(...entries);
  }

  function saveJournal(message) {
    $('research-journal-status').textContent = persist() ? message : '当前更改尚未写入本机，可导出报告保留。';
  }

  function showTab(selected, focus = false) {
    for (const tab of tabs) {
      const active = tab === selected;
      tab.setAttribute('aria-selected', String(active));
      tab.tabIndex = active ? 0 : -1;
      const panel = $(tab.getAttribute('aria-controls'));
      panel.hidden = !active;
      if (active) panel.tabIndex = 0;
      else panel.removeAttribute('tabindex');
    }
    syncTab();
    if (focus) selected.focus();
  }

  function readReport(turn, title) {
    const source = reportSource(turn);
    if (rendered?.id === turn.id && rendered.source === source) return;
    const stamp = {id: turn.id, source};
    rendered = stamp;
    $('report-source-text').textContent = source;
    $('report-outline-links').replaceChildren();
    outline.hidden = true;
    report.replaceChildren();
    const stripTitle = !turn.reportFile && turn.mode !== 'model' && turn.content.trimStart().startsWith('【');
    import('./markdown-view.js').then(({renderMarkdown}) =>
      rendered === stamp ? renderMarkdown(report, source, {title, prefix: `report-${turn.id}`, stripTitle}) : null).then((headings) => {
      if (rendered !== stamp || !headings) return;
      if (headings.length < 2) return;
      const top = headings.reduce((level, entry) => Math.min(level, entry.level), 6);
      const items = headings.map((heading) => {
        const item = el('li');
        item.dataset.depth = String(Math.min(2, heading.level - top));
        const link = el('a', '', heading.title);
        link.href = '#' + heading.id;
        item.append(link);
        return item;
      });
      $('report-outline-links').replaceChildren(...items);
      outline.hidden = false;
      outline.open = $('research-view').clientWidth >= 700;
    }).catch(() => {
      if (rendered === stamp) report.textContent = source;
    });
  }

  function followHeading(event) {
    const fragment = event.target.closest('a')?.getAttribute('href');
    if (!fragment?.startsWith('#')) return;
    const heading = $(fragment.slice(1));
    if (!heading || !report.contains(heading)) return;
    event.preventDefault();
    heading.focus({preventScroll: true});
    heading.scrollIntoView({block: 'start'});
  }

  function importStatus(message, error = false) {
    const box = $('research-import-status');
    box.textContent = message;
    box.dataset.error = String(error);
  }

  async function importFile(event) {
    const input = event.currentTarget;
    const file = input.files[0];
    input.value = '';
    if (!file) return;
    const account = workspace.active, market = selectedMarket;
    const control = $('research-import');
    importStatus('正在读取报告…');
    control.disabled = true;
    try {
      if (!/\.(?:md|markdown|mdown)$/i.test(file.name)) throw new Error('请选择 Markdown 文件。');
      if (file.size > reportMaxBytes) throw new Error('请选择不超过 512 KiB 的 Markdown 文件。');
      let content;
      try { content = new TextDecoder('utf-8', {fatal: true}).decode(await file.arrayBuffer()); }
      catch { throw new Error('请将报告保存为 UTF-8 编码后重新导入。'); }
      if (!content.trim()) throw new Error('这个报告文件没有内容。');
      const {reportTitle} = await import('./markdown-view.js');
      const owner = workspace.accounts.find((entry) => entry.id === account);
      if (!owner) return;
      const next = {id: crypto.randomUUID(), account, market, reportFile: file.name, title: reportTitle(content, file.name),
        completedAt: new Date().toISOString(), content};
      next.archive = archiveForReport(next, owner.stocks, catalog);
      workspace.reportFiles.push(next);
      if (!persist()) {
        workspace.reportFiles.pop();
        throw new Error('本机存储空间不足，报告尚未保存。');
      }
      if (workspace.active !== account) return;
      refresh(next.id);
      importStatus('已导入 ' + file.name);
      $('research-question').focus({preventScroll: true});
    } catch (error) {
      if (workspace.active === account) importStatus(error.message, true);
    } finally { control.disabled = false; }
  }

  function populateFilter(control, values, all, label, maintain) {
    const prior = maintain ? control.value : '';
    replaceSelectOptions(control, option('', all), ...[...values].sort((a, b) => label(a).localeCompare(label(b), 'zh-CN'))
      .map((value) => option(value, label(value))));
    control.value = values.has(prior) ? prior : '';
  }

  function renderArchive(archive, account) {
    $('report-archive').hidden = !archive;
    if (!archive) return;
    const boards = archive.sectors.map((sector) => {
      const item = el('li');
      const label = el('button', 'archive-tag', sectorLabel(sector));
      label.type = 'button';
      label.setAttribute('aria-label', '在脑图定位板块 ' + sectorLabel(sector));
      label.addEventListener('click', () => openSector(sector));
      item.append(label);
      return item;
    });
    $('archive-sector-tags').replaceChildren(...boards);
    $('archive-stock-actions').replaceChildren(...archive.symbols.filter(inMarket).map((symbol) => {
      const entry = el('li');
      const stock = el('button', 'archive-ticker');
      stock.type = 'button';
      const name = stockName(symbol);
      stock.append(el('strong', '', name), el('small', 'market-number', displayTicker(symbol)));
      stock.addEventListener('click', () => openStock(symbol, true));
      const added = account.stocks.some((item) => item.symbol === symbol);
      const follow = el('button', 'button', added ? '已在自选' : '加入自选');
      follow.type = 'button';
      follow.disabled = added;
      follow.setAttribute('aria-label', `${follow.textContent} ${displayTicker(symbol)}`);
      follow.addEventListener('click', async () => {
        const box = $('archive-status');
        if (await addWatch(symbol, archive.sectors)) {
          follow.disabled = true;
          follow.textContent = '已在自选';
          follow.setAttribute('aria-label', '已在自选 ' + displayTicker(symbol));
          box.textContent = '已加入当前账户 · ' + displayTicker(symbol);
          stock.focus();
        } else box.textContent = '未添加该股票，请检查自选数量或本机存储。';
      });
      entry.append(stock, follow);
      return entry;
    }));
    $('archive-status').textContent = !boards.length && !archive.symbols.length ? '添加板块或个股后可按归档筛选。' : '';
  }

  function refresh(runId) {
    const allRuns = researchRuns(workspace.threads, workspace.active, workspace.reportFiles);
    const sameAccount = workspace.active === selectedAccount;
    const account = workspace.accounts.find((item) => item.id === workspace.active);
    const archives = new Map(allRuns.filter(({turn}) => turn.reportFile)
      .map(({turn}) => [turn.id, archiveForReport(turn, account.stocks, catalog)]));
    const runs = allRuns.filter(({turn}) => {
      const symbols = archives.get(turn.id)?.symbols ?? runSymbols(turn);
      return symbols.length ? symbols.some(inMarket) : (turn.market ?? 'CN') === selectedMarket;
    });
    const values = runs.flatMap(({turn}) => archives.has(turn.id) ? [archives.get(turn.id)] : []);
    const sectors = new Set(values.flatMap(({sectors}) => sectors));
    const stocks = new Set(values.flatMap(({symbols}) => symbols.filter(inMarket)));
    $('archive-filters').hidden = !sectors.size && !stocks.size;
    if (!sameAccount) $('archive-filters').open = false;
    populateFilter(sectorFilter, sectors, '全部板块', sectorLabel, sameAccount);
    populateFilter(stockFilter, stocks, '全部个股', displayTicker, sameAccount);
    function matches({turn}) {
      const archive = archives.get(turn.id);
      return (!sectorFilter.value || archive?.sectors.includes(sectorFilter.value))
        && (!stockFilter.value || archive?.symbols.includes(stockFilter.value));
    }
    const requested = runId && runs.find(({turn}) => turn.id === runId);
    if (requested && !matches(requested)) sectorFilter.value = stockFilter.value = '';
    $('archive-filter-summary').textContent = [sectorFilter, stockFilter]
      .filter(filter => filter.value).map(filter => filter.selectedOptions[0].textContent).join(' · ');
    const visible = runs.filter(matches);
    const id = runId ?? (sameAccount ? current?.turn.id : undefined);
    const next = visible.find(({turn}) => turn.id === id) ?? visible[0];
    const changed = current?.turn.id !== next?.turn.id;
    current = next;
    setTrackingSource(current);
    if (selectedAccount !== workspace.active) importStatus('');
    selectedAccount = workspace.active;
    $('research-account-summary').textContent = `${account.name} · ${runs.length} 份报告`;
    $('research-empty-title').textContent = runs.length ? '没有匹配的归档报告' : '还没有完成的研究';
    $('research-empty-copy').textContent = runs.length ? '调整板块或个股筛选后再查看。' : '发起研究或导入 Markdown 报告，建立当前账户的报告库。';
    $('research-start').hidden = Boolean(runs.length);
    $('research-return').hidden = !current || Boolean(current.turn.reportFile);
    $('research-mind').hidden = !current;
    $('report-evidence').hidden = !current?.turn.records?.length;
    $('research-empty').hidden = Boolean(current);
    $('research-body').hidden = !current;
    if (!current) {
      showEvidence(null);
      return;
    }
    const {turn, question} = current;
    const result = screeningResult(turn);
    $('research-agent-review').disabled = false;
    const currentDate = runTime(turn.completedAt);
    replaceSelectOptions($('research-run'), ...visible.map((run) => option(run.turn.id, runLabel(run))));
    $('research-run').value = turn.id;
    $('research-question').textContent = question;
    $('research-run-meta').textContent = [turn.reportFile ? '导入 Markdown' : turn.skill?.name ?? '对话研究',
      turn.skill?.version ? 'v' + turn.skill.version : '', turn.agent?.name, turn.model?.id, currentDate]
      .filter(Boolean).join(' · ');
    $('research-run-scope').textContent = [turn.scope, turn.reportFile, turn.datasetName ? '导入 · ' + turn.datasetName : '',
      turn.trackingState ? '跟踪状态 ' + turn.trackingState : ''].filter(Boolean).join(' · ');
    $('report-tab-candidates').hidden = !result;
    currentArchive = archives.get(turn.id);
    const sample = strategySymbols();
    const create = $('research-strategy');
    create.hidden = !sample.length;
    create.disabled = sample.length > 100;
    create.title = create.disabled ? '单次策略最多使用 100 只 A 股' : '带入这份研究的 ' + sample.length + ' 只 A 股与筛选条件';
    renderArchive(currentArchive, account);
    readReport(turn, question);
    const appliedPlan = $('research-applied-plan');
    appliedPlan.hidden = !result?.plan;
    if (result?.plan) appliedPlan.replaceChildren(...planLabels(result.plan).map((label) => el('li', '', label)));
    if (changed) {
      showTab(tabs[0]);
      $('report-source').open = false;
      $('research-filter').value = 'all';
      $('research-match').value = result?.selection?.pass > 0 ? 'pass' : 'all';
      $('research-note').value = turn.researchNotes?.text ?? '';
      $('research-check').value = '';
      $('research-journal-status').textContent = '';
      Object.assign(sort, {key: 'rank', direction: 'asc'});
    }
    if (result) {
      $('research-match-field').hidden = !result.selection;
      $('research-coverage').textContent = [
        '日线 ' + (result.trading_date ?? '未知'),
        `${result.eligible}/${result.total} 只可比较`,
        `${result.confirmed} 只放量确认`,
        result.selection ? Object.entries(matchLabels).map(([key, label]) => `${label} ${result.selection[key]} 只`).join(' · ') : '',
        result.total > result.rows.length ? `表内 ${result.rows.length} 只` : '',
      ].filter(Boolean).join(' · ');
      const prior = changed ? '' : $('research-baseline').value;
      alternatives = comparableRuns(turn, runs.slice(runs.indexOf(current) + 1));
      replaceSelectOptions($('research-baseline'), option('', alternatives.length ? '选择历史运行' : '暂无可对照运行'),
        ...alternatives.map((run) => option(run.turn.id, runLabel(run))));
      $('research-baseline').value = alternatives.some((run) => run.turn.id === prior) ? prior : '';
      $('research-baseline').disabled = !alternatives.length;
      renderTable(result);
    }
    renderChecks();
    showEvidence(turn);
  }

  $('research-filter').addEventListener('change', filterRows);
  $('research-match').addEventListener('change', filterRows);
  $('research-baseline').addEventListener('change', () => renderTable(screeningResult(current.turn)));
  $('research-run').addEventListener('change', (event) => refresh(event.target.value));
  $('research-return').addEventListener('click', () => openConversation(current));
  $('research-mind').addEventListener('click', () => { if (current) openMind(current); });
  $('research-start').addEventListener('click', () => openConversation());
  $('research-export').addEventListener('click', () => { if (current) fileDownload(current); });
  $('research-strategy').addEventListener('click', () => {
    const symbols = strategySymbols();
    if (!symbols.length || symbols.length > 100) return;
    const {turn, thread, question} = current;
    createStrategy({kind: turn.reportFile ? 'report' : 'conversation', thread_id: thread.id, turn_id: turn.id,
      title: question.trim().slice(0, 200) || '研究记录', completed_at: turn.completedAt || undefined, symbols},
      screeningResult(turn)?.plan ?? turn.requestedPlan);
  });
  $('research-agent-review').addEventListener('click', () => {
    if (!current) return;
    const {turn, question} = current;
    const result = screeningResult(turn);
    if (result) {
      const visible = new Set([...tbody.rows].filter(row => !row.hidden).map(row => row.dataset.symbol));
      const rows = screeningReviewRows(result, visible);
      if (rows.length) reviewReport({id: turn.id, title: question, rows,
        text: [result.provider, result.trading_date, result.eligible + '/' + result.total + ' 只可比较',
          result.confirmed + ' 只放量确认'].filter(Boolean).join(' · ')});
      return;
    }
    if (turn.pageContext?.kind === 'ranked') {
      const rows = turn.pageContext.rows.filter(row => inMarket(row.symbol));
      if (rows.length) reviewReport({id: turn.id, title: question, text: turn.pageContext.text, rows});
      return;
    }
    reviewReport({id: turn.id, title: question, text: turn.content ?? '',
      symbols: (currentArchive?.symbols ?? runSymbols(turn)).filter(inMarket)});
  });
  $('research-import').addEventListener('click', () => $('research-file').click());
  $('research-file').addEventListener('change', importFile);
  for (const control of [sectorFilter, stockFilter]) control.addEventListener('change', () => refresh());
  $('archive-edit').addEventListener('click', () => {
    if (!currentArchive) return;
    editingArchive = current.turn;
    archiveForm.elements.sectors.value = currentArchive.sectors.map(sectorLabel).join('，');
    archiveForm.elements.symbols.value = currentArchive.symbols.map(displayTicker).join('，');
    $('archive-report-name').textContent = current.question;
    $('archive-error').textContent = '';
    $('archive-dialog').showModal();
  });
  archiveForm.addEventListener('submit', (event) => {
    event.preventDefault();
    if (!editingArchive || editingArchive.account !== workspace.active) return;
    const {sectors, symbols, invalid, invalidSectors} = archiveDraft(archiveForm.elements.sectors.value, archiveForm.elements.symbols.value);
    if (invalid.length || invalidSectors.length || sectors.length > archiveLimit || symbols.length > archiveLimit) {
      $('archive-error').textContent = invalid.length ? '无法识别的个股代码 · ' + invalid.join('、')
        : '每份报告最多关联 50 个板块和 50 只股票，板块名称最多 32 个字。';
      return;
    }
    const prior = editingArchive.archive;
    editingArchive.archive = {sectors, symbols};
    if (!persist()) {
      editingArchive.archive = prior;
      $('archive-error').textContent = '本机存储空间不足，归档尚未保存。';
      return;
    }
    $('archive-dialog').close();
    refresh(editingArchive.id);
    $('archive-status').textContent = '归档已保存并同步到选股脑图。';
  });
  $('report-evidence').addEventListener('click', revealEvidence);
  outline.addEventListener('click', followHeading);
  report.addEventListener('click', followHeading);
  for (const tab of tabs) tab.addEventListener('click', () => showTab(tab));
  tabList.addEventListener('keydown', (event) => {
    const visible = tabs.filter((tab) => !tab.hidden);
    const index = visible.indexOf(event.target);
    const offsets = {ArrowLeft: -1, ArrowRight: 1};
    if (index < 0) return;
    const next = event.key === 'Home' ? visible[0] : event.key === 'End' ? visible.at(-1)
      : Object.hasOwn(offsets, event.key) ? visible[(index + offsets[event.key] + visible.length) % visible.length] : null;
    if (!next) return;
    event.preventDefault();
    showTab(next, true);
  });
  $('research-note-form').addEventListener('submit', (event) => {
    event.preventDefault();
    if (!current) return;
    noteState().text = $('research-note').value.trim();
    saveJournal('笔记已保存');
  });
  $('research-check-form').addEventListener('submit', (event) => {
    event.preventDefault();
    if (!current) return;
    const field = $('research-check');
    const value = field.value.trim();
    if (!value) {
      field.setCustomValidity('请填写需要验证的事项。');
      field.reportValidity();
      return;
    }
    noteState().checks.push({text: value, done: false});
    field.value = '';
    renderChecks();
    saveJournal('已添加待验证事项');
    field.focus();
  });
  $('research-check').addEventListener('input', (event) => event.target.setCustomValidity(''));

  return {refresh};
}
