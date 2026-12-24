import {price} from './market-state.js';
import { $ } from './dom.js';
import { clamp } from './format.js';
import {pullAnnotation, scheduleAnnotationPush, deleteAnnotationsForAccount} from './workspace-sync.js';

const types = {line: '线段', rectangle: '矩形'};
const limit = 80;
const storagePrefix = 'firewatch.chart-annotations.v1:';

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
  deleteAnnotationsForAccount(account);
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

function corners(shape) {
  return shape.type === 'line' ? [['start', 'start'], ['end', 'end']]
    : [['start', 'start'], ['start', 'end'], ['end', 'start'], ['end', 'end']];
}

export function hitAnnotation(shapes, selected, x, y, project, tolerance = 8) {
  const current = shapes[selected];
  if (current) {
    const handle = corners(current).find(([time, price]) => {
      const point = project(current[time].time, current[price].price);
      return Math.hypot(x - point.x, y - point.y) <= tolerance;
    });
    if (handle) return {index: selected, handle};
  }
  const index = shapes.findLastIndex(({type, start, end}) => {
    const a = project(start.time, start.price), b = project(end.time, end.price);
    if (![a.x, a.y, b.x, b.y].every(Number.isFinite)) return false;
    if (type === 'rectangle') return x >= Math.min(a.x, b.x) - tolerance && x <= Math.max(a.x, b.x) + tolerance
      && y >= Math.min(a.y, b.y) - tolerance && y <= Math.max(a.y, b.y) + tolerance;
    const dx = b.x - a.x, dy = b.y - a.y;
    const t = clamp(((x - a.x) * dx + (y - a.y) * dy) / (dx ** 2 + dy ** 2 || 1), 0, 1);
    return Math.hypot(x - a.x - t * dx, y - a.y - t * dy) <= tolerance;
  });
  return index < 0 ? null : {index};
}

export function adjustAnnotation(shape, handle, bars, amount, times, indexes) {
  const {start, end} = shape;
  const a = indexes.get(start.time), b = indexes.get(end.time), last = times.length - 1;
  if (!Number.isInteger(a) || !Number.isInteger(b)) return shape;
  const priceAt = (value, delta) => Number(Math.max(0, value + delta).toPrecision(10));
  if (!handle) {
    const offset = clamp(bars, -Math.min(a, b), last - Math.max(a, b));
    const delta = Math.max(amount, -Math.min(start.price, end.price));
    if (!offset && !delta) return shape;
    return annotationShape(shape.type, {time: times[a + offset], price: priceAt(start.price, delta)},
      {time: times[b + offset], price: priceAt(end.price, delta)}) ?? shape;
  }
  const [time, price] = handle;
  const result = {start: {...start}, end: {...end}};
  if (bars) result[time].time = times[clamp(indexes.get(result[time].time) + bars, 0, last)];
  if (amount) result[price].price = priceAt(result[price].price, amount);
  return annotationShape(shape.type, result.start, result.end) ?? shape;
}

export function createChartAnnotations(canvas, redraw) {
  const controls = [...document.querySelectorAll('[data-chart-tool]')];
  const undo = $('detail-chart-undo'), status = $('detail-drawing-status');
  const log = $('detail-drawing-log'), records = $('detail-drawing-records');
  const form = $('detail-drawing-edit'), remove = $('detail-chart-delete');
  let key, shapes = [], mode = 'pan', anchor, cursor, pointer, preview, selected = -1, times = [], indexes, currentAccount;

  function renderSelection() {
    const shape = shapes[selected];
    form.hidden = remove.disabled = !shape || mode !== 'edit';
    for (const [index, item] of [...records.querySelectorAll('button')].entries()) {
      item.setAttribute('aria-pressed', String(index === selected && mode === 'edit'));
    }
    if (!form.hidden) for (const key of ['start', 'end']) {
      form.elements[key + 'Time'].value = shape[key].time;
      form.elements[key + 'Price'].value = shape[key].price;
    }
  }

  function renderRecords() {
    undo.disabled = !shapes.length;
    log.hidden = !shapes.length;
    $('detail-drawing-count').textContent = shapes.length ? shapes.length + ' 个' : '';
    records.replaceChildren(...shapes.map(({type, start, end}, index) => {
      const item = document.createElement('li');
      const control = document.createElement('button');
      const label = ({time, price: value}) => time.slice(0, 16).replace('T', ' ') + ' · ' + price(value);
      control.type = 'button';
      control.className = 'button';
      control.textContent = types[type] + '　' + label(start) + ' → ' + label(end);
      control.addEventListener('click', () => {
        setMode('edit');
        select(index);
      });
      item.append(control);
      return item;
    }));
    renderSelection();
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
    scheduleAnnotationPush(key, currentAccount, next);
    return true;
  }

  function setMode(next) {
    if (pointer && canvas.hasPointerCapture(pointer.id)) canvas.releasePointerCapture(pointer.id);
    mode = next;
    anchor = cursor = pointer = preview = undefined;
    delete canvas.dataset.editCursor;
    canvas.dataset.chartTool = mode;
    for (const control of controls) control.setAttribute('aria-pressed', String(control.dataset.chartTool === mode));
    status.textContent = next === 'pan' ? '' : next === 'edit' ? '点选标注后拖动整体或端点。方向键移动，Delete 删除，Esc 退出。也可在标注记录中编辑端点。'
      : '在价格区拖动或点选两个端点。键盘可用方向键定位，Enter 设点，Esc 退出。';
    renderSelection();
    redraw();
  }

  function select(index) {
    selected = index;
    renderSelection();
    status.textContent = shapes[index] ? '已选中' + types[shapes[index].type] + '。拖动整体或控制点，或在标注记录中编辑。'
      : '未选中标注，可点选图形或从标注记录中选择。';
    redraw();
  }

  function move(shape, message) {
    if (!shape || shape === shapes[selected]) return false;
    if (save(shapes.map((prior, index) => index === selected ? shape : prior))) {
      status.textContent = message;
      redraw();
      return true;
    }
    return false;
  }

  function erase(index, message) {
    const target = shapes[index];
    if (!target) return;
    const prior = selected, restoreFocus = remove === document.activeElement || undo === document.activeElement;
    selected = index === selected ? -1 : selected - Number(index < selected);
    if (save(shapes.filter((_, position) => index !== position))) {
      status.textContent = message ?? '已删除' + types[target.type] + '。';
      if (restoreFocus) canvas.focus({preventScroll: true});
      redraw();
    } else selected = prior;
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
    erase(shapes.length - 1, '已撤销最近标注。');
  });
  remove.addEventListener('click', () => erase(selected));
  form.addEventListener('submit', (event) => {
    event.preventDefault();
    const point = (key) => ({time: form.elements[key + 'Time'].value.trim(), price: form.elements[key + 'Price'].valueAsNumber});
    const shape = annotationShape(shapes[selected]?.type, point('start'), point('end'));
    if (!shape || !indexes.has(shape.start.time) || !indexes.has(shape.end.time)) {
      status.textContent = '请选择有效的 K 线时间，且两个端点须构成有效标注。';
      return;
    }
    move(shape, '已更新标注端点。');
  });

  return {
    active: () => mode !== 'pan',
    reset(data, barIndexes) {
      key = chartAnnotationKey(data);
      currentAccount = data?.account;
      times = key ? data.rows.map(({time}) => time) : [];
      indexes = barIndexes;
      $('detail-drawing-times').replaceChildren(...times.map((time) => new Option(time, time)));
      shapes = [];
      selected = -1;
      log.open = false;
      if (key) try {
        const stored = JSON.parse(localStorage.getItem(key));
        if (Array.isArray(stored)) shapes = stored.slice(0, limit)
          .map((item) => annotationShape(item?.type, item?.start, item?.end)).filter(Boolean);
      } catch { /* Invalid saved data cannot affect the chart. */ }
      setMode('pan');
      renderRecords();
      if (key) {
        // Local cache renders instantly; the remote document syncs in the background.
        const localAtRequest = JSON.stringify(shapes);
        pullAnnotation(key, currentAccount).then((remote) => {
          if (JSON.stringify(shapes) !== localAtRequest) return; // Local edits during the pull win.
          if (remote) {
            try { localStorage.setItem(key, JSON.stringify(remote)); } catch { /* Cache write is best-effort. */ }
            shapes = remote.slice(0, limit).map((item) => annotationShape(item?.type, item?.start, item?.end)).filter(Boolean);
            renderRecords();
            redraw();
          } else if (shapes.length) {
            scheduleAnnotationPush(key, currentAccount, shapes);
          }
        }).catch(() => {});
      }
    },
    pointerDown(event, frame) {
      if (event.offsetX < frame.left || event.offsetX > frame.right || event.offsetY < frame.top || event.offsetY > frame.bottom) return;
      if (mode === 'edit') {
        const hit = hitAnnotation(shapes, selected, event.offsetX, event.offsetY, frame.project);
        select(hit?.index ?? -1);
        if (!hit) return;
        pointer = {id: event.pointerId, x: event.clientX, y: event.clientY, frame, edit: shapes[selected], handle: hit.handle};
        canvas.setPointerCapture(event.pointerId);
        return;
      }
      cursor = pointAt(event, frame);
      pointer = {id: event.pointerId, x: event.clientX, y: event.clientY, start: cursor, moved: false};
      canvas.setPointerCapture(event.pointerId);
      redraw();
    },
    pointerMove(event, frame) {
      if (mode === 'edit') {
        if (!pointer) {
          const hit = event.offsetX >= frame.left && event.offsetX <= frame.right && event.offsetY >= frame.top && event.offsetY <= frame.bottom
            ? hitAnnotation(shapes, selected, event.offsetX, event.offsetY, frame.project) : null;
          canvas.dataset.editCursor = hit?.handle ? 'resize' : hit ? 'move' : '';
          return;
        }
        if (pointer.id !== event.pointerId) return;
        const {x, y, edit, handle} = pointer;
        const dx = event.clientX - x, dy = event.clientY - y;
        if (!preview && Math.hypot(dx, dy) <= 4) return;
        canvas.dataset.editCursor = 'dragging';
        const {step, min, max, top, bottom} = pointer.frame;
        preview = adjustAnnotation(edit, handle, Math.round(dx / step), -dy * (max - min) / (bottom - top), times, indexes);
        redraw();
        return;
      }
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
      if (pointer.edit) {
        if (event.type === 'pointerup' && preview) move(preview, '已调整标注。');
        pointer = preview = undefined;
        delete canvas.dataset.editCursor;
        redraw();
        return;
      }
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
    keyDown(event, frame, selectedBar) {
      if (mode === 'pan' || !frame) return false;
      if (event.key === 'Escape') { setMode('pan'); return true; }
      if (mode === 'edit') {
        if (!shapes[selected]) return false;
        if (event.key === 'Delete' || event.key === 'Backspace') { erase(selected); return true; }
        const shifts = {ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, 1], ArrowDown: [0, -1]};
        if (!Object.hasOwn(shifts, event.key)) return false;
        const [dx, dy] = shifts[event.key];
        const scale = event.shiftKey ? 5 : 1;
        move(adjustAnnotation(shapes[selected], null, dx * scale, dy * scale * (frame.max - frame.min) / 40, times, indexes), '已移动标注。');
        return true;
      }
      if (!['ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown', 'Enter', ' '].includes(event.key)) return false;
      const visible = frame.rows;
      let index = cursor ? visible.findIndex(({time}) => time === cursor.time) : -1;
      if (index < 0) index = selectedBar;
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
      shapes.forEach((saved, index) => {
        const active = index === selected && mode === 'edit';
        const {type, start, end} = active && preview ? preview : saved;
        ctx.lineWidth = active ? 2.5 : 1.6;
        shape(type, start, end, false);
        if (!active) return;
        ctx.fillStyle = ink;
        for (const [time, price] of corners({type})) {
          const x = xAt((time === 'start' ? start : end).time), y = yAt((price === 'start' ? start : end).price);
          if (Number.isFinite(x)) ctx.fillRect(x - 4, y - 4, 8, 8);
        }
        ctx.fillStyle = fill;
      });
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
