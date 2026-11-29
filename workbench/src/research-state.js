import {displayTicker, evidenceChannels, evidenceUrl} from './state.js';
import {matchLabels, planKey, planLabels} from './research-plan.js';
import {reportSource} from './report-format.js';

export const screeningStates = Object.freeze({
  confirmed: '放量确认', breakout: '收盘突破', watch: '观察候选', excluded: '未纳入',
});

const runClock = new Intl.DateTimeFormat('sv-SE', {
  dateStyle: 'short', timeStyle: 'short', timeZone: 'Asia/Shanghai',
});

export function runTime(value) {
  if (!value) return '';
  const at = new Date(value);
  return Number.isFinite(at.valueOf()) ? runClock.format(at) : '';
}

export function researchRuns(threads, accountId, reportFiles = [], {includeUnfinished = false} = {}) {
  const runs = [];
  for (const thread of threads) {
    if (thread.account !== accountId) continue;
    let round = thread.turns.filter(turn => turn.role === 'assistant').length;
    for (let index = thread.turns.length - 1; index >= 0; index--) {
      const turn = thread.turns[index];
      if (turn.role !== 'assistant') continue;
      const turnRound = round--;
      if (!includeUnfinished && (turn.status !== 'done' || !turn.content)) continue;
      const previous = thread.turns[index - 1];
      runs.push({thread, turn, round: turnRound, question: previous?.role === 'user' ? previous.content : thread.title});
    }
  }
  for (const turn of reportFiles) {
    if (turn.account !== accountId) continue;
    runs.push({thread: {id: turn.id, title: turn.title, account: accountId}, turn, question: turn.title});
  }
  return runs.sort((a, b) => (b.turn.completedAt ?? '').localeCompare(a.turn.completedAt ?? ''));
}

export function screeningResult(turn) {
  const result = turn.artifact;
  return result?.kind === 'screening' && result.version === 1 && Array.isArray(result.rows) ? result : null;
}

export function comparableRuns(current, candidates) {
  const result = screeningResult(current);
  if (!result?.trading_date || result.rows.length !== result.total) return [];
  const symbols = new Set(result.rows.map((row) => row.symbol));
  return candidates.filter(({turn}) => {
    if (turn.id === current.id || turn.skill?.id !== current.skill?.id || turn.skill?.version !== current.skill?.version) return false;
    const other = screeningResult(turn);
    return other?.trading_date && other.provider === result.provider && other.total === result.total
      && planKey(other.plan) === planKey(result.plan)
      && other.rows.length === other.total && other.rows.every((row) => symbols.has(row.symbol));
  });
}

export function compareRows(result, baseline) {
  const previous = new Map(baseline.rows.map((row) => [row.symbol, row]));
  return new Map(result.rows.map((row) => {
    const old = previous.get(row.symbol);
    if (!old) return [row.symbol, {}];
    const validCloses = row.date === result.trading_date && old.date === baseline.trading_date
      && row.adjustment && row.adjustment === old.adjustment && Number.isFinite(row.close) && old.close > 0;
    return [row.symbol, {
      oldRank: old.rank ?? null,
      oldState: old.state,
      oldMatch: old.match,
      priceDelta: validCloses ? (row.close / old.close - 1) * 100 : null,
    }];
  }));
}

function markdownInline(value) {
  return String(value ?? '').replace(/\s+/g, ' ').trim()
    .replace(/[\\`*_[\]<>|]/g, '\\$&');
}

function literalBlock(value) {
  const content = String(value ?? '').trim();
  let longest = 2;
  for (const match of content.matchAll(/~+/g)) longest = Math.max(longest, match[0].length);
  const fence = '~'.repeat(longest + 1);
  return `${fence}text\n${content}\n${fence}`;
}

function decimal(value, decimals = 2) {
  return Number.isFinite(value) ? value.toFixed(decimals) : '—';
}

export function researchMarkdown({thread, turn, question}) {
  if (turn.reportFile) return turn.content;
  const result = screeningResult(turn);
  const notes = turn.researchNotes;
  const content = [
    '# ' + markdownInline(thread.title), '',
    '- 研究方式 · ' + markdownInline(turn.skill?.name ?? (turn.mode === 'model' ? '模型研究' : '规则研究'))
      + (turn.skill?.version ? ' v' + markdownInline(turn.skill.version) : ''),
  ];
  if (turn.scope) content.push('- 范围 · ' + markdownInline(turn.scope));
  if (turn.agent?.name && turn.mode === 'model') content.push('- Agent · ' + markdownInline(turn.agent.name)
    + (Number.isInteger(turn.agent.revision) ? ' · 版本 ' + turn.agent.revision : ''));
  if (turn.model?.id && turn.mode === 'model') content.push('- 模型 · ' + markdownInline(turn.model.id));
  if (turn.pageContext?.title) content.push('- 页面材料 · ' + markdownInline(turn.pageContext.title));
  if (turn.completedAt) content.push('- 完成于 · ' + runTime(turn.completedAt) + ' 上海时间');
  if (turn.datasetName) content.push('- 导入文件 · ' + markdownInline(turn.datasetName));
  if (turn.trackingState) content.push('- 跟踪状态 · ' + markdownInline(turn.trackingState));
  if (result?.plan) content.push('- 研究方案 · ' + markdownInline(planLabels(result.plan).join('，')));
  content.push('', '## 研究问题', '', literalBlock(question), '');
  if (result?.rows.length) {
    content.push('## 候选与排除', '', '最近可核验日线 ' + (result.trading_date ?? '未知'),
      `已检查 ${result.total} 只 · 可比较 ${result.eligible} 只 · 表内 ${result.rows.length} 只`);
    if (result.selection) content.push(Object.entries(matchLabels).map(([key, label]) => `${label} ${result.selection[key]} 只`).join(' · '));
    content.push('',
      '| 排名 | 标的 | 收盘 | 量比（倍） | 相对 399107（百分点） | 状态 |',
      '| ---: | --- | ---: | ---: | ---: | --- |');
    for (const row of result.rows) {
      const name = row.name && row.name !== row.symbol ? row.name + ' ' : '';
      const review = [screeningStates[row.state] ?? '未知', row.reason, matchLabels[row.match], ...new Set(row.match_reasons ?? [])]
        .filter(Boolean).join(' · ');
      content.push(`| ${row.rank ?? '—'} | ${markdownInline(name + displayTicker(row.symbol))} | ${decimal(row.close)} | ${decimal(row.rvol)} | ${decimal(row.excess_5)} | ${markdownInline(review)} |`);
    }
    content.push('');
  }
  if (turn.mode === 'model' || turn.content.trimStart().startsWith('【')) {
    content.push('## 报告正文', '', reportSource(turn, {headingBase: 3}), '');
  } else content.push('## 研究原文', '', literalBlock(turn.content), '');
  if (turn.records?.length) {
    content.push('## 证据', '');
    for (const record of turn.records) {
      const url = evidenceUrl(record.url, record);
      const label = markdownInline([displayTicker(record.symbol), evidenceChannels[record.channel] ?? record.channel,
        record.title, record.context, record.date ?? '日期未知',
        record.provider === 'dataset' ? '导入文件' : record.stale ? '缓存' : record.status === 'available' ? '已取得' : '未取得']
        .filter(Boolean).join(' · '));
      content.push('- ' + label + (url ? ' · <' + url + '>' : ''));
    }
    content.push('');
  }
  if (notes?.text) content.push('## 笔记', '', literalBlock(notes.text), '');
  if (notes?.checks?.length) {
    content.push('## 待验证事项', '', ...notes.checks.map((item) =>
      `- [${item.done ? 'x' : ' '}] ${markdownInline(item.text)}`), '');
  }
  return content.join('\n');
}
