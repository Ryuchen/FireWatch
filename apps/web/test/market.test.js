import assert from 'node:assert/strict';
import test from 'node:test';
import {averages, marketBreadth, marketStamp, relatedStockReports} from '../src/market-state.js';

test('market breadth aligns exchange-local dates and excludes missing and duplicate quotes', () => {
  const quotes = new Map([
    ['AAPL', {currency: 'USD', as_of: '2026-11-27T00:30:00Z', change_pct: -2}],
    ['HSI.HK', {currency: 'HKD', as_of: '2026-11-27T07:00:00Z', change_pct: 0}],
    ['sz002815', {currency: 'CNY', as_of: '2026-11-27T07:00:00Z', change_pct: 4}],
    ['sz000001', {currency: 'CNY', as_of: null, change_pct: 10}],
  ]);
  assert.equal(marketStamp(quotes.get('AAPL')), '2026-11-26 19:30');
  assert.deepEqual(marketBreadth([...quotes.keys(), 'HSI.HK', 'MISSING'], quotes), {
    date: '2026-11-27', up: 1, down: 0, flat: 1, count: 2, average: 2,
  });
});

test('stock detail includes only related research for the current account', () => {
  const symbol = 'sz002815';
  const account = {id: 'primary', stocks: []};
  const completed = {role: 'assistant', status: 'done', content: '研究结果'};
  const workspace = {threads: [{account: 'primary', title: '研究', turns: [
    {...completed, id: 'match', resolvedSymbols: [symbol]},
    {...completed, id: 'benchmark', records: [{channel: 'benchmark', symbol}]},
  ]}], reportFiles: [
    {id: 'related', account: 'primary', title: '导入', reportFile: true, archive: {sectors: ['PCB'], symbols: ['002815.SZ']}},
    {id: 'other', account: 'other', title: '导入', reportFile: true, archive: {sectors: ['PCB'], symbols: [symbol]}},
  ]};
  assert.deepEqual(relatedStockReports(workspace, account, {}, symbol).map(({turn}) => turn.id), ['match', 'related']);
});

test('moving averages start only once the entire lookback is available', () => {
  assert.deepEqual(averages([8, 10, 12, 14].map((close) => ({close})), 3), [null, null, 10, 12]);
});

test('plan signals use the target exchange date, fresh quote and the plan comparator', async () => {
  const {conditionSignal} = await import('../src/brief-signal.js');
  const now = Date.parse('2026-11-27T18:30:00Z');
  const session = '2026-11-27';
  const condition = {symbol: 'AAPL', code: 'upper', threshold: 10};
  const q = {as_of: new Date(now).toISOString(), price: 10, volume: 10};
  assert.equal(conditionSignal(condition, session, q, now).hit, false);
  assert.equal(conditionSignal(condition, session, {...q, price: 11}, now).hit, true);
  assert.equal(conditionSignal({...condition, code: 'lower'}, session, {...q, price: 8}, now).hit, true);
  assert.equal(conditionSignal({...condition, code: 'volume'}, session, q, now).hit, true);
  assert.equal(conditionSignal(condition, session, {...q, stale: true}, now).hit, undefined);
  assert.equal(conditionSignal(condition, session, q, now + 16000).hit, undefined);
  assert.equal(conditionSignal({...condition, symbol: 'sz002815'}, session, q, now).label, '非计划交易日');
});
