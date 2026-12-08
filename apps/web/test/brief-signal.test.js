import assert from 'node:assert/strict';
import test from 'node:test';

import {conditionSignal} from '../src/brief-signal.js';

// brief-signal.js builds one Intl.DateTimeFormat per market from state.js `markets`
// (sv-SE, dateStyle short, the market's timeZone). Replicate the CN clock here so the
// tests can pass a `session` string that matches what the module computes internally.
const cnClock = new Intl.DateTimeFormat('sv-SE', {timeZone: 'Asia/Shanghai', dateStyle: 'short'});

const NOW = Date.parse('2026-12-08T09:00:00+08:00');
const SESSION = cnClock.format(NOW);
const SAME_DAY = '2026-12-08T09:00:00+08:00';
const OTHER_DAY = '2026-12-07T09:00:00+08:00';
const QUOTE = {as_of: SAME_DAY, volume: 2000, price: 10, stale: false};
const COND = (code, threshold, symbol = 'sh600000') => ({symbol, code, threshold});

test('conditionSignal: missing session -> 非计划交易日', () => {
  const result = conditionSignal(COND('volume', 1000), null, QUOTE, NOW);
  assert.deepEqual(result, {label: '非计划交易日'});
});

test('conditionSignal: session does not match market clock -> 非计划交易日', () => {
  const result = conditionSignal(COND('volume', 1000), 'not-a-session', QUOTE, NOW);
  assert.deepEqual(result, {label: '非计划交易日'});
});

test('conditionSignal: quote from another trading day -> 等待当日报价', () => {
  const result = conditionSignal(COND('volume', 1000), SESSION, {...QUOTE, as_of: OTHER_DAY}, NOW);
  assert.deepEqual(result, {label: '等待当日报价'});
});

test('conditionSignal: unparseable as_of -> 等待当日报价', () => {
  const result = conditionSignal(COND('volume', 1000), SESSION, {...QUOTE, as_of: 'not-a-date'}, NOW);
  assert.deepEqual(result, {label: '等待当日报价'});
});

test('conditionSignal: missing actual value -> 数据不足', () => {
  const result = conditionSignal(COND('volume', 1000), SESSION, {...QUOTE, volume: undefined}, NOW);
  assert.deepEqual(result, {label: '数据不足'});
});

test('conditionSignal: missing threshold -> 数据不足', () => {
  const result = conditionSignal(COND('volume', undefined), SESSION, QUOTE, NOW);
  assert.deepEqual(result, {label: '数据不足'});
});

test('conditionSignal: stale quote -> 延时快照 with actual', () => {
  const result = conditionSignal(COND('volume', 1000), SESSION, {...QUOTE, stale: true}, NOW);
  assert.deepEqual(result, {actual: 2000, label: '延时快照'});
});

test('conditionSignal: quote older than 15s -> 延时快照', () => {
  const result = conditionSignal(COND('volume', 1000), SESSION, {...QUOTE, as_of: '2026-12-08T08:59:00+08:00'}, NOW);
  assert.deepEqual(result, {actual: 2000, label: '延时快照'});
});

test('conditionSignal: quote more than 10s in the future -> 延时快照', () => {
  const result = conditionSignal(COND('volume', 1000), SESSION, {...QUOTE, as_of: '2026-12-08T09:00:20+08:00'}, NOW);
  assert.deepEqual(result, {actual: 2000, label: '延时快照'});
});

test('conditionSignal: volume at/above threshold -> 量能达标', () => {
  const result = conditionSignal(COND('volume', 1000), SESSION, QUOTE, NOW);
  assert.deepEqual(result, {actual: 2000, hit: true, label: '量能达标'});
});

test('conditionSignal: volume below threshold -> 跟踪中', () => {
  const result = conditionSignal(COND('volume', 3000), SESSION, QUOTE, NOW);
  assert.deepEqual(result, {actual: 2000, hit: false, label: '跟踪中'});
});

test('conditionSignal: upper code above threshold -> 盘中触达', () => {
  const result = conditionSignal(COND('upper', 9), SESSION, QUOTE, NOW);
  assert.deepEqual(result, {actual: 10, hit: true, label: '盘中触达'});
});

test('conditionSignal: upper code at threshold (strict >) -> 跟踪中', () => {
  const result = conditionSignal(COND('upper', 10), SESSION, QUOTE, NOW);
  assert.deepEqual(result, {actual: 10, hit: false, label: '跟踪中'});
});

test('conditionSignal: lower/default code below threshold -> 盘中触达', () => {
  const result = conditionSignal(COND('lower', 11), SESSION, QUOTE, NOW);
  assert.deepEqual(result, {actual: 10, hit: true, label: '盘中触达'});
});

test('conditionSignal: lower/default code at threshold (strict <) -> 跟踪中', () => {
  const result = conditionSignal(COND('lower', 10), SESSION, QUOTE, NOW);
  assert.deepEqual(result, {actual: 10, hit: false, label: '跟踪中'});
});