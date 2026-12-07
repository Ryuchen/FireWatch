import test from 'node:test';
import assert from 'node:assert/strict';
import fc from 'fast-check';
import {safeReportLink} from '../src/report-format.js';
import {parseSources} from '../src/state.js';
import {currencies} from '../src/paper-state.js';
import {archiveLimit} from '../src/report-archive.js';
import {latestWindow, panWindow, zoomWindow, resizeWindow} from '../src/chart-window.js';
import {compareSortValues, nextTableSort} from '../src/table-sort.js';

const CONTROL = /[\u0000-\u001f\u007f]/;
const NULLISH = [null, undefined, '', '—', '–', '--'];

test('safeReportLink obeys the scheme/credential/anchor contract', () => {
  fc.assert(fc.property(fc.string(), (raw) => {
    const out = safeReportLink(raw);
    if (CONTROL.test(raw)) return out === null;
    if (raw.startsWith('#')) return out === (raw.length > 1 ? raw : null);
    if (out === null) return true;
    let url;
    try {
      url = new URL(raw);
    } catch {
      return false;
    }
    return ['https:', 'http:'].includes(url.protocol) && !url.username && !url.password && out === url.href;
  }), {numRuns: 800});
});

test('safeReportLink rejects dangerous schemes and credentials', () => {
  fc.assert(fc.property(fc.constantFrom('javascript:', 'data:', 'vbscript:', 'file:', 'ftp:', 'ws:'),
    fc.string({minLength: 0, maxLength: 8}),
    (scheme, rest) => assert.equal(safeReportLink(scheme + rest), null)), {numRuns: 200});
  for (const raw of ['https://u@x/', 'https://u:p@x/', 'http://p@q/']) {
    assert.equal(safeReportLink(raw), null);
  }
  assert.equal(safeReportLink('HTTPS://Example.COM/a'), 'https://example.com/a');
  assert.equal(safeReportLink('#sec'), '#sec');
  assert.equal(safeReportLink('#'), null);
});

test('chart-window: latest/pan/zoom/resize keep bounds, width, and zoom anchor', () => {
  fc.assert(fc.property(fc.integer({min: 1, max: 200}), (total) => {
    const min = Math.min(5, total);

    fc.assert(fc.property(fc.oneof(fc.integer({min: -50, max: 400}), fc.constant(0)), (length) => {
      const w = latestWindow(total, length);
      const count = length ? Math.min(total, Math.max(min, Math.round(length))) : total;
      assert.equal(w.end, total);
      assert.equal(w.start, total - count);
      assert.ok(w.start >= 0 && w.end <= total);
      assert.ok(w.end - w.start >= min);
    }), {numRuns: 60});

    const validView = fc.integer({min: 0, max: total - min})
      .chain(start => fc.integer({min, max: total - start})
        .map(width => ({start, end: start + width})));

    fc.assert(fc.property(validView, fc.integer({min: -300, max: 300}), (view, offset) => {
      const p = panWindow(total, view, offset);
      const length = view.end - view.start;
      assert.equal(p.end - p.start, length, 'pan preserves width');
      assert.ok(p.start >= 0 && p.end <= total);
      assert.equal(p.start, Math.min(total - length, Math.max(0, view.start + Math.round(offset))));
    }), {numRuns: 80});

    fc.assert(fc.property(validView, fc.double({min: 0.05, max: 20, noNaN: true}),
      fc.double({min: -1, max: 2, noNaN: true}), (view, factor, fraction) => {
        const z = zoomWindow(total, view, factor, fraction);
        const length = view.end - view.start;
        const next = Math.min(total, Math.max(min, Math.round(length * factor)));
        const at = Math.min(1, Math.max(0, fraction));
        assert.ok(z.end - z.start >= min && z.end - z.start <= total);
        assert.ok(z.start >= 0 && z.end <= total);
        assert.equal(z.end - z.start, next);
        const raw = view.start + (length - next) * at;
        assert.equal(z.start, Math.min(total - next, Math.max(0, Math.round(raw))));
        if (raw >= 0 && raw <= total - next) {
          assert.ok(Math.abs(z.start - raw) <= 0.5 + 1e-9, 'zoom anchor preserved when unclamped');
        }
      }), {numRuns: 80});

    fc.assert(fc.property(validView, fc.constantFrom('start', 'end'),
      fc.double({min: -100, max: 300, noNaN: true}), (view, edge, value) => {
        const r = resizeWindow(total, view, edge, value);
        const position = Math.round(value);
        if (edge === 'start') {
          assert.equal(r.end, view.end);
          assert.equal(r.start, Math.min(view.end - min, Math.max(0, position)));
        } else {
          assert.equal(r.start, view.start);
          assert.equal(r.end, Math.min(total, Math.max(view.start + min, position)));
        }
        assert.ok(r.end - r.start >= min);
        assert.ok(r.start >= 0 && r.end <= total);
      }), {numRuns: 80});
  }), {numRuns: 60});
});

test('documented constants stay pinned', () => {
  assert.equal(archiveLimit, 50);
  assert.deepEqual(Object.keys(currencies), ['CNY', 'HKD', 'USD', 'JPY', 'KRW', 'SGD']);
  for (const interval of [1, 3, 5, 10]) assert.equal(parseSources({interval}).interval, interval);
  for (const bad of [0, 2, 7, 11, '3', null, undefined]) assert.equal(parseSources({interval: bad}).interval, 1);
  assert.equal(parseSources({}).interval, 1);
  assert.equal(parseSources({quotes: false}).interval, 1);
});

// Restored from .ablation/round2/table-sort-properties.deferred.js (round-2 audit deferral):
// table-sort.js is tracked as of eb5929d; these property tests pin it.
test('compareSortValues: nulls last, antisymmetric, direction reverses, transitive', () => {
  const numValue = fc.oneof(fc.integer({min: -1e6, max: 1e6}),
    fc.double({min: -1e6, max: 1e6, noNaN: true}));
  fc.assert(fc.property(numValue, fc.constantFrom(...NULLISH), (v, n) => {
    for (const dir of ['asc', 'desc']) {
      assert.ok(compareSortValues(n, v, 'number', dir) > 0, 'null sorts last in asc');
      assert.ok(compareSortValues(v, n, 'number', dir) < 0, 'null sorts last in desc');
    }
    assert.equal(compareSortValues(n, n, 'number', 'asc'), 0);
  }), {numRuns: 300});

  fc.assert(fc.property(numValue, numValue, fc.constantFrom('asc', 'desc'), (a, b, dir) => {
    // === treats -0 and 0 as equal; strictEqual (Object.is) would not.
    assert.ok(Math.sign(compareSortValues(a, b, 'number', dir)) === -Math.sign(compareSortValues(b, a, 'number', dir)));
    assert.ok(compareSortValues(a, b, 'number', 'desc') === -compareSortValues(a, b, 'number', 'asc'));
  }), {numRuns: 300});

  fc.assert(fc.property(numValue, numValue, numValue, (a, b, c) => {
    const le = (x, y) => compareSortValues(x, y, 'number', 'asc') <= 0;
    if (le(a, b) && le(b, c)) assert.ok(le(a, c), 'numeric order is transitive');
  }), {numRuns: 300});

  const textNonNull = fc.string({minLength: 1, maxLength: 6})
    .map(s => s.trim())
    .filter(s => s !== '' && s !== '—' && s !== '–' && s !== '--');
  fc.assert(fc.property(textNonNull, textNonNull, (a, b) => {
    assert.ok(Math.sign(compareSortValues(a, b, 'text', 'asc')) === -Math.sign(compareSortValues(b, a, 'text', 'asc')));
  }), {numRuns: 200});

  // fc.date() can emit Invalid Date in fast-check 4.x (~0.3% of draws, even with
  // min/max); map integers to ISO strings so the generator is total.
  const isoDate = fc.integer({min: Date.UTC(2000, 0, 1), max: Date.UTC(2030, 0, 1)})
    .map(ms => new Date(ms).toISOString());
  fc.assert(fc.property(isoDate, (iso) => {
    const other = new Date(Date.parse(iso) + 86400000).toISOString();
    assert.equal(compareSortValues(iso, iso, 'date', 'asc'), 0);
    assert.ok(compareSortValues(iso, other, 'date', 'asc') < 0, 'date compares as epoch');
  }), {numRuns: 100});
  // Counterexample found by property testing (2026-12-07, seed -361955475):
  // Invalid Date must sink like any nullish value — Date.parse("Invalid Date")
  // is NaN → comparable() null, and the null path precedes direction negation.
  const invalid = new Date(NaN);
  for (const dir of ['asc', 'desc']) {
    assert.ok(compareSortValues(invalid, 5, 'date', dir) > 0, 'Invalid Date sorts last');
    assert.ok(compareSortValues(5, invalid, 'date', dir) < 0);
    assert.equal(compareSortValues(invalid, invalid, 'date', dir), 0);
    assert.ok(compareSortValues('Invalid Date', 5, 'date', dir) > 0, 'unparseable string sorts last');
  }
});

test('nextTableSort: three-click cycle, first-direction defaults, column switch', () => {
  const column = fc.record({
    key: fc.array(fc.constantFrom('a', 'b', 'c'), {minLength: 1, maxLength: 2}).map(parts => parts.join('')),
    type: fc.constantFrom('text', 'number', 'date'),
    first: fc.option(fc.constantFrom('asc', 'desc'), {nil: undefined}),
  });
  fc.assert(fc.property(column, (col) => {
    const first = col.first || (col.type === 'text' ? 'asc' : 'desc');
    let state = {key: '', direction: ''};
    const seen = [state];
    for (let i = 0; i < 3; i += 1) {
      state = nextTableSort(state, col);
      seen.push(state);
    }
    assert.deepEqual(seen[3], {key: '', direction: ''}, 'three clicks return to default order');
    for (const s of seen) assert.ok(['asc', 'desc', ''].includes(s.direction));
    assert.equal(seen[1].direction, first);
    assert.equal(seen[2].direction, first === 'asc' ? 'desc' : 'asc');
    const other = nextTableSort({key: 'zzz', direction: 'desc'}, col);
    assert.deepEqual(other, {key: col.key, direction: first}, 'switching columns restarts the cycle');
  }), {numRuns: 200});
});