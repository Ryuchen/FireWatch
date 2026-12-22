import test from 'node:test';
import assert from 'node:assert/strict';

import {
  codeForSubmit, formatCodeUpper, lastTailToken, mergeCapsules, removeCapsule, replaceTailToken, universeCapsuleItems,
} from '../src/stock-capsule-model.js';

test('formatCodeUpper and codeForSubmit always output uppercase codes', () => {
  assert.equal(formatCodeUpper('sh600037'), '600037.SH');
  assert.equal(formatCodeUpper('SZ000001'), '000001.SZ');
  assert.equal(formatCodeUpper('bj920000'), '920000.BJ');
  assert.equal(formatCodeUpper('0700.hk'), '0700.HK');
  assert.equal(formatCodeUpper('aapl'), 'AAPL');
  assert.equal(codeForSubmit('sh600037'), 'SH600037');
});

test('mergeCapsules dedupes case-insensitively and removeCapsule removes by symbol', () => {
  const merged = mergeCapsules([{symbol: 'sh600037', name: '歌华有线'}], [{symbol: 'SH600037', name: '歌华有线'}, {symbol: 'sz000001', name: '平安银行'}]);
  assert.deepEqual(merged.map(i => i.symbol), ['sh600037', 'sz000001']);
  assert.deepEqual(removeCapsule(merged, 'SH600037'), [{symbol: 'sz000001', name: '平安银行'}]);
});

test('tail token helpers replace and read the last comma segment cleanly', () => {
  assert.equal(lastTailToken('歌华, 平安银'), '平安银');
  const replaced = replaceTailToken('歌华, 平安银', '平安银行');
  assert.equal(replaceTailToken(replaced, ''), '歌华');
});

test('universeCapsuleItems builds capsule labels with uppercase codes and real names', () => {
  const items = universeCapsuleItems({symbols: ['sh600037', 'sh600536'], names: {sh600037: '歌华有线', sh600536: '中国软件'}});
  assert.equal(items.length, 2);
  assert.equal(items[0].code, '600037.SH');
  assert.equal(items[0].label, '歌华有线 · 600037.SH');
});
