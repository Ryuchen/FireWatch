import test from 'node:test';
import assert from 'node:assert/strict';

import {
  campaignProgress, formatPct, gateSummary, groupByGeneration, hypothesisStatusMeta, modeMeta, specChips,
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
  assert.equal(modeMeta('deterministic').label, '纯代码');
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
