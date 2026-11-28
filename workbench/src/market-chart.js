import {averages, percent, price, quantity} from './market-state.js';

const spans = [5, 10, 20];
const accent = ['#cbf76e', '#b5a6ff', '#7dbaff'];
const colors = {grid: '#35445d', text: '#b7c4de', up: '#ff9d98', down: '#7ee2c1'};

function label(time) {
  return time.length === 10 ? time : time.slice(0, 16).replace('T', ' ');
}

export function createMarketChart(canvas, range, readout) {
  const ctx = canvas.getContext('2d');
  const font = '10px ' + getComputedStyle(canvas).fontFamily;
  let rows = [], means = [], line = false, reference, selected = 0;
  let dimensions;

  function draw() {
    const width = canvas.clientWidth, height = canvas.clientHeight;
    if (!ctx || !width || !height) return;
    const dpr = Math.min(devicePixelRatio || 1, 2);
    const pixels = [Math.round(width * dpr), Math.round(height * dpr)];
    if (canvas.width !== pixels[0]) canvas.width = pixels[0];
    if (canvas.height !== pixels[1]) canvas.height = pixels[1];
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, width, height);
    if (!rows.length) return;
    const left = 12, right = width - 66, top = 13, bottom = height - 113;
    const volumeTop = bottom + 25, volumeBottom = height - 29;
    const step = (right - left) / rows.length;
    dimensions = {left, step};
    const x = (index) => left + step * (index + .5);
    const values = rows.flatMap((row) => [row.low ?? row.close, row.high ?? row.close]);
    for (const mean of means) values.push(...mean.filter(Number.isFinite));
    if (line && Number.isFinite(reference)) values.push(reference);
    const low = Math.min(...values), high = Math.max(...values);
    const padding = (high - low || high * .02) * .09;
    const min = low - padding, max = high + padding;
    const y = (value) => top + (max - value) / (max - min) * (bottom - top);
    const peak = Math.max(1, ...rows.map((row) => row.volume ?? 0));
    const candle = Math.min(12, Math.max(1, step * .63));

    ctx.font = font;
    for (let i = 0; i < 5; i++) {
      const value = max - (max - min) * i / 4;
      const position = y(value);
      ctx.strokeStyle = colors.grid;
      ctx.beginPath(); ctx.moveTo(left, position); ctx.lineTo(right, position); ctx.stroke();
      ctx.fillStyle = colors.text;
      ctx.fillText(price(value), right + 7, position + 4);
    }
    if (line && Number.isFinite(reference)) {
      ctx.strokeStyle = colors.text;
      ctx.setLineDash([4, 4]);
      ctx.beginPath(); ctx.moveTo(left, y(reference)); ctx.lineTo(right, y(reference)); ctx.stroke();
      ctx.setLineDash([]);
    }
    function trace(values, color) {
      ctx.beginPath();
      let connected = false;
      for (const [index, value] of values.entries()) {
        if (!Number.isFinite(value)) { connected = false; continue; }
        if (line && index && new Date(rows[index].time) - new Date(rows[index - 1].time) > 20 * 60000) connected = false;
        if (connected) ctx.lineTo(x(index), y(value));
        else ctx.moveTo(x(index), y(value));
        connected = true;
      }
      ctx.strokeStyle = color;
      ctx.stroke();
    }
    if (line) trace(rows.map((row) => row.close), accent[0]);
    rows.forEach((row, index) => {
      const prior = index ? rows[index - 1].close : reference ?? row.close;
      ctx.strokeStyle = ctx.fillStyle = row.close >= (row.open ?? prior) ? colors.up : colors.down;
      if (!line) {
        ctx.beginPath(); ctx.moveTo(x(index), y(row.high)); ctx.lineTo(x(index), y(row.low)); ctx.stroke();
        ctx.fillRect(x(index) - candle / 2, Math.min(y(row.open), y(row.close)), candle, Math.max(1, Math.abs(y(row.open) - y(row.close))));
      }
      if (row.volume > 0) {
        const barHeight = (volumeBottom - volumeTop) * row.volume / peak;
        ctx.globalAlpha = .62;
        ctx.fillRect(x(index) - candle / 2, volumeBottom - barHeight, candle, barHeight);
        ctx.globalAlpha = 1;
      }
    });
    means.forEach((mean, index) => trace(mean, accent[index]));
    ctx.strokeStyle = colors.grid;
    ctx.beginPath(); ctx.moveTo(left, volumeBottom); ctx.lineTo(right, volumeBottom); ctx.stroke();
    ctx.fillStyle = colors.text;
    ctx.fillText(quantity(peak), right + 7, volumeTop + 4);
    for (const [index, alignment] of [[0, 'left'], [rows.length - 1, 'right']]) {
      ctx.textAlign = alignment;
      ctx.fillText(label(rows[index].time), alignment === 'left' ? left : right, height - 9);
    }
    ctx.textAlign = 'left';
    const chosen = rows[selected];
    if (chosen) {
      ctx.setLineDash([3, 3]);
      ctx.strokeStyle = colors.text;
      ctx.beginPath(); ctx.moveTo(x(selected), top); ctx.lineTo(x(selected), volumeBottom); ctx.stroke();
      ctx.setLineDash([]);
      ctx.fillStyle = accent[0];
      ctx.beginPath(); ctx.arc(x(selected), y(chosen.close), 3, 0, Math.PI * 2); ctx.fill();
    }
  }

  function inspect(index) {
    if (!rows.length) return;
    selected = Math.min(rows.length - 1, Math.max(0, index));
    const row = rows[selected];
    range.value = selected;
    range.setAttribute('aria-valuetext', `${label(row.time)}，价格 ${price(row.close)}`);
    const delta = line && reference ? (row.close / reference - 1) * 100 : null;
    const summary = [label(row.time), line ? '价格 ' + price(row.close) :
      `开 ${price(row.open)} · 高 ${price(row.high)} · 低 ${price(row.low)} · 收 ${price(row.close)}`];
    if (delta !== null) summary.push(percent(delta));
    summary.push('量 ' + quantity(row.volume));
    if (!line) for (const [index, mean] of means.entries()) if (mean[selected] != null) summary.push(`MA${spans[index]} ${price(mean[selected])}`);
    readout.textContent = summary.join('　');
    draw();
  }

  canvas.addEventListener('pointermove', (event) => {
    if (!dimensions || !rows.length || event.pointerType === 'touch') return;
    const index = Math.floor((event.offsetX - dimensions.left) / dimensions.step);
    if (index !== selected) inspect(index);
  });
  range.addEventListener('input', () => inspect(Number(range.value)));
  new ResizeObserver(draw).observe(canvas);
  document.fonts.load(font, '0123456789.,-%:').then(draw, () => {});

  return {update(data, size) {
    const full = data?.rows ?? [];
    line = data?.period === 'line';
    const start = !line && size ? Math.max(0, full.length - size) : 0;
    rows = full.slice(start);
    means = line ? [] : spans.map((span) => averages(full, span).slice(start));
    reference = data?.previous_close;
    range.disabled = !rows.length;
    range.max = Math.max(0, rows.length - 1);
    if (rows.length) inspect(rows.length - 1);
    else { readout.textContent = ''; draw(); }
  }};
}
