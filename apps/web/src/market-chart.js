import {percent, price, quantity} from './market-state.js';
import {latestWindow, panWindow, resizeWindow, zoomWindow} from './chart-window.js';
import {priceStudies, lowerStudy} from './chart-indicators.js';
import {chanLayerNames, chanStructure, chanWindow} from './chart-chan.js';
import {createChartAnnotations} from './chart-annotations.js';
import { $ } from './dom.js';

function label(time) {
  return time.length === 10 ? time : time.slice(0, 16).replace('T', ' ');
}

const hasVolume = row => Number.isFinite(row.volume) && row.volume >= 0;
const seriesTime = time => time.length > 10 ? label(time).slice(5) : label(time);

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

export function createMarketChart(canvas, range, readout, onWindow, onChanResearch) {
  const ctx = canvas.getContext('2d');
  const overview = $('detail-overview-canvas'), overviewCtx = overview.getContext('2d');
  const volumeCanvas = $('detail-volume-canvas'), volumeCtx = volumeCanvas.getContext('2d');
  const priceTip = $('detail-price-tip'), tipTime = priceTip.querySelector('time'), tipValue = priceTip.querySelector('strong');
  const volumeSelection = $('detail-volume-selection'), volumeTime = $('detail-volume-time'), volumeValue = $('detail-volume-value');
  const volumeStatus = $('detail-volume-status'), volumeAxis = $('detail-volume-axis'), volumeCoverage = $('detail-volume-coverage');
  const controls = $('detail-window-controls'), inspectControls = $('detail-chart-inspect');
  const navigator = $('detail-navigator'), brush = $('detail-brush');
  const preset = $('detail-window'), zoomIn = $('detail-zoom-in'), zoomOut = $('detail-zoom-out');
  const studyControls = $('detail-chart-tools'), mainStudy = $('detail-main-study'), lowerSelect = $('detail-lower-study');
  const chanControls = [...document.querySelectorAll('[data-chan-layer]')], chanResearch = $('detail-chan-research');
  const chanNotes = $('detail-chan-notes'), legend = $('detail-study-legend');
  const handles = [...brush.querySelectorAll('[data-edge]')];
  const font = '11px ' + getComputedStyle(canvas).fontFamily;
  let full = [], rows = [], line = false, reference, selected = 0;
  let overlays = [], lower = {lines: []}, chan, chartData, chanContext, layers = new Set(), barIndexes = new Map(), legendNodes = [];
  let view = latestWindow(0, 0), presetSize = Number(preset.value), dimensions, drag;
  let wheelDistance = 0, zoomDistance = 0;
  let colors, accent, volumePeak = 0, volumeBeforePreview = null;
  const annotations = createChartAnnotations(canvas, draw);

  function readPalette() {
    const style = getComputedStyle(canvas);
    const token = (name) => style.getPropertyValue(name).trim();
    colors = {grid: token('--border'), text: token('--muted'), up: token('--up'), down: token('--down'),
      annotation: token('--accent'), fill: token('--chart-selection')};
    accent = ['--chart-1', '--chart-2', '--chart-3'].map(token);
  }

  function stroke(x1, y1, x2, y2) {
    ctx.beginPath(); ctx.moveTo(x1, y1); ctx.lineTo(x2, y2); ctx.stroke();
  }

  function showChan(x, y) {
    const overlapping = (start, end) => end >= view.start && start < view.end;
    ctx.save();
    ctx.fillStyle = colors.fill;
    ctx.strokeStyle = accent[1];
    ctx.setLineDash([4, 4]);
    for (const band of layers.has('zones') ? chan.zones : []) {
      if (!overlapping(band.start, band.end)) continue;
      const left = x(band.start - view.start), width = x(band.end - view.start) - left;
      const top = y(band.high), height = y(band.low) - top;
      ctx.fillRect(left, top, width, height);
      ctx.strokeRect(left, top, width, height);
    }
    for (const [key, color, width, dashed] of [['strokes', accent[1], 1.4, []], ['segments', accent[2], 2.1, [7, 4]]]) {
      if (!layers.has(key)) continue;
      ctx.strokeStyle = color;
      ctx.lineWidth = width;
      ctx.setLineDash(dashed);
      for (const {from, to} of chan[key]) {
        if (overlapping(from.index, to.index)) stroke(x(from.index - view.start), y(from.price), x(to.index - view.start), y(to.price));
      }
    }
    ctx.fillStyle = accent[2];
    for (const point of layers.has('fractals') ? chan.fractals : []) {
      if (!overlapping(point.index, point.index)) continue;
      const px = x(point.index - view.start), py = y(point.price);
      const side = point.kind === 'top' ? -1 : 1;
      ctx.beginPath(); ctx.moveTo(px, py + side * 3);
      ctx.lineTo(px - 4, py + side * 9); ctx.lineTo(px + 4, py + side * 9); ctx.fill();
    }
    ctx.restore();
  }

  function drawStudyPane(left, right, top, bottom, x, candle, trace) {
    const series = [...lower.lines, ...(lower.bars ? [lower.bars] : [])];
    const actual = series.flatMap(({values}) => values.slice(view.start, view.end).filter(Number.isFinite));
    ctx.strokeStyle = colors.grid;
    stroke(left, bottom, right, bottom);
    if (!actual.length) {
      ctx.fillStyle = colors.text;
      ctx.fillText('当前窗口样本不足', left + 9, top + 19);
      return;
    }
    const values = [...actual, ...(lower.bounds ?? []), ...(lower.levels ?? [])];
    const low = Math.min(...values), high = Math.max(...values);
    const padding = (high - low || Math.max(Math.abs(low) * .08, .01)) * .07;
    const min = low - padding, max = high + padding;
    const y = (value) => bottom - (value - min) / (max - min) * (bottom - top);
    ctx.setLineDash([3, 3]);
    for (const level of lower.levels ?? []) stroke(left, y(level), right, y(level));
    ctx.setLineDash([]);
    if (lower.bars) {
      lower.bars.values.slice(view.start, view.end).forEach((value, index) => {
        if (!Number.isFinite(value)) return;
        ctx.fillStyle = value >= 0 ? colors.up : colors.down;
        ctx.globalAlpha = .65;
        ctx.fillRect(x(index) - candle / 2, Math.min(y(value), y(0)), candle, Math.max(1, Math.abs(y(value) - y(0))));
      });
      ctx.globalAlpha = 1;
    }
    lower.lines.forEach(({values}, i) => trace(values, accent[i], y, view.start));
    ctx.fillStyle = colors.text;
    const format = lower.volumeUnits ? quantity : price;
    ctx.fillText(format(high), right + 7, top + 6);
    ctx.fillText(format(low), right + 7, bottom - 3);
  }

  function draw() {
    const size = prepare(canvas, ctx);
    if (!size || !rows.length) return;
    const {width, height} = size;
    const study = !line && lowerSelect.value !== 'none';
    const left = 12, right = width - 73, top = 13, bottom = height - (study ? 158 : 32);
    const paneTop = bottom + 25, paneBottom = height - 29;
    if (right <= left || bottom <= top) return;
    const step = (right - left) / rows.length;
    const x = (index) => left + step * (index + .5);
    const values = rows.flatMap((row) => [row.low ?? row.close, row.high ?? row.close]);
    for (const study of overlays) values.push(...study.values.slice(view.start, view.end).filter(Number.isFinite));
    if (line && Number.isFinite(reference)) values.push(reference);
    const low = Math.min(...values), high = Math.max(...values);
    const padding = Math.max(high - low, high * .02, .001) * .09;
    const min = low - padding, max = high + padding;
    const y = (value) => top + (max - value) / (max - min) * (bottom - top);
    const xAt = (time) => x(barIndexes.get(time) - view.start);
    dimensions = {left, right, top, bottom, min, max, step, rows,
      project: (time, price) => ({x: xAt(time), y: y(price)})};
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
    function trace(values, color, yAt, offset = 0) {
      ctx.beginPath();
      let connected = false;
      for (let index = 0; index < rows.length; index += 1) {
        const value = values[offset + index];
        if (!Number.isFinite(value)) { connected = false; continue; }
        if (line && index && new Date(rows[index].time) - new Date(rows[index - 1].time) > 20 * 60000) connected = false;
        if (connected) ctx.lineTo(x(index), yAt(value));
        else ctx.moveTo(x(index), yAt(value));
        connected = true;
      }
      ctx.strokeStyle = color;
      ctx.stroke();
    }
    ctx.lineWidth = 1.3;
    // Lucian UX/UI Prompt #096 · MIT License (c) 2026 Seokwoooo. https://lucianlabs.dev/uxui-prompt/
    if (line) {
      const values = rows.map(row => row.close);
      trace(values, colors.text, y);
      ctx.save();
      ctx.beginPath();
      ctx.rect(left, top, x(selected) - left, bottom - top);
      ctx.clip();
      trace(values, accent[0], y);
      ctx.restore();
    }
    ctx.lineWidth = 1;
    rows.forEach((row, index) => {
      const prior = full[view.start + index - 1]?.close ?? reference ?? row.close;
      ctx.strokeStyle = ctx.fillStyle = row.close >= (row.open ?? prior) ? colors.up : colors.down;
      if (!line) {
        ctx.beginPath(); ctx.moveTo(x(index), y(row.high)); ctx.lineTo(x(index), y(row.low)); ctx.stroke();
        ctx.fillRect(x(index) - candle / 2, Math.min(y(row.open), y(row.close)), candle, Math.max(1, Math.abs(y(row.open) - y(row.close))));
      }
    });
    overlays.forEach(({values}, index) => trace(values, accent[index], y, view.start));
    if (study) drawStudyPane(left, right, paneTop, paneBottom, x, candle, trace);
    ctx.save(); ctx.beginPath(); ctx.rect(left, top, right - left, bottom - top); ctx.clip();
    if (chan && layers.size) showChan(x, y);
    annotations.draw(ctx, xAt, y, dimensions, colors.annotation, colors.fill);
    ctx.restore();
    ctx.fillStyle = colors.text;
    for (const [index, alignment] of [[0, 'left'], [rows.length - 1, 'right']]) {
      ctx.textAlign = alignment;
      ctx.fillText(label(rows[index].time), alignment === 'left' ? left : right, height - 9);
    }
    ctx.textAlign = 'left';
    const chosen = rows[selected];
    if (chosen && !annotations.active()) {
      ctx.setLineDash([3, 3]);
      ctx.strokeStyle = colors.text;
      stroke(x(selected), top, x(selected), study ? paneBottom : bottom);
      ctx.setLineDash([]);
      ctx.fillStyle = accent[0];
      ctx.beginPath(); ctx.arc(x(selected), y(chosen.close), 3, 0, Math.PI * 2); ctx.fill();
    }
  }

  function drawVolume() {
    const size = prepare(volumeCanvas, volumeCtx);
    if (!size || !rows.length) return;
    const {width, height} = size;
    const left = 5, right = width - 5, top = 8, bottom = height - 8;
    const step = (right - left) / rows.length;
    const barWidth = Math.min(7, step * .7);
    volumeCtx.strokeStyle = colors.grid;
    for (const y of [top, (top + bottom) / 2, bottom]) {
      volumeCtx.beginPath();
      volumeCtx.moveTo(left, y);
      volumeCtx.lineTo(right, y);
      volumeCtx.stroke();
    }
    const selectedX = left + (selected + .5) * step;
    volumeCtx.fillStyle = colors.fill;
    volumeCtx.fillRect(selectedX - step / 2, top, Math.max(step, 2), bottom - top);
    rows.forEach((row, i) => {
      if (!hasVolume(row) || !volumePeak) return;
      const height = row.volume / volumePeak * (bottom - top);
      volumeCtx.fillStyle = colors.annotation;
      volumeCtx.globalAlpha = i === selected ? 1 : .45;
      volumeCtx.fillRect(left + (i + .5) * step - barWidth / 2, bottom - height, barWidth, height);
    });
    volumeCtx.globalAlpha = 1;
    volumeCtx.strokeStyle = colors.annotation;
    volumeCtx.beginPath();
    volumeCtx.moveTo(selectedX, top);
    volumeCtx.lineTo(selectedX, bottom);
    volumeCtx.stroke();
  }

  function updateVolumeWindow() {
    const known = rows.filter(hasVolume);
    volumePeak = Math.max(0, ...known.map(row => row.volume));
    volumeCanvas.hidden = volumeAxis.hidden = !known.length;
    volumeSelection.hidden = !rows.length;
    volumeStatus.hidden = Boolean(known.length);
    volumeStatus.textContent = rows.length ? '当前窗口未提供成交量。' : '暂无所选周期的成交量。';
    volumeCoverage.textContent = known.length && known.length < rows.length ? `有量数据 ${known.length}/${rows.length}` : '';
    if (!rows.length) return;
    $('detail-volume-start').textContent = seriesTime(rows[0].time);
    $('detail-volume-end').textContent = rows.length > 1 ? seriesTime(rows.at(-1).time) : '';
  }

  // Lucian UX/UI Prompt #159 · MIT License (c) 2026 Seokwoooo. https://lucianlabs.dev/uxui-prompt/
  function showPriceTip() {
    const row = rows[selected];
    if (!row || !dimensions || annotations.active()) {
      priceTip.hidden = true;
      return;
    }
    tipTime.dateTime = row.time;
    tipTime.textContent = label(row.time);
    tipValue.textContent = price(row.close);
    priceTip.hidden = false;
    const width = priceTip.offsetWidth;
    const x = dimensions.left + (selected + .5) * dimensions.step;
    priceTip.style.left = Math.max(6, Math.min(canvas.clientWidth - width - 6, x - width / 2)) + 'px';
  }

  function inspect(index) {
    if (!rows.length) return;
    selected = Math.min(rows.length - 1, Math.max(0, index));
    const row = rows[selected];
    range.value = selected;
    const volume = hasVolume(row) ? quantity(row.volume) + (chartData.volumeUnit ? ' ' + chartData.volumeUnit : '') : '暂无数据';
    range.setAttribute('aria-valuetext', `${label(row.time)}，价格 ${price(row.close)}，成交量 ${volume}`);
    volumeTime.dateTime = row.time;
    volumeTime.textContent = seriesTime(row.time);
    volumeValue.textContent = volume;
    volumeValue.classList.toggle('market-placeholder', !hasVolume(row));
    const delta = line && reference ? (row.close / reference - 1) * 100 : null;
    const summary = [label(row.time), line ? '价格 ' + price(row.close) :
      `开 ${price(row.open)} · 高 ${price(row.high)} · 低 ${price(row.low)} · 收 ${price(row.close)}`];
    if (delta !== null) summary.push(percent(delta));
    readout.textContent = summary.join('　');
    for (const {item, study, format} of legendNodes) item.textContent = study.label + ' ' + format(study.values[view.start + selected]);
    draw();
    drawVolume();
    if (!priceTip.hidden) showPriceTip();
  }

  function summarizeChan() {
    chanContext = chan && layers.size && rows.length ? chanWindow(chan, layers, chartData, view) : null;
    chanResearch.disabled = !chanContext;
    $('detail-chan-summary').textContent = !chanContext ? '' : Object.entries(chanContext.layers)
      .map(([key, {count}]) => chanLayerNames[key] + ' ' + count).join(' · ');
  }

  function refreshStudies() {
    const enabled = full.length > 0 && !line;
    overlays = enabled ? priceStudies(full, mainStudy.value) : [];
    lower = enabled ? lowerStudy(full, lowerSelect.value) : {lines: []};
    layers = new Set(chanControls.filter((control) => control.checked).map((control) => control.dataset.chanLayer));
    if (enabled && layers.size && !chan) chan = chanStructure(full);
    chanNotes.hidden = !enabled || !layers.size;
    canvas.dataset.technical = String(enabled && lowerSelect.value !== 'none');
    legendNodes = [];
    const add = (study, index, format, prefix = '') => {
      const item = document.createElement('li');
      if (index != null) item.dataset.series = String(index + 1);
      legendNodes.push({item, study: {...study, label: prefix + study.label}, format});
    };
    overlays.forEach((study, index) => add(study, index, price));
    lower.lines.forEach((study, index) => add(study, index, lower.volumeUnits ? quantity : price, '副图 '));
    if (lower.bars) add(lower.bars, null, price, '副图 ');
    legend.replaceChildren(...legendNodes.map(({item}) => item));
    summarizeChan();
    if (rows.length) inspect(selected);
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
    if (custom && rows.length && view.start === next.start && view.end === next.end) return;
    const previous = view.start + selected;
    view = next;
    rows = full.slice(view.start, view.end);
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
    summarizeChan();
    updateVolumeWindow();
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
    if (annotations.active()) annotations.pointerDown(event, dimensions);
    else capture(event, dimensions.step, 'chart');
  });
  canvas.addEventListener('pointermove', (event) => {
    if (!dimensions || !rows.length) return;
    if (annotations.active()) annotations.pointerMove(event, dimensions);
    else if (drag?.surface === 'chart' && drag.id === event.pointerId) {
      const diff = event.clientX - drag.x;
      if (Math.abs(diff) > 3) drag.moved = true;
      if (drag.moved) refreshWindow(panWindow(full.length, drag.view, -diff / drag.origin));
    } else if (event.pointerType !== 'touch') {
      const index = Math.max(0, Math.min(rows.length - 1, Math.floor((event.offsetX - dimensions.left) / dimensions.step)));
      if (index !== selected) inspect(index);
      showPriceTip();
    }
  });
  canvas.addEventListener('pointerleave', () => { if (document.activeElement !== canvas) priceTip.hidden = true; });
  canvas.addEventListener('focus', showPriceTip);
  canvas.addEventListener('blur', () => { priceTip.hidden = true; });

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
  for (const name of ['pointerup', 'pointercancel', 'lostpointercapture']) {
    canvas.addEventListener(name, (event) => annotations.pointerEnd(event, dimensions));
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
    if (annotations.keyDown(event, dimensions, selected)) {
      event.preventDefault();
      return;
    }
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
  // Lucian UX/UI Prompt #095 · MIT License (c) 2026 Seokwoooo. https://lucianlabs.dev/uxui-prompt/
  function volumeIndex(event) {
    return Math.max(0, Math.min(rows.length - 1, Math.floor((event.offsetX - 5) * rows.length / (volumeCanvas.clientWidth - 10))));
  }
  volumeCanvas.addEventListener('pointermove', event => {
    if (event.pointerType !== 'mouse' || !rows.length || volumeCanvas.clientWidth <= 10) return;
    if (volumeBeforePreview === null) volumeBeforePreview = rows[selected].time;
    const index = volumeIndex(event);
    if (index !== selected) inspect(index);
  });
  volumeCanvas.addEventListener('pointerleave', () => {
    if (volumeBeforePreview === null) return;
    const index = barIndexes.get(volumeBeforePreview);
    if (index !== undefined) inspect(index - view.start);
    volumeBeforePreview = null;
  });
  volumeCanvas.addEventListener('click', event => {
    if (volumeCanvas.clientWidth <= 10) return;
    volumeBeforePreview = null;
    inspect(volumeIndex(event));
  });
  range.addEventListener('input', () => {
    volumeBeforePreview = null;
    inspect(Number(range.value));
  });
  for (const control of [mainStudy, lowerSelect, ...chanControls]) control.addEventListener('change', refreshStudies);
  chanResearch.addEventListener('click', () => { if (chanContext) onChanResearch(chanContext); });
  for (const disclosure of [controls, studyControls]) {
    disclosure.addEventListener('keydown', (event) => {
      if (event.key !== 'Escape' || event.defaultPrevented || !disclosure.open) return;
      event.preventDefault();
      disclosure.open = false;
      disclosure.querySelector('summary').focus();
    });
  }
  new ResizeObserver(draw).observe(canvas);
  new ResizeObserver(drawOverview).observe(overview);
  new ResizeObserver(drawVolume).observe(volumeCanvas);
  readPalette();
  const onThemeChange = () => { readPalette(); draw(); drawOverview(); drawVolume(); };
  matchMedia('(prefers-color-scheme: dark)').addEventListener('change', onThemeChange);
  window.addEventListener('fw-theme-change', onThemeChange);
  document.fonts.load(font, '0123456789.,-%:').then(draw, () => {});

  return {update(data) {
    const keep = data?.keepWindow && rows.length && chartData?.symbol === data.symbol && chartData?.period === data.period;
    const previous = keep && {size: rows.length, start: rows[0].time, point: rows[selected]?.time,
      latest: view.end === full.length, follow: view.end === full.length && selected === rows.length - 1};
    chartData = data;
    if (!keep) {
      volumeBeforePreview = null;
      priceTip.hidden = true;
    }
    full = data?.rows ?? [];
    line = data?.period === 'line';
    reference = data?.previous_close;
    dimensions = undefined;
    rows = [];
    chan = null;
    barIndexes = new Map(full.map(({time}, i) => [time, i]));
    selected = wheelDistance = zoomDistance = 0;
    canvas.hidden = controls.hidden = inspectControls.hidden = $('detail-chart-support').hidden = !full.length;
    studyControls.hidden = !full.length || line;
    annotations.reset(full.length ? data : undefined, barIndexes);
    refreshStudies();
    canvas.tabIndex = full.length ? 0 : -1;
    if (full.length) {
      $('detail-window-wrap').hidden = line;
      if (previous) {
        const anchored = latestWindow(full.length, previous.size);
        const first = previous.latest ? anchored.start : barIndexes.get(previous.start) ?? view.start;
        const next = panWindow(full.length, anchored, first - anchored.start);
        selected = (barIndexes.get(previous.point) ?? next.end - 1) - view.start;
        refreshWindow(next, preset.value === 'custom', previous.follow);
      } else {
        latest();
      }
      drawOverview();
    } else {
      readout.textContent = '';
      updateVolumeWindow();
    }
  }};
}
