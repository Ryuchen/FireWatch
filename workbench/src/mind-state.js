import {displayTicker, normalizeTicker, sectorNames} from './state.js';
import {researchRuns, screeningResult} from './research-state.js';
import {archiveForReport, sectorLabel} from './report-archive.js';

export const branchTypes = Object.freeze({thesis: '选股假设', evidence: '证据线索', risk: '风险与失效', check: '待验证'});
export const stockNode = (symbol) => 'stock:' + symbol;
export const runNode = (id) => 'run:' + id;

export function buildMindMap(account, threads, catalog, reportFiles) {
  const root = {id: 'root', kind: 'account', parent: null, title: account.name, symbols: [], children: []};
  const nodes = new Map([[root.id, root]]);
  const pool = new Map(account.stocks.map((stock) => [stock.symbol, stock]));
  const presets = Object.entries(catalog).flatMap(([sector, stocks]) => stocks.map((stock) => ({...stock, sector})));
  const directory = new Map(presets.reverse().map((stock) => [stock.symbol, stock]));

  function sectorNode(sector) {
    const id = 'sector:' + sector;
    if (!nodes.has(id)) nodes.set(id, {id, parent: root.id, kind: 'sector', title: sectorLabel(sector) || '未分类',
      sector, symbols: [], children: []});
    return nodes.get(id);
  }

  function addStock(raw, name, archiveSector) {
    const symbol = typeof raw === 'string' && normalizeTicker(raw);
    if (!symbol) return null;
    const id = stockNode(symbol);
    if (nodes.has(id)) return nodes.get(id);
    const watched = pool.get(symbol);
    const preset = directory.get(symbol);
    const group = sectorNode(watched?.sector || preset?.sector || archiveSector || '');
    const title = watched?.name || preset?.name || (name !== raw && name) || displayTicker(symbol);
    const stock = {id, parent: group.id, kind: 'stock', title, symbol, watched: Boolean(watched), symbols: [symbol], children: []};
    nodes.set(id, stock);
    group.symbols.push(symbol);
    return stock;
  }

  for (const stock of pool.values()) addStock(stock.symbol);
  for (const symbol of account.mapStocks ?? []) addStock(symbol);
  root.symbols = [...pool.keys()];

  const preceding = new Map();
  for (const thread of threads.filter(item => item.account === account.id)) {
    let previous;
    for (const turn of thread.turns) {
      if (turn.role !== 'assistant') continue;
      if (previous) preceding.set(turn.id, runNode(previous));
      previous = turn.id;
    }
  }
  const related = new Map();
  const sectorReports = new Map();
  for (const run of researchRuns(threads, account.id, reportFiles, {includeUnfinished: true})) {
    const {turn, question} = run;
    const archive = turn.reportFile ? archiveForReport(turn, account.stocks, catalog) : null;
    const artifact = screeningResult(turn);
    const listed = archive ? archive.symbols : turn.skill?.id === 'reports' ? []
      : Array.isArray(turn.resolvedSymbols) && turn.resolvedSymbols.length ? turn.resolvedSymbols
      : artifact?.rows.map((row) => row.symbol) ?? turn.requestedScope?.symbols ?? [];
    const names = new Map((artifact?.rows ?? []).map((row) => [row.symbol, row.name]));
    const primaryBoard = archive?.sectors.length === 1 ? archive.sectors[0] : undefined;
    const symbols = [...new Set(listed.map((symbol) => addStock(symbol, names.get(symbol), primaryBoard)?.symbol).filter(Boolean))];
    const tag = turn.scope ?? '';
    const sector = archive?.sectors[0] || Object.keys(sectorNames).find((id) => tag.startsWith(id + '样本') || tag.startsWith('自选池 · ' + id));
    const fallback = symbols.length === 1 ? stockNode(symbols[0]) : sector ? sectorNode(sector).id : root.id;
    const id = runNode(turn.id);
    const title = turn.reportFile ? question : (question ?? '').replace(/\[\[report:[a-f0-9]{24}\]\]/g, '').trim() || '研报研究';
    nodes.set(id, {id, kind: 'run', parent: turn.mindParent ?? preceding.get(turn.id) ?? fallback, fallback, title,
      symbols, sectors: archive?.sectors ?? [], run, children: []});
    for (const entry of archive?.sectors ?? []) {
      const node = sectorNode(entry);
      node.symbols = [...new Set([...node.symbols, ...symbols])];
      if (!sectorReports.has(entry)) sectorReports.set(entry, []);
      sectorReports.get(entry).push(id);
    }
    for (const symbol of symbols) {
      if (!related.has(symbol)) related.set(symbol, []);
      related.get(symbol).push(id);
    }
  }

  for (const branch of account.mapBranches ?? []) {
    if (typeof branch?.id !== 'string' || !branch.id.startsWith('branch:') || nodes.has(branch.id)
        || !Object.hasOwn(branchTypes, branch.kind) || typeof branch.title !== 'string') continue;
    if (branch.parent?.startsWith?.('stock:')) addStock(branch.parent.slice(6));
    if (branch.parent?.startsWith?.('sector:')) sectorNode(branch.parent.slice(7));
    nodes.set(branch.id, {...branch, symbols: [], children: []});
  }

  for (const node of nodes.values()) {
    if (node === root) continue;
    const seen = new Set([node.id]);
    for (let ancestor = nodes.get(node.parent); ancestor; ancestor = nodes.get(ancestor.parent)) {
      if (seen.has(ancestor.id)) {
        node.parent = node.fallback ?? root.id;
        break;
      }
      seen.add(ancestor.id);
    }
    if (!nodes.has(node.parent)) node.parent = node.fallback ?? root.id;
    nodes.get(node.parent).children.push(node);
  }
  const sources = new Map();
  function associate(id, run) {
    if (!sources.has(id)) sources.set(id, new Set());
    sources.get(id).add(run);
  }
  for (const node of nodes.values()) {
    if (!node.run) continue;
    for (let parent = node; parent; parent = nodes.get(parent.parent)) associate(parent.id, node.run);
    for (const symbol of node.symbols) {
      const stock = nodes.get(stockNode(symbol));
      associate(stock.id, node.run);
      associate(stock.parent, node.run);
    }
    for (const sector of node.sectors) associate('sector:' + sector, node.run);
  }
  return {root, nodes, related, sectorReports, sources};
}

export function mindScope(node, nodes) {
  for (let current = node; current; current = nodes.get(current.parent)) {
    if (!Object.hasOwn(branchTypes, current.kind)) return {symbols: current.symbols};
  }
  return {symbols: []};
}
