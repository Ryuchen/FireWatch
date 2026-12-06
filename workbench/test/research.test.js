import assert from 'node:assert/strict';
import test from 'node:test';
import {comparableRuns, compareRows, researchMarkdown, researchRuns} from '../src/research-state.js';
import {screeningDraft} from '../src/research-plan.js';
import {candidateBars} from '../src/research-chart.js';
import {reportMaxBytes} from '../src/research-space.js';

const skill = {id: 'firewatcher-stock-screening', name: '吹哨人 A 股选股', version: '1.0'};
const latest = {symbol: 'sz002815', name: '崇达技术', date: '2026-11-27', rank: 1, close: 12,
  rvol: 1.5, excess_5: 3, adjustment: 'qfq', state: 'confirmed'};
const prev = {...latest, date: '2026-11-26', rank: 2, close: 10, state: 'watch'};

function response(id, row, provider = 'tencent') {
  return {id, role: 'assistant', status: 'done', completedAt: row.date + 'T09:00:00Z', content: '研究结论', skill,
    artifact: {kind: 'screening', version: 1, provider, trading_date: row.date, total: 1, eligible: 1, rows: [row]}};
}

test('archives a completed response with its original question only under the owning account', () => {
  const question = {id: 'q1', role: 'user', content: '比较 PCB'};
  const turn = response('a1', latest);
  const threads = [
    {account: 'first', title: '题目', turns: [question, turn, {...turn, id: 'a2', status: 'stopped'}]},
    {account: 'second', title: '另一账户', turns: [question, response('a3', latest)]},
  ];
  assert.deepEqual(researchRuns(threads, 'first').map((run) => [run.turn.id, run.question]), [['a1', '比较 PCB']]);
  assert.deepEqual(researchRuns(threads, 'second').map((run) => run.turn.id), ['a3']);
});

test('requires the same method, data source and full stock pool for comparison', () => {
  const current = response('a1', latest);
  const valid = response('a2', prev);
  const wrongStock = response('a3', {...prev, symbol: 'sz002463'});
  const wrongSource = response('a4', prev, 'dataset');
  const incomplete = response('a5', prev);
  incomplete.artifact.total = 2;
  const priorVersion = {...response('a6', prev), skill: {...skill, version: '0.9'}};
  const filtered = response('a7', prev);
  filtered.artifact.plan = {depth: 'standard', criteria: {min_rvol: 1.8}};
  const candidates = [valid, wrongStock, wrongSource, incomplete, priorVersion, filtered].map((turn) => ({turn}));
  assert.deepEqual(comparableRuns(current, candidates).map(({turn}) => turn.id), ['a2']);
  const change = compareRows(current.artifact, valid.artifact).get(latest.symbol);
  assert.equal(change.oldRank, 2);
  assert.equal(change.oldState, 'watch');
  assert.ok(Math.abs(change.priceDelta - 20) < 1e-9);
  valid.artifact.rows[0] = {...prev, adjustment: 'raw'};
  assert.equal(compareRows(current.artifact, valid.artifact).get(latest.symbol).priceDelta, null);
});

test('offers a screening plan only when the selected skill or explicit command resolves to screening', () => {
  const skills = new Map([[skill.id, {...skill, aliases: ['screen', '选股']}],
    ['trend', {id: 'trend', aliases: ['多周期']}]]);
  assert.equal(screeningDraft('$选股 比较 PCB', null, skills), true);
  assert.equal(screeningDraft('/MULTI 比较 PCB', skill.id, skills), true);
  assert.equal(screeningDraft('/多周期 比较 PCB', skill.id, skills), false);
  assert.equal(screeningDraft('比较 PCB', 'trend', skills), false);
});

test('exports the original report, evidence, and pending questions without rendering arbitrary HTML', () => {
  const turn = response('a1', latest);
  turn.content = '<iframe>\n~~~';
  turn.records = [
    {symbol: latest.symbol, channel: 'daily', status: 'available', url: 'https://ifzq.gtimg.cn/records'},
    {symbol: latest.symbol, channel: 'daily', status: 'available', url: 'https://other.example/records'},
    {symbol: latest.symbol, provider: 'dataset', channel: 'filing', status: 'available', title: '三季报',
      context: '财报期末 2026-09-30', url: 'https://issuer.example/disclosure'},
  ];
  turn.researchNotes = {text: '观察 量比', checks: [{text: '核实 [板块]', done: false}]};
  const report = researchMarkdown({thread: {title: 'A|股 研究'}, turn, question: '比较 PCB'});
  assert.match(report, /# A\\\|股 研究/);
  assert.match(report, /崇达技术 002815\.SZ/);
  assert.match(report, /~~~~text\n<iframe>\n~~~\n~~~~/);
  assert.match(report, /<https:\/\/ifzq\.gtimg\.cn\/records>/);
  assert.doesNotMatch(report, /other\.example/);
  assert.match(report, /三季报 · 财报期末 2026-09-30 .*导入文件 · <https:\/\/issuer\.example\/disclosure>/);
  assert.match(report, /- \[ \] 核实 \\\[板块\\\]/);
});

test('ranks chart bars only within the visible dated sample and scales historical and negative values', () => {
  const b = {...latest, symbol: 'sz002463', excess_5: -3};
  const missing = {...latest, symbol: 'sz002916', excess_5: null};
  const stale = {...prev, symbol: 'sh688183'};
  const excluded = {...latest, symbol: 'sh603228', state: 'excluded'};
  const result = {trading_date: latest.date, rows: [latest, b, missing, stale, excluded],
    plan: {depth: 'standard', criteria: {min_excess_5: 1}}};
  const baseline = {trading_date: prev.date, rows: [{...prev, excess_5: 4}, {...b, date: prev.date, excess_5: -9}]};
  const universe = new Set(result.rows.map((row) => row.symbol));
  const data = candidateBars(result, baseline, universe, 'excess_5', 'low');
  assert.deepEqual(data.shown.map(({row, prior}) => [row.symbol, prior]), [[b.symbol, -9], [latest.symbol, 4]]);
  assert.equal(data.eligible, 2);
  assert.equal(data.reference, 1);
  assert.equal(data.at(-9), 0);
  assert.equal(data.at(4), 100);
  assert.ok(data.at(-3) < data.at(0));
  assert.deepEqual(candidateBars(result, undefined, new Set([latest.symbol]), 'excess_5', 'high')
    .shown.map(({row}) => row.symbol), [latest.symbol]);
});

test('report import limit matches the documented 512 KiB', () => {
  assert.equal(reportMaxBytes, 512 * 1024);
});
