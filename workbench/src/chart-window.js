const clamp = (value, min, max) => Math.min(max, Math.max(min, value));

export function latestWindow(total, length) {
  const count = length ? clamp(Math.round(length), Math.min(5, total), total) : total;
  return {start: total - count, end: total};
}

export function panWindow(total, view, offset) {
  const length = view.end - view.start;
  const start = clamp(view.start + Math.round(offset), 0, total - length);
  return {start, end: start + length};
}

export function zoomWindow(total, view, factor, fraction = .5) {
  const length = view.end - view.start;
  const next = clamp(Math.round(length * factor), Math.min(5, total), total);
  const at = clamp(fraction, 0, 1);
  const start = clamp(Math.round(view.start + (length - next) * at), 0, total - next);
  return {start, end: start + next};
}

export function resizeWindow(total, view, edge, value) {
  const minimum = Math.min(5, total);
  const position = Math.round(value);
  return edge === 'start'
    ? {start: clamp(position, 0, view.end - minimum), end: view.end}
    : {start: view.start, end: clamp(position, view.start + minimum, total)};
}
