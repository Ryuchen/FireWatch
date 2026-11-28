import {averages} from './market-state.js';

const line = (label, values) => ({label, values});
const closeOf = (rows) => rows.map(({close}) => close);

function smooth(values, span, alpha) {
  let count = 0, seed = 0, current;
  return values.map((value) => {
    if (!Number.isFinite(value)) {
      count = seed = 0;
      current = undefined;
      return null;
    }
    if (count < span) {
      seed += value;
      count += 1;
      if (count < span) return null;
      current = seed / span;
    } else current += (value - current) * alpha;
    return current;
  });
}

const ema = (values, span) => smooth(values, span, 2 / (span + 1));
const wilder = (values, span) => smooth(values, span, 1 / span);
const difference = (a, b) => a.map((value, index) =>
  value === null || b[index] === null ? null : value - b[index]);

export function priceStudies(rows, kind) {
  if (kind === 'ma') return [5, 10, 20].map((span) => line('MA' + span, averages(rows, span)));
  const closes = closeOf(rows);
  if (kind === 'ema') return [12, 26].map((span) => line('EMA' + span, ema(closes, span)));
  if (kind !== 'boll') return [];
  const mean = averages(rows, 20);
  const bands = mean.map((value, index) => value === null ? null : Math.sqrt(closes.slice(index - 19, index + 1)
    .reduce((total, close) => total + (close - value) ** 2, 0) / 20) * 2);
  return [line('BOLL中轨', mean), line('上轨', mean.map((value, index) => value === null ? null : value + bands[index])),
    line('下轨', difference(mean, bands))];
}

function movement(rows) {
  return rows.map((row, index) => {
    if (!index) return {range: null, positive: null, negative: null};
    const prior = rows[index - 1];
    const up = row.high - prior.high, down = prior.low - row.low;
    return {range: Math.max(row.high - row.low, Math.abs(row.high - prior.close), Math.abs(row.low - prior.close)),
      positive: up > down && up > 0 ? up : 0, negative: down > up && down > 0 ? down : 0};
  });
}

function stochastic(rows, span) {
  return rows.map((row, index) => {
    if (index + 1 < span) return null;
    const sample = rows.slice(index + 1 - span, index + 1);
    const high = Math.max(...sample.map((bar) => bar.high)), low = Math.min(...sample.map((bar) => bar.low));
    return high === low ? 50 : (row.close - low) / (high - low) * 100;
  });
}

export function lowerStudy(rows, kind) {
  const closes = closeOf(rows);
  if (kind === 'macd') {
    const dif = difference(ema(closes, 12), ema(closes, 26)), dea = ema(dif, 9);
    const bars = difference(dif, dea).map((value) => value === null ? null : value * 2);
    return {lines: [line('DIF', dif), line('DEA', dea)], bars: line('MACD', bars), levels: [0]};
  }
  if (kind === 'rsi') {
    const changes = closes.map((close, index) => index ? close - closes[index - 1] : null);
    const gains = changes.map((value) => value === null ? null : Math.max(value, 0));
    const losses = changes.map((value) => value === null ? null : Math.max(-value, 0));
    const lines = [6, 12, 24].map((span) => {
      const down = wilder(losses, span), up = wilder(gains, span);
      return line('RSI' + span, up.map((gain, index) => gain === null ? null : gain + down[index] === 0 ? 50 : gain / (gain + down[index]) * 100));
    });
    return {lines, bounds: [0, 100], levels: [30, 70]};
  }
  if (kind === 'kdj') {
    let k = 50, d = 50;
    const points = stochastic(rows, 9).map((value) => {
      if (value === null) return null;
      k = (2 * k + value) / 3;
      d = (2 * d + k) / 3;
      return {k, d, j: 3 * k - 2 * d};
    });
    return {lines: ['k', 'd', 'j'].map((key) => line(key.toUpperCase(), points.map((point) => point?.[key] ?? null))),
      bounds: [0, 100], levels: [20, 80]};
  }
  if (kind === 'atr' || kind === 'dmi') {
    const moves = movement(rows);
    const atr = wilder(moves.map(({range}) => range), 14);
    if (kind === 'atr') return {lines: [line('ATR14', atr)]};
    const directional = (key) => wilder(moves.map((move) => move[key]), 14)
      .map((value, index) => value === null ? null : atr[index] === 0 ? 0 : value / atr[index] * 100);
    const plus = directional('positive'), minus = directional('negative');
    const dx = plus.map((value, index) => value === null ? null : value + minus[index] === 0 ? 0
      : Math.abs(value - minus[index]) / (value + minus[index]) * 100);
    return {lines: [line('+DI14', plus), line('−DI14', minus), line('ADX14', wilder(dx, 14))], bounds: [0, 100]};
  }
  if (kind === 'obv') {
    let balance = 0;
    const values = rows.map(({close, volume}, index) => {
      if (!Number.isFinite(volume)) return null;
      balance += index ? Math.sign(close - closes[index - 1]) * volume : volume;
      return balance;
    });
    return {lines: [line('OBV', values)], volumeUnits: true};
  }
  if (kind === 'wr') {
    return {lines: [line('W%R14', stochastic(rows, 14).map((value) => value === null ? null : value - 100))],
      bounds: [-100, 0], levels: [-80, -20]};
  }
  if (kind === 'cci') {
    const typical = rows.map(({high, low, close}) => (high + low + close) / 3);
    const values = typical.map((value, index) => {
      if (index < 13) return null;
      const sample = typical.slice(index - 13, index + 1);
      const mean = sample.reduce((sum, number) => sum + number, 0) / 14;
      const deviation = sample.reduce((sum, number) => sum + Math.abs(number - mean), 0) / 14;
      return deviation === 0 ? 0 : (value - mean) / (.015 * deviation);
    });
    return {lines: [line('CCI14', values)], levels: [-100, 100]};
  }
  return {lines: []};
}
