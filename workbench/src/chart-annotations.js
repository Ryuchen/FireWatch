import {price} from './market-state.js';

const types = {line: '线段', rectangle: '矩形'};
const limit = 80;
const storagePrefix = 'firewatch.chart-annotations.v1:';
const $ = (id) => document.getElementById(id);
const clamp = (value, min, max) => Math.min(max, Math.max(min, value));

export function chartAnnotationKey(data) {
  const {account, symbol, period, adjustment} = data ?? {};
  return account && symbol && period && period !== 'line'
    ? storagePrefix + JSON.stringify([account, symbol, period, adjustment ?? 'raw']) : null;
}

export function removeChartAnnotations(storage, account) {
  const prefix = storagePrefix + '[' + JSON.stringify(account) + ',';
  for (let index = storage.length - 1; index >= 0; index -= 1) {
    const key = storage.key(index);
    if (key?.startsWith(prefix)) storage.removeItem(key);
  }
}

function validPoint(point) {
  return typeof point?.time === 'string' && /^\d{4}-\d{2}-\d{2}(?:T.{1,30})?$/.test(point.time) &&
    Number.isFinite(point.price) && point.price >= 0;
}

export function annotationShape(type, start, end) {
  if (!Object.hasOwn(types, type) || !validPoint(start) || !validPoint(end)) return null;
  const horizontal = start.time !== end.time, vertical = start.price !== end.price;
  if (type === 'rectangle' ? !horizontal || !vertical : !horizontal && !vertical) return null;
  return {type, start, end};
}

export function createChartAnnotations(canvas, redraw) {
  const controls = [...document.querySelectorAll('[data-chart-tool]')];
  const undo = $('detail-chart-undo'), status = $('detail-drawing-status');
  const log = $('detail-drawing-log'), records = $('detail-drawing-records');
  let key, shapes = [], mode = 'pan', anchor, cursor, pointer;

  function renderRecords() {
    undo.disabled = !shapes.length;
    log.hidden = !shapes.length;
    $('detail-drawing-count').textContent = shapes.length ? shapes.length + ' 个' : '';
    records.replaceChildren(...shapes.map(({type, start, end}) => {
      const item = document.createElement('li');
      const label = ({time, price: value}) => time.slice(0, 16).replace('T', ' ') + ' · ' + price(value);
      item.textContent = types[type] + '　' + label(start) + ' → ' + label(end);
      return item;
    }));
  }

  function save(next) {
    if (!key) return false;
    try {
      if (next.length) localStorage.setItem(key, JSON.stringify(next));
      else localStorage.removeItem(key);
    } catch {
      status.textContent = '浏览器存储不可用，标注未保存。';
      return false;
    }
    shapes = next;
    renderRecords();
    return true;
  }

  function setMode(next) {
    if (pointer && canvas.hasPointerCapture(pointer.id)) canvas.releasePointerCapture(pointer.id);
    mode = next;
    anchor = cursor = pointer = undefined;
    canvas.dataset.chartTool = mode;
    for (const control of controls) control.setAttribute('aria-pressed', String(control.dataset.chartTool === mode));
    status.textContent = next === 'pan' ? '' : '在价格区拖动或点选两个端点。键盘可用方向键定位，Enter 设点，Esc 退出。';
    redraw();
  }

  function place(start, end) {
    const shape = annotationShape(mode, start, end);
    if (!shape) {
      anchor = start;
      status.textContent = '请移动到能形成' + types[mode] + '的另一点。';
    } else if (shapes.length >= limit) {
      anchor = undefined;
      status.textContent = '当前周期的标注已达上限，可先撤销最近一条。';
    } else if (save([...shapes, shape])) {
      anchor = undefined;
      status.textContent = '已保存' + types[mode] + '。';
    }
    redraw();
  }

  function firstPoint(point) {
    anchor = point;
    status.textContent = '已设定第一点，请选择第二点。';
    redraw();
  }

  function pointAt(event, frame) {
    const index = clamp(Math.floor((event.offsetX - frame.left) / frame.step), 0, frame.rows.length - 1);
    const fraction = clamp((event.offsetY - frame.top) / (frame.bottom - frame.top), 0, 1);
    return {time: frame.rows[index].time, price: Math.max(0, Number((frame.max - fraction * (frame.max - frame.min)).toPrecision(10)))};
  }

  for (const control of controls) control.addEventListener('click', () => {
    setMode(control.dataset.chartTool);
    if (mode !== 'pan') canvas.focus({preventScroll: true});
  });
  undo.addEventListener('click', () => {
    if (shapes.length && save(shapes.slice(0, -1))) status.textContent = '已撤销最近标注。';
    redraw();
  });

  return {
    active: () => mode !== 'pan',
    reset(data) {
      key = chartAnnotationKey(data);
      shapes = [];
      log.open = false;
      if (key) try {
        const stored = JSON.parse(localStorage.getItem(key));
        if (Array.isArray(stored)) shapes = stored.slice(0, limit)
          .map((item) => annotationShape(item?.type, item?.start, item?.end)).filter(Boolean);
      } catch { /* Invalid saved data cannot affect the chart. */ }
      setMode('pan');
      renderRecords();
    },
    pointerDown(event, frame) {
      if (event.offsetX < frame.left || event.offsetX > frame.right || event.offsetY < frame.top || event.offsetY > frame.bottom) return;
      cursor = pointAt(event, frame);
      pointer = {id: event.pointerId, x: event.clientX, y: event.clientY, start: cursor, moved: false};
      canvas.setPointerCapture(event.pointerId);
      redraw();
    },
    pointerMove(event, frame) {
      if (!pointer && (event.offsetX < frame.left || event.offsetX > frame.right ||
                       event.offsetY < frame.top || event.offsetY > frame.bottom)) {
        if (cursor) { cursor = undefined; redraw(); }
        return;
      }
      if (pointer && pointer.id !== event.pointerId) return;
      cursor = pointAt(event, frame);
      if (pointer && Math.hypot(event.clientX - pointer.x, event.clientY - pointer.y) > 4) pointer.moved = true;
      redraw();
    },
    pointerEnd(event, frame) {
      if (pointer?.id !== event.pointerId) return;
      const {start, moved} = pointer;
      pointer = undefined;
      if (event.type !== 'pointerup' || !frame) {
        cursor = undefined;
        redraw();
        return;
      }
      cursor = pointAt(event, frame);
      if (anchor || moved) place(anchor ?? start, cursor);
      else firstPoint(start);
    },
    keyDown(event, frame, selected) {
      if (mode === 'pan' || !frame) return false;
      if (event.key === 'Escape') { setMode('pan'); return true; }
      if (!['ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown', 'Enter', ' '].includes(event.key)) return false;
      const visible = frame.rows;
      let index = cursor ? visible.findIndex(({time}) => time === cursor.time) : -1;
      if (index < 0) index = selected;
      let value = cursor?.price ?? visible[index].close;
      const step = (frame.max - frame.min) / (event.shiftKey ? 8 : 40);
      if (event.key === 'ArrowLeft') index -= 1;
      if (event.key === 'ArrowRight') index += 1;
      if (event.key === 'ArrowUp') value += step;
      if (event.key === 'ArrowDown') value -= step;
      cursor = {time: visible[clamp(index, 0, visible.length - 1)].time,
        price: clamp(value, Math.max(0, frame.min), frame.max)};
      if (event.key === 'Enter' || event.key === ' ') {
        if (anchor) place(anchor, cursor);
        else firstPoint(cursor);
      } else {
        status.textContent = cursor.time.slice(0, 16).replace('T', ' ') + ' · ' + price(cursor.price);
        redraw();
      }
      return true;
    },
    draw(ctx, xAt, yAt, frame, ink, fill) {
      const shape = (type, a, b, preview) => {
        const x1 = xAt(a.time), x2 = xAt(b.time), y1 = yAt(a.price), y2 = yAt(b.price);
        if (!Number.isFinite(x1) || !Number.isFinite(x2)) return;
        ctx.setLineDash(preview ? [5, 4] : []);
        if (type === 'rectangle') {
          ctx.fillRect(Math.min(x1, x2), Math.min(y1, y2), Math.abs(x2 - x1), Math.abs(y2 - y1));
          ctx.strokeRect(Math.min(x1, x2), Math.min(y1, y2), Math.abs(x2 - x1), Math.abs(y2 - y1));
        } else {
          ctx.beginPath(); ctx.moveTo(x1, y1); ctx.lineTo(x2, y2); ctx.stroke();
        }
      };
      ctx.save();
      ctx.strokeStyle = ink; ctx.fillStyle = fill; ctx.lineWidth = 1.6;
      for (const {type, start, end} of shapes) shape(type, start, end, false);
      const start = anchor ?? (pointer?.moved ? pointer.start : null);
      if (start && cursor) shape(mode, start, cursor, true);
      if (cursor) {
        const x = xAt(cursor.time), y = yAt(cursor.price);
        ctx.setLineDash([3, 4]); ctx.lineWidth = 1;
        ctx.beginPath(); ctx.moveTo(frame.left, y); ctx.lineTo(frame.right, y);
        ctx.moveTo(x, frame.top); ctx.lineTo(x, frame.bottom); ctx.stroke();
      }
      ctx.restore();
    },
  };
}
