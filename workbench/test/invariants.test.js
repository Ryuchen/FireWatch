import test from 'node:test';
import assert from 'node:assert/strict';
import fc from 'fast-check';
import {safeReportLink} from '../src/report-format.js';
import {parseSources} from '../src/state.js';
import {currencies} from '../src/paper-state.js';
import {archiveLimit} from '../src/report-archive.js';
import {latestWindow, panWindow, zoomWindow, resizeWindow} from '../src/chart-window.js';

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