import test from 'node:test';
import assert from 'node:assert/strict';

import {
  arbitrationModel, arbStateMeta, calendarCardsModel, healthTableRows, providerBadgeMeta, rateLimitText,
} from '../src/data-sources-view-model.js';

test('healthTableRows only lists declared and reported channels, never feed.detail symbol keys, and treats ok=1 as healthy', () => {
  const warehouse = {
    health: [
      {provider: 'tencent', ok: 1, errors: 0, last_ok: '2026-12-22T08:00:00+00:00'},
      {provider: 'sina', ok: 0, errors: 3, last_ok: null, last_error: 'timeout'},
      {provider: 'baostock', ok: 1, errors: 0, last_ok: '2026-12-22T09:00:00+00:00'},
    ],
  };
  const feeds = {detail: {'sh000001': {primary: 'tencent', secondary: 'sina', delay_seconds: 5, state: 'agree'}}};
  const rows = healthTableRows(warehouse, feeds);
  const providers = rows.map(row => row.provider);
  assert.ok(!providers.includes('sh000001'), 'symbol keys from feeds.detail must not become channels');
  assert.equal(providers[0], 'tencent');
  assert.ok(providers.includes('baostock'));
  const tencent = rows.find(row => row.provider === 'tencent');
  assert.equal(tencent.ok, true);
  assert.equal(tencent.lastOkText, '2026-12-22 08:00');
  assert.equal(tencent.delays, '');
  const sina = rows.find(row => row.provider === 'sina');
  assert.equal(sina.ok, false);
  assert.equal(sina.errors, 3);
  assert.match(sina.delays, /声明延迟 5 秒/);
  const edgar = rows.find(row => row.provider === 'edgar');
  assert.equal(edgar.missing, true);
});

test('arbitrationModel merges warehouse agreements with live detail and computes agreeCount from merged rows', () => {
  const warehouse = {
    agreements: [
      {symbol: 'sh600000', primary: 'tencent', secondary: 'sina', diff_pct: 0, state: 'agree', checked_at: '2026-12-20T15:00:00+08:00'},
      {symbol: 'sz000001', primary: 'tencent', secondary: 'sina', diff_pct: 1.2, state: 'diverge', checked_at: '2026-12-20T15:00:00+08:00'},
    ],
  };
  const feeds = {
    diverged: ['sz000001'],
    detail: {
      'sz000001': {primary: 'tencent', secondary: 'sina', diff_pct: 0.1, state: 'agree'},
      'sh000001': {primary: 'tencent', secondary: null, diff_pct: null, state: 'single_channel'},
    },
  };
  const model = arbitrationModel(warehouse, feeds);
  assert.equal(model.rows.length, 3);
  assert.equal(model.agreeCount, 2);
  assert.equal(model.divergedCount, 1);
  const single = model.rows.find(row => row.symbol === 'sh000001');
  assert.deepEqual(arbStateMeta(single), {label: '只有单通道', tone: 'muted'});
});

test('calendarCardsModel strips market prefix, preserves CN/HK/US order and marks unavailable endpoints without fake gaps', () => {
  const calendars = new Map([
    ['HK', {market: 'HK', reference: 'HKEX', start: '2026-01-01', end: '2026-12-31', open_days: ['2026-01-02'], holes: []}],
    ['CN', {market: 'CN', reference: 'SSE', start: '2026-01-01', end: '2026-12-31', open_days: [], holes: [['2026-01-01', '2026-01-05']]}],
  ]);
  const cards = calendarCardsModel(calendars);
  assert.deepEqual(cards.map(c => c.market), ['CN', 'HK', 'US']);
  assert.equal(cards[0].name, 'A 股');
  assert.ok(cards[0].head.startsWith('基准 SSE'));
  assert.equal(cards[0].wholeRange, true);
  assert.match(cards[0].detail, /历史未回填/);
  assert.equal(cards[1].hasGap, false);
  assert.equal(cards[1].wholeRange, false);
  assert.equal(cards[2].unavailable, true);
  assert.equal(cards[2].hasGap, false);
});

test('providerBadgeMeta and rateLimitText follow provider flags and numeric limits', () => {
  assert.deepEqual(providerBadgeMeta({official: true}), {label: '官方', tone: 'accent'});
  assert.deepEqual(providerBadgeMeta({requires_key: true}), {label: '需密钥', tone: 'warning'});
  assert.deepEqual(providerBadgeMeta({requires_key: false}), {label: '免费', tone: 'down'});
  assert.equal(rateLimitText(5), '限速 5 次/秒');
  assert.equal(rateLimitText(0), '');
});
