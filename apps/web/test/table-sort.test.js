import assert from 'node:assert/strict';
import test from 'node:test';
import {compareSortValues, nextTableSort} from '../src/table-sort.js';

test('signed raw values sort by magnitude and missing quotes always sort last', () => {
  const rows = [null, 2.001, -12, ' ', 0, '—', 2.0001, NaN];
  for (const [direction, expected] of [['asc', [-12, 0, 2.0001, 2.001]], ['desc', [2.001, 2.0001, 0, -12]]]) {
    const sorted = rows.toSorted((a, b) => compareSortValues(a, b, 'number', direction));
    assert.deepEqual(sorted.slice(0, 4), expected);
    assert.deepEqual(sorted.slice(4), [null, ' ', '—', NaN]);
  }
});

test('timestamps with different offsets and numeric parts of labels use their real order', () => {
  assert.ok(compareSortValues('2025-08-01T10:00:00+08:00', '2025-08-01T03:00:00Z', 'date', 'asc') < 0);
  assert.ok(compareSortValues('第2组', '第10组', 'text', 'asc') < 0);
  assert.equal(compareSortValues(2, 2, 'number', 'asc'), 0);
});

test('each field cycles through both directions and then the original order', () => {
  for (const [column, first] of [[{key: 'name', type: 'text'}, 'asc'], [{key: 'when', type: 'date'}, 'desc'],
    [{key: 'rank', type: 'number', first: 'asc'}, 'asc']]) {
    const start = nextTableSort({key: 'previous', direction: 'desc'}, column);
    assert.deepEqual(start, {key: column.key, direction: first});
    const reverse = nextTableSort(start, column);
    assert.deepEqual(reverse, {key: column.key, direction: first === 'asc' ? 'desc' : 'asc'});
    assert.deepEqual(nextTableSort(reverse, column), {key: '', direction: ''});
  }
});
