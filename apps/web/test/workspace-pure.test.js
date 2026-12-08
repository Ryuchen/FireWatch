import assert from 'node:assert/strict';
import test from 'node:test';

import { mainland, regional, regionName } from '../src/market-workspace.js';
import { trackingStatus } from '../src/tracking.js';

// Batch 010: pin the pure (DOM-free) helpers that workspace modules export.
// These are the only business-logic-adjacent pure functions in the frontend;
// everything else in the workspace modules is DOM rendering + event wiring.

test('trackingStatus maps every known status to its Chinese label', () => {
  assert.equal(trackingStatus('queued'), '排队中');
  assert.equal(trackingStatus('running'), '取数中');
  assert.equal(trackingStatus('done'), '完成');
  assert.equal(trackingStatus('partial'), '部分完成');
  assert.equal(trackingStatus('stale'), '无新日线');
  assert.equal(trackingStatus('failed'), '失败');
  assert.equal(trackingStatus('interrupted'), '中断');
});

test('trackingStatus passes through unknown statuses unchanged', () => {
  assert.equal(trackingStatus('something-new'), 'something-new');
  assert.equal(trackingStatus(''), '');
});

test('mainland recognises CN symbols only', () => {
  assert.equal(mainland('sh600000'), true);
  assert.equal(mainland('sz000001'), true);
  assert.equal(mainland('bj000001'), true);
  assert.equal(mainland('700.HK'), false);
  assert.equal(mainland('7203.T'), false);
  assert.equal(mainland('AAPL'), false);
});

test('regional recognises JP/KR/SG symbols only', () => {
  assert.equal(regional('7203.T'), true);
  assert.equal(regional('005930.KS'), true);
  assert.equal(regional('ES35.SI'), true);
  assert.equal(regional('sh600000'), false);
  assert.equal(regional('700.HK'), false);
  assert.equal(regional('AAPL'), false);
});

test('regionName resolves the market display name via marketFor', () => {
  assert.equal(regionName('sh600000'), 'A 股');
  assert.equal(regionName('700.HK'), '港股');
  assert.equal(regionName('7203.T'), '日经');
  assert.equal(regionName('005930.KS'), '韩国');
  assert.equal(regionName('ES35.SI'), '新加坡');
  assert.equal(regionName('AAPL'), '美股');
});
