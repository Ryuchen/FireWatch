import {averages, percent, price, quantity} from './market-state.js';
import {latestWindow, panWindow, resizeWindow, zoomWindow} from './chart-window.js';

const spans = [5, 10, 20];
const $ = (id) => document.getElementById(id);

function label(time) {
  return time.length === 10 ? time : time.slice(0, 16).replace('T', ' ');
}

function prepare(canvas, ctx) {
  const width = canvas.clientWidth, height = canvas.clientHeight;
  if (!ctx || !width || !height) return null;
  const dpr = Math.min(devicePixelRatio || 1, 2);
  const pixelWidth = Math.round(width * dpr), pixelHeight = Math.round(height * dpr);
  if (canvas.width !== pixelWidth) canvas.width = pixelWidth;
  if (canvas.height !== pixelHeight) canvas.height = pixelHeight;
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.clearRect(0, 0, width, height);
  return {width, height};
}

export function createMarketChart(canvas, range, readout, onWindow) {
  const ctx = canvas.getContext('2d');
  const overview = $('detail-overview-canvas'), overviewCtx = overview.getContext('2d');
  const controls = $('detail-window-controls'), inspectControls = $('detail-chart-inspect');
  const navigator = $('detail-navigator'), brush = $('detail-brush');
  const preset = $('detail-window'), zoomIn = $('detail-zoom-in'), zoomOut = $('detail-zoom-out');
  const handles = [...brush.querySelectorAll('[data-edge]')];
  const font = '11px ' + getComputedStyle(canvas).fontFamily;
  let full = [], fullMeans = [], rows = [], means = [], line = false, reference, selected = 0;
  let view = latestWindow(0, 0), presetSize = Number(preset.value), dimensions, drag;
  let wheelDistance = 0, zoomDistance = 0;
  let colors, accent;

  function readPalette() {
    const style = getComputedStyle(canvas);
    const token = (name) => style.getPropertyValue(name).trim();
    colors = {grid: token('--border'), text: token('--muted'), up: token('--up'), down: token('--down')};
    accent = ['--chart-1', '--chart-2', '--chart-3'].map(token);
  }

  function draw() {
    const size = prepare(canvas, ctx);
    if (!size || !rows.length) return;
    const {width, height} = size;
    const left = 12, right = width - 66, top = 13, bottom = height - 113;
    const volumeTop = bottom + 25, volumeBottom = height - 29;
    if (right <= left || bottom <= top) return;
    const step = (right - left) / rows.length;
    dimensions = {left, right, step};
    const x = (index) => left + step * (index + .5);
    const values = rows.flatMap((row) => [row.low ?? row.close, row.high ?? row.close]);
    for (const mean of means) values.push(...mean.filter(Number.isFinite));
    if (line && Number.isFinite(reference)) values.push(reference);
    const low = Math.min(...values), high = Math.max(...values);
    const padding = Math.max(high - low, high * .02, .001) * .09;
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
    ctx.lineWidth = 1.3;
    if (line) trace(rows.map((row) => row.close), accent[0]);
    ctx.lineWidth = 1;
    rows.forEach((row, index) => {
      const prior = full[view.start + index - 1]?.close ?? reference ?? row.close;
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

  function drawOverview() {
    const size = prepare(overview, overviewCtx);
    if (!size || !full.length) return;
    const {width, height} = size;
    const values = full.map((point) => point.close);
    const min = Math.min(...values), max = Math.max(...values);
    overviewCtx.beginPath();
    values.forEach((value, index) => {
      const x = width * (index + .5) / values.length;
      const y = height - 6 - (value - min) * (height - 12) / (max - min || 1);
      if (index) overviewCtx.lineTo(x, y);
      else overviewCtx.moveTo(x, y);
    });
    overviewCtx.strokeStyle = accent[0];
    overviewCtx.lineWidth = 1.25;
    overviewCtx.stroke();
  }

  function refreshWindow(next, custom = true, selectLast = false) {
    if (!full.length) return;
    if (custom && view.start === next.start && view.end === next.end) return;
    const previous = view.start + selected;
    view = next;
    rows = full.slice(view.start, view.end);
    means = fullMeans.map((mean) => mean.slice(view.start, view.end));
    range.disabled = rows.length < 2;
    range.max = rows.length - 1;
    if (custom && !line) preset.value = 'custom';
    brush.style.setProperty('--window-start', view.start / full.length * 100 + '%');
    brush.style.setProperty('--window-width', rows.length / full.length * 100 + '%');
    for (const handle of handles) {
      const start = handle.dataset.edge === 'start', index = start ? view.start : view.end - 1;
      const floor = Math.min(5, full.length);
      handle.disabled = full.length <= floor;
      handle.setAttribute('aria-valuemin', start ? 0 : view.start + floor - 1);
      handle.setAttribute('aria-valuemax', start ? view.end - floor : full.length - 1);
      handle.setAttribute('aria-valuenow', index);
      handle.setAttribute('aria-valuetext', label(full[index].time));
    }
    zoomIn.disabled = rows.length <= 5;
    zoomOut.disabled = rows.length === full.length;
    $('detail-window-summary').textContent = label(rows[0].time) + ' — ' + label(rows.at(-1).time)
      + ' · ' + rows.length + (line ? ' 个分时点' : ' 根 K 线');
    inspect(selectLast ? rows.length - 1 : previous - view.start);
    onWindow(rows);
  }

  function latest() {
    preset.value = String(presetSize);
    refreshWindow(latestWindow(full.length, line ? 0 : presetSize), false, true);
  }

  function capture(event, origin, surface, edge) {
    drag = {id: event.pointerId, origin, surface, edge, x: event.clientX, view, moved: false};
    event.currentTarget.setPointerCapture(event.pointerId);
    event.currentTarget.dataset.dragging = 'true';
  }

  function release(event) {
    if (drag?.id !== event.pointerId) return;
    const prior = drag;
    drag = null;
    delete event.currentTarget.dataset.dragging;
    if (event.type === 'pointerup' && prior.surface === 'chart' && !prior.moved && dimensions) {
      inspect(Math.floor((event.offsetX - dimensions.left) / dimensions.step));
    }
  }

  canvas.addEventListener('pointerdown', (event) => {
    if (event.button !== 0 || !event.isPrimary || !dimensions || !rows.length) return;
    capture(event, dimensions.step, 'chart');
  });
  canvas.addEventListener('pointermove', (event) => {
    if (!dimensions || !rows.length) return;
    if (drag?.surface === 'chart' && drag.id === event.pointerId) {
      const diff = event.clientX - drag.x;
      if (Math.abs(diff) > 3) drag.moved = true;
      if (drag.moved) refreshWindow(panWindow(full.length, drag.view, -diff / drag.origin));
    } else if (event.pointerType !== 'touch') {
      const index = Math.max(0, Math.min(rows.length - 1, Math.floor((event.offsetX - dimensions.left) / dimensions.step)));
      if (index !== selected) inspect(index);
    }
  });

  navigator.addEventListener('pointerdown', (event) => {
    if (event.button !== 0 || !event.isPrimary || full.length <= 5) return;
    const rect = navigator.getBoundingClientRect(), edge = event.target.closest('[data-edge]')?.dataset.edge;
    const step = rect.width / full.length;
    if (!edge && !brush.contains(event.target)) {
      const index = (event.clientX - rect.left) / step;
      refreshWindow(panWindow(full.length, view, index - (view.start + view.end) / 2));
    }
    capture(event, step, 'navigator', edge);
  });
  navigator.addEventListener('pointermove', (event) => {
    if (drag?.surface !== 'navigator' || drag.id !== event.pointerId || !full.length) return;
    const offset = (event.clientX - drag.x) / drag.origin;
    refreshWindow(drag.edge ? resizeWindow(full.length, drag.view, drag.edge, drag.view[drag.edge] + offset)
      : panWindow(full.length, drag.view, offset));
  });
  for (const target of [canvas, navigator]) {
    for (const name of ['pointerup', 'pointercancel', 'lostpointercapture']) target.addEventListener(name, release);
  }

  canvas.addEventListener('wheel', (event) => {
    if (!dimensions || !rows.length) return;
    const scale = event.deltaMode === 1 ? 16 : event.deltaMode === 2 ? canvas.clientWidth : 1;
    if ((event.ctrlKey || event.metaKey) && event.deltaY) {
      event.preventDefault();
      if (event.deltaY < 0 ? zoomIn.disabled : zoomOut.disabled) {
        zoomDistance = 0;
        return;
      }
      const fraction = (event.offsetX - dimensions.left) / (dimensions.right - dimensions.left);
      zoomDistance = Math.max(-160, Math.min(160, zoomDistance + event.deltaY * scale));
      const factor = Math.exp(zoomDistance / 260);
      const next = zoomWindow(full.length, view, factor, fraction);
      if (view.start !== next.start || view.end !== next.end) {
        zoomDistance = 0;
        refreshWindow(next);
      }
    } else if (event.shiftKey || Math.abs(event.deltaX) > Math.abs(event.deltaY)) {
      const pixels = (event.deltaX || event.deltaY) * scale;
      if (rows.length === full.length || !pixels) return;
      const blocked = pixels < 0 ? view.start === 0 : view.end === full.length;
      if (blocked) return;
      event.preventDefault();
      wheelDistance += pixels / dimensions.step;
      const offset = Math.trunc(wheelDistance);
      wheelDistance -= offset;
      if (offset) refreshWindow(panWindow(full.length, view, offset));
    }
  }, {passive: false});

  canvas.addEventListener('keydown', (event) => {
    if (!rows.length || event.altKey || event.metaKey || event.ctrlKey) return;
    const step = event.shiftKey ? Math.max(1, Math.floor(rows.length / 5)) : 1;
    const left = event.key === 'ArrowLeft', right = event.key === 'ArrowRight';
    if (left || right) refreshWindow(panWindow(full.length, view, left ? -step : step));
    else if (event.key === '+' || event.key === '=') refreshWindow(zoomWindow(full.length, view, .8));
    else if (event.key === '-') refreshWindow(zoomWindow(full.length, view, 1.25));
    else if (event.key === 'Home') refreshWindow(panWindow(full.length, view, -view.start));
    else if (event.key === 'End') latest();
    else return;
    event.preventDefault();
  });
  for (const handle of handles) {
    handle.addEventListener('keydown', (event) => {
      if (event.altKey || event.metaKey || event.ctrlKey) return;
      const edge = handle.dataset.edge, amount = event.shiftKey ? 10 : 1;
      const shifts = {ArrowLeft: -amount, ArrowDown: -amount, ArrowRight: amount, ArrowUp: amount, PageUp: 10, PageDown: -10};
      let value;
      if (Object.hasOwn(shifts, event.key)) value = view[edge] + shifts[event.key];
      else if (event.key === 'Home') value = 0;
      else if (event.key === 'End') value = full.length;
      else return;
      event.preventDefault();
      refreshWindow(resizeWindow(full.length, view, edge, value));
    });
  }

  preset.addEventListener('change', () => {
    presetSize = Number(preset.value);
    latest();
  });
  $('detail-latest').addEventListener('click', latest);
  zoomIn.addEventListener('click', () => refreshWindow(zoomWindow(full.length, view, .8)));
  zoomOut.addEventListener('click', () => refreshWindow(zoomWindow(full.length, view, 1.25)));
  range.addEventListener('input', () => inspect(Number(range.value)));
  new ResizeObserver(draw).observe(canvas);
  new ResizeObserver(drawOverview).observe(overview);
  readPalette();
  matchMedia('(prefers-color-scheme: dark)').addEventListener('change', () => { readPalette(); draw(); drawOverview(); });
  document.fonts.load(font, '0123456789.,-%:').then(draw, () => {});

  return {update(data) {
    full = data?.rows ?? [];
    line = data?.period === 'line';
    fullMeans = line ? [] : spans.map((span) => averages(full, span));
    reference = data?.previous_close;
    dimensions = undefined;
    rows = [];
    selected = wheelDistance = zoomDistance = 0;
    controls.hidden = inspectControls.hidden = !full.length;
    canvas.tabIndex = full.length ? 0 : -1;
    if (full.length) {
      $('detail-window-wrap').hidden = line;
      latest();
      drawOverview();
    } else {
      readout.textContent = '';
      draw();
    }
  }};
}
