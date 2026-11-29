import {safeReportLink} from './report-format.js';

// Earlier workbench versions stored tokens in questions and generated a Markdown bibliography in answers.
function legacyKeys(question, answer) {
  const keys = new Set(Array.from(question.matchAll(/\[\[report:([a-f0-9]{24})\]\]/g), match => match[1]));
  const appendix = answer.split(/^### (?:机构研报索引引用|Institutional report references)\s*$/m);
  if (appendix.length > 1) {
    for (const match of appendix.at(-1).matchAll(/^- \[.*?\]\(<(https:\/\/[^>\s]+)>\) · /gm)) keys.add(match[1]);
  }
  return [...keys];
}

async function resolveKeys(keys) {
  const response = await fetch('/api/research-index/resolve', {
    method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify(keys),
  });
  if (!response.ok) throw new Error('无法读取历史研报引用。');
  return response.json();
}

export async function restoreReportCitations(threads, accountId, resolve = resolveKeys) {
  const missing = new Map(), keys = new Set();
  for (const thread of threads) {
    if (thread.account !== accountId) continue;
    for (const [i, turn] of thread.turns.entries()) {
      if (turn.role !== 'assistant' || turn.reportCitations || turn.status === 'running') continue;
      const prev = thread.turns[i - 1];
      const wanted = legacyKeys(prev?.role === 'user' ? prev.content ?? '' : '', turn.content ?? '');
      if (!wanted.length) continue;
      missing.set(turn, wanted);
      for (const key of wanted) keys.add(key);
    }
  }
  if (!keys.size) return false;
  const records = new Map();
  const unique = [...keys];
  for (let i = 0; i < unique.length; i += 64) {
    for (const row of await resolve(unique.slice(i, i + 64))) {
      records.set(row.id, row);
      records.set(row.url, row);
    }
  }
  let changed = false;
  for (const [turn, wanted] of missing) {
    const rows = [...new Set(wanted.map(key => records.get(key)).filter(Boolean))];
    if (rows.length && !turn.reportCitations) {
      turn.reportCitations = rows;
      changed = true;
    }
  }
  return changed;
}

export function linkedCitations(runs) {
  const entries = [];
  for (const run of runs) {
    if (run.turn.reportFile || !Array.isArray(run.turn.reportCitations)) continue;
    const seen = new Set();
    for (const row of run.turn.reportCitations) {
      if (!row?.title || !safeReportLink(row.url)?.startsWith('https://') || seen.has(row.id)) continue;
      seen.add(row.id);
      entries.push({row, run});
    }
  }
  return entries;
}
