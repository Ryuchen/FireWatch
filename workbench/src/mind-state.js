import {runSymbols} from './market-scope.js';
import {displayTicker, normalizeTicker} from './state.js';
import {researchRuns, screeningResult} from './research-state.js';
import {archiveForReport, sectorLabel} from './report-archive.js';
import {linkedCitations} from './report-citations.js';

export const branchTypes = Object.freeze({thesis: '研究假设', evidence: '证据', risk: '风险', check: '验证事项'});
export const stockNode = (symbol) => 'stock:' + symbol;
export const runNode = (id) => 'run:' + id;
const clean = text => text.trim().replace(/^#{1,6}\s+/, '').replace(/\*\*/g, '')
  .replace(/^(?:[-*>•]\s+|[一二三四五六七八九十0-9]+[.)、．]\s*)/, '').trim();

// Prefer the author's own judgment. Never turn a data table, citation appendix or unfinished answer into a finding.
function excerpts(turn) {
  const result = {summary: turn.researchNotes?.text?.trim() || '', risk: '', check: '', evidence: '', thesis: ''};
  if (turn.status !== 'done' && !turn.reportFile) return result;
  const labels = /^(?:研究假设|选股假设|关键证据|支持证据|研究证据|核心结论|研究结论|选股结论|核心观点|结论与判断|结论|判断|摘要|风险与失效条件|失效条件|主要风险|风险提示|风险|待验证事项|下一步验证|待验证|下一步|conclusions?|summary|risks?|next steps?)(?=\s*[:：]|$)/i;
  let section = '', fallback = '', observed = '';
  let ticker = '';
  for (const raw of (turn.content ?? '').split('\n')) {
    let line = clean(raw);
    if (!line) continue;
    const label = line.match(labels)?.[0];
    if (label) {
      if (/风险|失效|risk/i.test(label)) section = 'risk';
      else if (/验证|下一步|next/i.test(label)) section = 'check';
      else if (/假设/.test(label)) section = 'thesis';
      else if (/证据/.test(label)) section = 'evidence';
      else section = 'summary';
      line = line.slice(label.length).replace(/^\s*[:：]\s*/, '');
    } else if (/^\s*#/.test(raw)) {
      section = /附录|索引引用|references|页面研究范围|attached page scope/i.test(line) ? 'skip' : '';
      continue;
    }
    if (!line || section === 'skip' || /^(?:\||```|https?:|\[|材料摘要|本地规则|日线来源|分时来源|【)/i.test(line)) continue;
    line = line.replace(/\[([^\]]+)\]\(<?https?:[^)]+\)/g, '$1');
    if (/^(?:sh|sz|bj)\d{6}\b/i.test(line)) ticker = line;
    if (!observed && /^(?:技术观察顺序|候选前 ?\d|排名前 ?\d|收盘[已未]突破)/.test(line)) {
      observed = ticker && line.startsWith('收盘') ? ticker + ' · ' + line : line;
    }
    if (section && !result[section]) result[section] = line;
    else if (!section && !fallback) fallback = line;
  }
  result.summary ||= observed || fallback;
  return result;
}

export function researchSymbols(run, stocks, catalog) {
  const {turn} = run;
  if (turn.reportFile) return archiveForReport(turn, stocks, catalog).symbols;
  if (turn.skill?.id === 'reports') return [];
  const recorded = runSymbols(turn);
  if (recorded.length) return recorded;
  const content = [run.question, turn.content].filter(Boolean).join('\n');
  return archiveForReport({content}, stocks, catalog).symbols;
}

export function buildMindMap(account, threads, catalog, reportFiles, filter = () => true, market) {
  const nodes = new Map(), links = [], neighbors = new Map(), sources = new Map(), seen = new Set();
  const directory = new Map([...Object.values(catalog).flat(), ...account.stocks].map(s => [s.symbol, s]));
  function add(node, run) {
    if (!nodes.has(node.id)) {
      nodes.set(node.id, node);
      neighbors.set(node.id, []);
      sources.set(node.id, new Set());
    }
    if (run) sources.get(node.id).add(run);
    return nodes.get(node.id);
  }
  function connect(from, to, label, reverse) {
    const key = JSON.stringify([from, to, label]);
    if (from === to || !nodes.has(from) || !nodes.has(to) || seen.has(key)) return;
    seen.add(key);
    const link = {from, to, label};
    links.push(link);
    neighbors.get(from).push({id: to, label});
    neighbors.get(to).push({id: from, label: reverse});
  }
  function stock(symbol, run, name) {
    return add({id: stockNode(symbol), kind: 'stock', symbol, title: directory.get(symbol)?.name || name || displayTicker(symbol), symbols: [symbol]}, run);
  }
  const followups = [];
  for (const run of researchRuns(threads, account.id, reportFiles, {includeUnfinished: true})) {
    const {turn} = run;
    const archive = turn.reportFile ? archiveForReport(turn, account.stocks, catalog) : null;
    const listed = archive?.symbols ?? researchSymbols(run, account.stocks, catalog);
    const symbols = listed.filter(filter);
    if (market && (listed.length ? !symbols.length : (turn.market ?? 'CN') !== market)) continue;
    const id = runNode(turn.id);
    const title = (run.question ?? '').replace(/\[\[report:[a-f0-9]{24}\]\]/g, '').trim() || (turn.reportFile ? '调研报告' : '研报研究');
    const {summary, risk, check, evidence, thesis} = excerpts(turn);
    add({id, kind: 'run', title, summary, symbols, run}, run);
    const screening = screeningResult(turn);
    if (screening) {
      // Use the same leading candidates as the published screening summary.
      const shortlist = screening.rows.filter(r => r.state !== 'excluded' && (!screening.selection || r.match === 'pass')).slice(0, 3);
      for (const row of shortlist.filter(r => filter(r.symbol))) connect(id, stock(row.symbol, run, row.name).id, '筛选候选', '入选研究');
    } else {
      for (const symbol of symbols) connect(id, stock(symbol, run).id, '研究标的', '相关研究');
    }
    for (const sector of archive?.sectors ?? []) {
      const topic = add({id: 'sector:' + sector, kind: 'sector', title: sectorLabel(sector), symbols: []}, run);
      connect(id, topic.id, '归档主题', '相关报告');
    }
    for (const {row} of linkedCitations([run])) {
      const source = add({id: 'report:' + row.id, kind: 'citation', title: row.title, row, symbols: []}, run);
      connect(id, source.id, '引用', '被引用于');
    }
    const notes = [...(turn.researchNotes?.checks ?? []).map(c => ({kind: 'check', text: c.text, done: c.done})),
      {kind: 'risk', text: risk}, {kind: 'check', text: check}, {kind: 'evidence', text: evidence}, {kind: 'thesis', text: thesis}];
    for (const {kind, text, done} of notes) {
      if (!text?.trim()) continue;
      const noteId = JSON.stringify([run.thread.id ?? turn.id, kind, text.trim()]);
      const note = add({id: 'excerpt:' + noteId, kind, title: text.trim(), symbols: []}, run);
      connect(id, note.id, ({risk: '指出风险', thesis: '提出假设', evidence: '给出证据', check: done ? '已核验' : '待核验'})[kind], '出自');
    }
    if (turn.mindParent) followups.push([turn.mindParent, id]);
  }
  for (const thread of threads.filter(t => t.account === account.id)) {
    let previous;
    for (const turn of thread.turns.filter(t => t.role === 'assistant')) {
      const id = runNode(turn.id);
      if (previous) connect(previous, id, '后续问答', '上一轮');
      previous = id;
    }
  }
  // Keep explicitly authored notes, including old notes attached to an account or board.
  const branches = (account.mapBranches ?? []).filter(b => b?.id?.startsWith('branch:') && Object.hasOwn(branchTypes, b.kind) && b.title);
  const byId = new Map(branches.map(b => [b.id, b]));
  function visible(branch) {
    if (!market) return true;
    const visited = new Set();
    while (branch && !visited.has(branch.id)) {
      visited.add(branch.id);
      if (branch.market) return branch.market === market;
      const anchor = branch.parent ?? '';
      if (anchor.startsWith('stock:')) return filter(anchor.slice(6));
      if (anchor.startsWith('run:')) return nodes.has(anchor);
      branch = byId.get(anchor);
    }
    return market === 'CN';
  }
  for (const branch of branches.filter(visible)) {
    add({...branch, manual: true, symbols: []});
    if (branch.parent?.startsWith('stock:')) {
      const symbol = normalizeTicker(branch.parent.slice(6));
      if (symbol && filter(symbol)) stock(symbol);
    }
    if (branch.parent?.startsWith('sector:')) add({id: branch.parent, kind: 'sector', title: sectorLabel(branch.parent.slice(7)), symbols: []});
  }
  for (const branch of branches) {
    connect(branch.parent, branch.id, '关联笔记', '记录于');
    for (const anchor of branch.links ?? []) connect(anchor, branch.id, '关联笔记', '关联');
  }
  for (const [anchor, id] of followups) connect(anchor, id, '发起追问', '追问自');
  // Follow only the user's note attachments to recover the original material of legacy nested notes.
  function noteAnchors(node) {
    const anchors = [], pending = [node], visited = new Set([node.id]);
    for (const item of pending) {
      for (const id of [item.parent, ...(item.links ?? [])]) {
        const peer = nodes.get(id);
        if (!peer || visited.has(id)) continue;
        visited.add(id);
        if (peer.manual) pending.push(peer);
        else anchors.push(peer);
      }
    }
    return anchors;
  }
  for (const node of nodes.values()) {
    if (node.manual) {
      for (const peer of noteAnchors(node)) {
        if (peer.symbol) node.symbols.push(peer.symbol);
        if (!peer.symbol && peer.kind !== 'sector') {
          for (const run of sources.get(peer.id)) sources.get(node.id).add(run);
        }
      }
      for (const {id} of neighbors.get(node.id)) {
        const run = nodes.get(id).run;
        if (run) sources.get(node.id).add(run);
      }
    }
    if (!node.run && !node.symbol) {
      node.symbols = [...new Set([...node.symbols, ...[...sources.get(node.id)].flatMap(r => nodes.get(runNode(r.turn.id)).symbols)])];
    }
  }
  return {nodes, links, neighbors, sources};
}
