function includes(a, b) {
  return (a.high >= b.high && a.low <= b.low) || (b.high >= a.high && b.low <= a.low);
}

function removeInclusions(rows) {
  const firstTrend = rows.findIndex((row, i) => i > 0 && !includes(rows[i - 1], row));
  let rising = firstTrend < 0 || rows[firstTrend].high > rows[firstTrend - 1].high;
  const bars = [];
  rows.forEach(({high, low}, index) => {
    const prior = bars.at(-1);
    const next = {high, low, highIndex: index, lowIndex: index};
    if (!prior || !includes(prior, next)) {
      if (prior) rising = high > prior.high;
      bars.push(next);
      return;
    }
    for (const field of ['high', 'low']) {
      if (rising ? next[field] > prior[field] : next[field] < prior[field]) {
        prior[field] = next[field];
        prior[field + 'Index'] = index;
      }
    }
  });
  return bars;
}

function turningPoints(bars) {
  const points = [];
  // Wait for another independent bar so the right-hand merged bar can no longer change.
  for (let center = 1; center < bars.length - 2; center += 1) {
    const [left, middle, right] = bars.slice(center - 1, center + 2);
    const up = ['high', 'low'].every((field) => middle[field] > Math.max(left[field], right[field]));
    const down = ['high', 'low'].every((field) => middle[field] < Math.min(left[field], right[field]));
    if (up || down) {
      const field = up ? 'high' : 'low';
      points.push({kind: up ? 'top' : 'bottom', price: middle[field], index: middle[field + 'Index'], center});
    }
  }
  return points;
}

function chain(points, canConnect) {
  const pivots = [];
  for (const point of points) {
    const last = pivots.at(-1);
    if (!last) pivots.push(point);
    else if (last.kind === point.kind) {
      const farther = point.kind === 'top' ? point.price > last.price : point.price < last.price;
      if (farther && (!pivots.at(-2) || canConnect(pivots.at(-2), point))) pivots[pivots.length - 1] = point;
    } else if ((point.kind === 'top' ? point.price > last.price : point.price < last.price) && canConnect(last, point)) {
      pivots.push(point);
    }
  }
  return pivots.slice(1).map((point, i) => ({from: pivots[i], to: point}));
}

function overlap(moves) {
  return {
    low: Math.max(...moves.map(({from, to}) => Math.min(from.price, to.price))),
    high: Math.min(...moves.map(({from, to}) => Math.max(from.price, to.price))),
  };
}

function zones(strokes) {
  const result = [];
  for (let index = 0; index + 2 < strokes.length; index += 1) {
    const band = overlap(strokes.slice(index, index + 3));
    if (band.low >= band.high) continue;
    let end = index + 2;
    while (end + 1 < strokes.length) {
      const {from, to} = strokes[end + 1];
      if (Math.max(from.price, to.price) <= band.low || Math.min(from.price, to.price) >= band.high) break;
      end += 1;
    }
    result.push({...band, start: strokes[index].from.index, end: strokes[end].to.index});
    index = end;
  }
  return result;
}

function segmentCandidates(strokes) {
  if (strokes.length < 5) return [];
  const points = [strokes[0].from, ...strokes.map(({to}) => to)];
  const pivots = [{...points[0], stroke: 0}];
  for (let i = 2; i < points.length - 2; i += 1) {
    const point = points[i], neighbors = [points[i - 2].price, points[i + 2].price];
    if (point.kind === 'top' ? point.price > Math.max(...neighbors) : point.price < Math.min(...neighbors)) {
      pivots.push({...point, stroke: i});
    }
  }
  return chain(pivots, (from, to) => {
    if (to.stroke - from.stroke < 3) return false;
    const band = overlap(strokes.slice(from.stroke, from.stroke + 3));
    return band.low < band.high;
  });
}

export function chanStructure(rows) {
  const fractals = turningPoints(removeInclusions(rows));
  const strokes = chain(fractals, (from, to) => to.center - from.center >= 4);
  return {fractals, strokes, segments: segmentCandidates(strokes), zones: zones(strokes)};
}

export const chanLayerNames = Object.freeze({fractals: '分型', strokes: '笔', segments: '线段候选', zones: '中枢参考'});

export function chanWindow(structure, enabled, data, view) {
  const {rows, symbol, period, adjustment} = data;
  const touches = (start, end) => end >= view.start && start < view.end;
  const pivot = ({index, price}) => ({time: rows[index].time, price});
  const layers = {};
  for (const key of Object.keys(chanLayerNames).filter((name) => enabled.has(name))) {
    const selected = structure[key].filter((item) => key === 'fractals' ? touches(item.index, item.index)
      : key === 'zones' ? touches(item.start, item.end) : touches(item.from.index, item.to.index));
    const items = selected.slice(-5).map((item) => {
      if (key === 'fractals') return {...pivot(item), kind: item.kind};
      if (key === 'zones') return {start: rows[item.start].time, end: rows[item.end].time, low: item.low, high: item.high};
      return {from: pivot(item.from), to: pivot(item.to)};
    });
    layers[key] = {count: selected.length, items};
  }
  return {symbol, period, adjustment, start: rows[view.start].time, end: rows[view.end - 1].time,
    candle_count: view.end - view.start, last_close: rows[view.end - 1].close, layers};
}
