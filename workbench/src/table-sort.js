const collator = new Intl.Collator('zh-CN', {numeric: true, sensitivity: 'base'});
const controls = new WeakMap();
const valuesByRow = new WeakMap();

function comparable(value, type) {
  if (typeof value === 'string') value = value.trim();
  if (value == null || value === '' || value === '—' || value === '–' || value === '--') return null;
  if (type === 'text') return String(value);
  const number = typeof value === 'number' ? value : type === 'date' ? Date.parse(value) : Number(value);
  return Number.isFinite(number) ? number : null;
}

export function compareSortValues(a, b, type, direction) {
  const x = comparable(a, type), y = comparable(b, type);
  if (x == null || y == null) return Number(x == null) - Number(y == null);
  const order = type === 'text' ? collator.compare(x, y) : x - y;
  return direction === 'desc' ? -order : order;
}

export function nextTableSort(state, column) {
  const first = column.first || (column.type === 'text' ? 'asc' : 'desc');
  if (state.key !== column.key) return {key: column.key, direction: first};
  if (state.direction === first) return {key: column.key, direction: first === 'asc' ? 'desc' : 'asc'};
  return {key: '', direction: ''};
}

// Data-backed/paged views use the same buttons as local tables but own their ordering.
export function setSortHeaders(row, columns, state, onChange) {
  Array.from(row.cells).forEach((cell, index) => {
    const column = columns[index];
    let control = controls.get(cell);
    if (!column) {
      if (control && cell.contains(control.button)) cell.replaceChildren(...control.label.childNodes);
      controls.delete(cell);
      cell.removeAttribute('aria-sort');
      delete cell.dataset.sortType;
      return;
    }
    if (!control || !cell.contains(control.button)) {
      const doc = cell.ownerDocument;
      const button = doc.createElement('button'), label = doc.createElement('span'), icon = doc.createElement('span');
      button.type = 'button';
      button.className = 'table-sort-button';
      icon.className = 'table-sort-arrows';
      icon.setAttribute('aria-hidden', 'true');
      label.append(...cell.childNodes);
      button.append(label, icon);
      cell.append(button);
      control = {button, label};
      controls.set(cell, control);
      button.addEventListener('click', () => control.change(control.next));
    }
    if (column.label && control.label.textContent !== column.label) control.label.textContent = column.label;
    const label = control.label.textContent.trim();
    const active = state.key === column.key && Boolean(state.direction);
    control.next = nextTableSort(state, column);
    control.change = onChange;
    cell.dataset.sortType = column.type;
    control.button.dataset.sortKey = column.key;
    if (active) cell.setAttribute('aria-sort', state.direction === 'asc' ? 'ascending' : 'descending');
    else cell.removeAttribute('aria-sort');
    const action = control.next.direction === 'asc' ? '按' + label + '升序排列'
      : control.next.direction === 'desc' ? '按' + label + '降序排列' : '恢复默认顺序';
    control.button.title = action;
    control.button.setAttribute('aria-label', label + '，' + (control.next.direction === 'asc'
      ? '切换为升序' : control.next.direction === 'desc' ? '切换为降序' : action));
  });
}

export function setSortValues(row, values) {
  valuesByRow.set(row, values);
}

export function makeSortable(table, columns, state = {}) {
  const original = new WeakMap();
  let sequence = 0, reordered = false, shownKey, shownDirection;
  const headers = table.tHead.rows[0];
  function syncHeaders() {
    shownKey = state.key;
    shownDirection = state.direction;
    setSortHeaders(headers, columns, state, next => {
      Object.assign(state, next);
      syncHeaders();
      refresh();
    });
  }
  function refresh() {
    if (shownKey !== state.key || shownDirection !== state.direction) syncHeaders();
    const body = table.tBodies[0];
    if (!body) return;
    const rows = Array.from(body.rows);
    for (const row of rows) if (!original.has(row)) original.set(row, sequence++);
    const index = columns.findIndex(column => column && column.key === state.key);
    if (index < 0 && !reordered) return;
    const sourceOrder = (a, b) => original.get(a) - original.get(b);
    const value = row => {
      const values = valuesByRow.get(row);
      return values ? values[index] : row.cells[index]?.textContent.trim();
    };
    rows.sort(index < 0 ? sourceOrder : (a, b) =>
      compareSortValues(value(a), value(b), columns[index].type, state.direction) || sourceOrder(a, b));
    const focus = table.ownerDocument.activeElement;
    const keepFocus = body.contains(focus);
    rows.forEach((row, i) => {
      const before = body.rows[i];
      if (before === row) return;
      if (typeof body.moveBefore === 'function') body.moveBefore(row, before);
      else body.insertBefore(row, before);
    });
    if (keepFocus && focus !== table.ownerDocument.activeElement) focus.focus({preventScroll: true});
    reordered = index >= 0;
  }
  syncHeaders();
  refresh();
  return refresh;
}
