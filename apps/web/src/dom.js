// DOM primitives — the single authority for element creation and lookup in
// the workbench. Leaf module: it imports nothing from src/ and touches only
// document globals, so every other module may depend on it without cycles.
//
// Variants with different semantics deliberately stay local and are NOT
// folded in here (see docs/governance/MAPS.md §4, D-dom):
//   - paper-account-controls.js prefixes every id with "paper-control-".
//   - paper-orders.js has a nested button(label, fn, className) with its own
//     signature and default class.

export const $ = (id) => document.getElementById(id);

export function el(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text !== undefined) node.textContent = text;
  return node;
}

export function icon(name) {
  const node = el('i');
  node.setAttribute('data-lucide', name);
  node.setAttribute('aria-hidden', 'true');
  return node;
}

export function button(label, className, glyph, action, title = label) {
  const node = el('button', className);
  node.type = 'button';
  node.title = title;
  if (glyph) node.append(icon(glyph));
  if (label) node.append(document.createTextNode(label));
  else node.setAttribute('aria-label', title);
  node.addEventListener('click', action);
  return node;
}

export function option(value, text) {
  const result = el('option', '', text);
  result.value = value;
  return result;
}

export function empty(text) {
  return el('p', 'empty', text);
}