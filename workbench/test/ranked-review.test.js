import test from 'node:test';
import assert from 'node:assert/strict';
import {screeningReviewRows} from '../src/ranked-review.js';

test('reviews the top ten visible ranked candidates with their own frozen market data', () => {
  const rows = Array.from({length: 16}, (_, i) => ({
    symbol: 's' + i, rank: i + 1, date: '2026-11-27', close: 100 + i, state: 'watch',
  })).reverse();
  rows[1].state = 'excluded';
  const visible = new Set(rows.filter(row => row.symbol !== 's2').map(row => row.symbol));
  const selected = screeningReviewRows({rows}, visible);
  assert.deepEqual(selected.map(row => row.symbol), ['s0','s1','s3','s4','s5','s6','s7','s8','s9','s10']);
  assert.match(selected.at(-1).summary, /收盘 110/);
  assert.equal(selected[0].date, '2026-11-27');
  assert.deepEqual(screeningReviewRows({rows}, new Set(['s14'])), []);
});
