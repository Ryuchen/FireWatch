import test from 'node:test';
import assert from 'node:assert/strict';
import {readPoolFilters, selectPoolRows} from '../src/pool-filters.js';

const rows = [
  {stock: {symbol: 'A'}, ticker: 'A', name: '甲', watched: true, quote: {price: 10, change_pct: 0, turnover_amount: 24000, previous_close: 10, high: 11, low: 9, pe: -3}},
  {stock: {symbol: 'B'}, ticker: 'B', name: '乙', watched: false, quote: {price: 20, change_pct: -2, turnover_amount: 10000, stale: true, pe: 12}},
  {stock: {symbol: 'C'}, ticker: 'C', name: '丙', watched: false},
];
const select = fields => selectPoolRows(rows, readPoolFilters(fields)).map(r => r.stock.symbol);

test('combines inclusive boundaries, quote units, identity and status; missing metrics never pass a ceiling', () => {
  assert.deepEqual(select({watched: 'yes', minimum: '0', maximum: '0', turnover_amount: '2.4', amplitude: '20', priceMax: '10', pe: '-2'}), ['A']);
  assert.deepEqual(select({pb: '0'}), []);
  assert.deepEqual(select({freshness: 'stale', q: '乙'}), ['B']);
  assert.deepEqual(select({freshness: 'missing'}), ['C']);
  assert.deepEqual(select({q: 'b'}), ['B']);
});

test('retains source ordering by default and places unquoted rows last in either sort direction', () => {
  assert.deepEqual(select({}), ['A','B','C']);
  assert.deepEqual(select({metric:'change_pct',direction:'asc'}), ['B','A','C']);
  assert.deepEqual(select({metric:'change_pct'}), ['A','B','C']);
});

test('valuation bands exclude losses, and cap ranges use hundreds of millions', () => {
  assert.deepEqual(select({peMin: '0.01', pe: '15'}), ['B']);
  const data = [{...rows[0], quote: {...rows[0].quote, float_cap: 5e8, open: 8}}];
  const match = fields => selectPoolRows(data, readPoolFilters(fields)).length;
  assert.equal(match({floatMin: '5', floatMax: '5', fromOpenMin: '25', fromOpenMax: '25'}), 1);
  assert.equal(match({floatMax: '4.9'}), 0);
  assert.equal(match({fromOpenMax: '24.99'}), 0);
  assert.deepEqual(select({fromOpenMin: '0'}), []);
});

test('orders security names and codes and compares raw quotation instants', () => {
  const values = rows.map((row, i) => ({...row, name: ['Z', 'A', 'K'][i], ticker: ['10', '2', '1'][i],
    quote: i === 2 ? undefined : {...row.quote, as_of: ['2026-12-03T08:00:00+08:00', '2026-12-03T01:00:00Z'][i]}}));
  const select = (metric, direction) => selectPoolRows(values, readPoolFilters({metric, direction})).map(row => row.stock.symbol);
  assert.deepEqual(select('name', 'asc'), ['B', 'C', 'A']);
  assert.deepEqual(select('code', 'asc'), ['C', 'B', 'A']);
  assert.deepEqual(select('quote_time', 'asc'), ['A', 'B', 'C']);
  assert.deepEqual(select('quote_time', 'desc'), ['B', 'A', 'C']);
});
