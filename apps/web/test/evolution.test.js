import test from 'node:test';
import assert from 'node:assert/strict';

import {
  campaignProgress, formatPct, gateSummary, groupByGeneration, hypothesisStatusMeta, modeMeta, roleTraceLabel,
  specChips, traceKindLabel, traceSummaryLabel,
} from '../src/evolution-view-model.js';

test('formatPct distinguishes zero from missing or non-finite values', () => {
  assert.equal(formatPct(0), '0.00%');
  assert.equal(formatPct(null), '—');
  assert.equal(formatPct(undefined), '—');
  assert.equal(formatPct(Number.NaN), '—');
  assert.equal(formatPct(3.456), '3.46%');
});

test('hypothesisStatusMeta prioritizes deployed paper badge and maps states', () => {
  assert.deepEqual(hypothesisStatusMeta({status: 'gate_passed', paper_strategy_id: 'p1'}), {label: '已部署模拟', tone: 'accent'});
  assert.deepEqual(hypothesisStatusMeta({status: 'critic_rejected'}), {label: '红队否决', tone: 'warning'});
  assert.equal(modeMeta('react_ai').label, 'AI 驱动 · ReAct');
  assert.equal(roleTraceLabel('validator'), '回测验证器');
  assert.equal(traceKindLabel('tool_call'), '调用工具');
  assert.equal(traceSummaryLabel({role: 'alpha', steps: 4, tool_calls: 3, status: 'done'}), 'Alpha 研究员 · 4 步 / 3 次工具');
});

test('groupByGeneration sorts generations and seq and specChips renders key parameters', () => {
  const groups = groupByGeneration([
    {generation: 2, seq: 2}, {generation: 1, seq: 2}, {generation: 1, seq: 1},
  ]);
  assert.deepEqual(groups.map(g => g.generation), [1, 2]);
  assert.deepEqual(groups[0].items.map(i => i.seq), [1, 2]);
  const chips = specChips({strategy: {template: 'ma_cross', parameters: {fast: 10, slow: 30}}, rules: {hold_sessions: 8, position_pct: 12}, variant: 'top'});
  assert.equal(chips[0], 'EMA 趋势交叉');
  assert.ok(chips.includes('fast=10 slow=30'));
});

test('gateSummary summarizes pass ratio or first failure reason and campaignProgress caps ratio', () => {
  assert.equal(gateSummary({status: 'done', gate: {passed: true, checks: [{passed: true}, {passed: true}], reasons: []}}), '通过 2/2 项硬门控');
  assert.match(gateSummary({status: 'done', gate: {passed: false, checks: [{passed: false}], reasons: ['回撤超限']}}), /回撤超限/);
  assert.deepEqual(campaignProgress({completed_generations: 5, config: {max_generations: 3}}), {done: 5, max: 3, ratio: 1});
});

test('evolution.js module loads cleanly and imports the pure helpers it renders', async () => {
  const {readFileSync} = await import('node:fs');
  const source = readFileSync(new URL('../src/evolution.js', import.meta.url), 'utf8');
  const vmBlock = source.match(/import\s*\{([^{}]+)\}\s*from '\.\/stock-capsule-model\.js'/);
  assert.ok(vmBlock, 'stock-capsule-model import block missing');
  const names = vmBlock[1].split(',').map(s => s.trim()).filter(Boolean);
  assert.ok(names.includes('universeCapsuleItems'));
  const mod = await import('../src/evolution.js');
  assert.equal(typeof mod.createEvolution, 'function');
});

test('every evolution-view-model export called in evolution.js is explicitly imported', async () => {
  const {readFileSync} = await import('node:fs');
  const vmSource = readFileSync(new URL('../src/evolution-view-model.js', import.meta.url), 'utf8');
  const appSource = readFileSync(new URL('../src/evolution.js', import.meta.url), 'utf8');
  const exports = [...vmSource.matchAll(/export (?:function|const) (\w+)/g)].map(m => m[1]);
  const block = appSource.match(/import\s*\{([^{}]+)\}\s*from\s*'\.\/evolution-view-model\.js'/);
  assert.ok(block);
  const imported = new Set(block[1].split(',').map(x => x.trim()).filter(Boolean));
  let checked = 0;
  for (const name of exports) {
    if (new RegExp('\\b' + name + '\\s*\\(').test(appSource)) {
      checked++;
      assert.ok(imported.has(name), `missing import for ${name}`);
    }
  }
  assert.ok(checked >= 10, `expected many exports checked, got ${checked}`);
});
