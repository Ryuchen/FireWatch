import test from 'node:test';
import assert from 'node:assert/strict';
import {priceStudies, lowerStudy} from '../src/chart-indicators.js';
import {chanStructure, chanWindow} from '../src/chart-chan.js';
import {adjustAnnotation, annotationShape, chartAnnotationKey, hitAnnotation, removeChartAnnotations} from '../src/chart-annotations.js';

const bars = (closes) => closes.map((close) => ({close, high: close + 1, low: close - 1, volume: 100}));
const points = (values) => values.map((close) => ({high: close, low: close}));

test('overlays warm up before the first value and retain their requested periods', () => {
  const sample = bars(Array.from({length: 40}, (_, i) => 20 + i));
  const [fast, medium, slow] = priceStudies(sample, 'ma');
  assert.equal(fast.values[3], null);
  assert.equal(fast.values[4], 22);
  assert.equal(medium.values[9], 24.5);
  assert.equal(slow.values[19], 29.5);
  const [ema12, ema26] = priceStudies(sample, 'ema');
  assert.equal(ema12.values[10], null);
  assert.equal(ema12.values[12], 26.5);
  assert.equal(ema26.values[25], 32.5);
  const [middle, upper, lower] = priceStudies(sample, 'boll');
  assert.equal(lower.values[18], null);
  assert.equal(middle.values[19], 29.5);
  assert.ok(Math.abs(upper.values[19] - (29.5 + 2 * Math.sqrt(33.25))) < 1e-10);
  assert.ok(Math.abs(middle.values[19] - (upper.values[19] + lower.values[19]) / 2) < 1e-10);
});

test('lower panels use bounded or scale-aware values and leave missing warm-up rows empty', () => {
  const sample = bars(Array.from({length: 55}, (_, i) => 20 + i));
  const macd = lowerStudy(sample, 'macd');
  assert.equal(macd.bars.values[32], null);
  assert.equal(macd.lines[0].values.at(-1), 7);
  assert.equal(macd.lines[1].values.at(-1), 7);
  assert.equal(macd.bars.values.at(-1), 0);
  const [rsi] = lowerStudy(sample, 'rsi').lines;
  assert.equal(rsi.values[5], null);
  assert.equal(rsi.values.at(-1), 100);
  assert.equal(lowerStudy(sample, 'atr').lines[0].values.at(-1), 2);
  assert.equal(lowerStudy(sample, 'obv').lines[0].values.at(-1), 5500);
  assert.equal(lowerStudy(sample, 'dmi').lines[2].values.at(-1), 100);
  const flat = points(Array.from({length: 34}, () => 18)).map(({high, low}) => ({high, low, close: 18, volume: 100}));
  assert.deepEqual(lowerStudy(flat, 'kdj').lines.map(({values}) => values.at(-1)), [50, 50, 50]);
  assert.equal(lowerStudy(flat, 'rsi').lines[0].values.at(-1), 50);
  assert.equal(lowerStudy(flat, 'wr').lines[0].values.at(-1), -50);
  assert.equal(lowerStudy(flat, 'cci').lines[0].values.at(-1), 0);
});

test('Chan rules wait for independent bars and preserve original-price anchors', () => {
  assert.equal(chanStructure(bars([3, 5, 9, 7])).fractals.length, 0);
  assert.deepEqual(chanStructure(bars([3, 5, 9, 7, 6])).fractals.map(({index, kind}) => [index, kind]), [[2, 'top']]);
  const includes = [{high: 4, low: 2}, {high: 5, low: 3}, {high: 4.5, low: 3.5},
    {high: 9, low: 7}, {high: 7, low: 5}, {high: 6, low: 4}];
  assert.deepEqual(chanStructure(includes).fractals.map(({index, price}) => [index, price]), [[3, 9]]);
  const zigzag = [10, 11, 12, 13, 15, 14, 13, 12, 8, 9, 10, 11, 14, 13, 12, 11, 9, 10,
    11, 12, 13, 12, 11, 10, 7, 8, 9, 10, 16, 15, 14, 13];
  const {strokes, zones} = chanStructure(bars(zigzag));
  assert.equal(strokes.length, 6);
  assert.ok(strokes.every(({from, to}) => to.center - from.center >= 4 && from.kind !== to.kind));
  assert.deepEqual(zones, [{start: 4, end: 28, low: 8, high: 15}]);
});

test('candidate segments span at least three strokes with strictly forward endpoints', () => {
  const turns = [10, 17, 8, 15, 9, 20, 6, 16, 10, 14, 7, 21, 8, 16, 10, 13];
  const closes = turns.flatMap((value, index) => {
    if (!index) return [value];
    const previous = turns[index - 1];
    return [1, 2, 3, 4].map((p) => previous + (value - previous) * p / 4);
  });
  const {segments} = chanStructure(bars(closes));
  assert.ok(segments.length > 0);
  assert.ok(segments.every(({from, to}) => to.stroke - from.stroke >= 3 && to.index > from.index));
});

test('annotation anchors stay valid independently of the visible window and cannot cross account or period scopes', () => {
  const a = {time: '2026-11-02', price: 18}, b = {time: '2026-11-05', price: 21};
  assert.deepEqual(annotationShape('rectangle', a, b), {type: 'rectangle', start: a, end: b});
  assert.equal(annotationShape('rectangle', a, {...b, price: 18}), null);
  assert.ok(annotationShape('line', a, {...b, price: 18}));
  assert.equal(annotationShape('line', a, {...a}), null);
  const scope = {account: 'research-a', symbol: '7203.T', period: 'day', adjustment: 'raw'};
  for (const changes of [{account: 'research-b'}, {period: 'week'}, {adjustment: 'qfq'}, {symbol: 'D05.SI'}]) {
    assert.notEqual(chartAnnotationKey(scope), chartAnnotationKey({...scope, ...changes}));
  }
  assert.equal(chartAnnotationKey({...scope, period: 'line'}), null);
});

test('account cleanup deletes all its annotation keys and preserves other browser data', () => {
  const scope = {account: 'research', symbol: '7203.T', period: 'day', adjustment: 'raw'};
  const others = ['unrelated-key', chartAnnotationKey({...scope, account: 'research-2'})];
  const keys = [chartAnnotationKey(scope), ...others, chartAnnotationKey({...scope, period: 'week'})];
  const storage = {
    get length() { return keys.length; },
    key: (index) => keys[index],
    removeItem: (key) => keys.splice(keys.indexOf(key), 1),
  };
  removeChartAnnotations(storage, scope.account);
  assert.deepEqual(keys, others);
});

test('annotation hit testing selects topmost artwork and prioritizes the selected corner', () => {
  const a = {time: '2026-11-02', price: 18}, b = {time: '2026-11-05', price: 21};
  const shapes = [annotationShape('rectangle', a, b), annotationShape('line', a, b)];
  const project = (time, value) => ({x: time === a.time ? 20 : 80, y: (22 - value) * 20});
  assert.deepEqual(hitAnnotation(shapes, -1, 50, 50, project), {index: 1});
  assert.deepEqual(hitAnnotation(shapes, 0, 20, 20, project), {index: 0, handle: ['start', 'end']});
  assert.equal(hitAnnotation(shapes, -1, 4, 4, project), null);
});

test('moving an annotation preserves its range and resizing a mixed corner affects only two coordinates', () => {
  const dates = ['2026-11-02', '2026-11-03', '2026-11-04', '2026-11-05'];
  const lookup = new Map(dates.map((date, index) => [date, index]));
  const shape = annotationShape('rectangle', {time: dates[0], price: 4}, {time: dates[2], price: 7});
  const move = adjustAnnotation(shape, null, 9, -8, dates, lookup);
  assert.deepEqual([move.start, move.end], [{time: dates[1], price: 0}, {time: dates[3], price: 3}]);
  const resized = adjustAnnotation(shape, ['start', 'end'], 1, 2, dates, lookup);
  assert.deepEqual([resized.start, resized.end], [{time: dates[1], price: 4}, {time: dates[2], price: 9}]);
  assert.equal(adjustAnnotation(shape, ['start', 'start'], 2, 0, dates, lookup), shape);
});

test('Chan research snapshot includes only enabled layers and caps details to the five most recent visible items', () => {
  const rows = Array.from({length: 12}, (_, i) => ({time: '2026-11-' + String(i + 1).padStart(2, '0'), close: 10 + i}));
  const fractals = rows.map(({close}, index) => ({kind: 'top', index, price: close}));
  const structure = {fractals, zones: [{start: 0, end: 4, low: 11, high: 13}, {start: 10, end: 11, low: 15, high: 16}]};
  const data = {symbol: 'AAPL', period: 'day', adjustment: 'raw', rows};
  const result = chanWindow(structure, new Set(['fractals', 'zones']), data, {start: 3, end: 10});
  assert.deepEqual(Object.keys(result.layers), ['fractals', 'zones']);
  assert.equal(result.candle_count, 7);
  assert.equal(result.last_close, 19);
  assert.equal(result.layers.fractals.count, 7);
  assert.deepEqual(result.layers.fractals.items.map(({price}) => price), [15, 16, 17, 18, 19]);
  assert.deepEqual(result.layers.zones.items, [{start: rows[0].time, end: rows[4].time, low: 11, high: 13}]);
});
