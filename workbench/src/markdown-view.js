import MarkdownIt from 'markdown-it';
import {safeReportLink} from './report-format.js';
import {makeSortable, setSortValues} from './table-sort.js';

export const markdown = new MarkdownIt({html: false, linkify: true});
markdown.validateLink = (url) => Boolean(safeReportLink(url));
for (const type of ['th_open', 'td_open']) {
  markdown.renderer.rules[type] = (tokens, index, options, env, renderer) => {
    const align = /^text-align:(left|center|right)$/.exec(tokens[index].attrGet('style') ?? '');
    if (align) tokens[index].attrSet('class', 'md-align-' + align[1]);
    return renderer.renderToken(tokens, index, options);
  };
}
markdown.renderer.rules.image = (tokens, index, options, env, renderer) => {
  const token = tokens[index];
  const label = renderer.renderInlineAsText(token.children ?? [], options, env).trim() || '图片';
  const safe = safeReportLink(token.attrGet('src'));
  const escape = markdown.utils.escapeHtml;
  return safe ? `<a href="${escape(safe)}">${escape(label)}</a>` : escape(label);
};

export function reportTitle(source, file) {
  const tokens = markdown.parse(source, {});
  const index = tokens.findIndex((token) => token.type === 'heading_open' && token.level === 0 && token.tag === 'h1');
  const title = index >= 0 ? markdown.renderer.renderInlineAsText(tokens[index + 1].children ?? [], markdown.options, {}).trim() : '';
  return (title || file.replace(/\.(?:md|markdown|mdown)$/i, '') || '导入报告').replace(/\s+/g, ' ').slice(0, 120);
}

const elements = ['a', 'blockquote', 'br', 'code', 'del', 'em', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6',
  'hr', 'li', 'ol', 'p', 'pre', 'strong', 'table', 'thead', 'tbody', 'tr', 'th', 'td', 'ul'];
const attributes = ['href', 'title', 'start', 'class'];
const renders = new WeakMap();
let purifier;

function slug(value) {
  return value.normalize('NFC').toLowerCase().trim().replace(/[^\p{L}\p{N}\p{M}_-]+/gu, '-').replace(/^-+|-+$/g, '') || 'section';
}

const emptyCell = /^(?:[-–—]+|N\/?A|缺失|暂无|未知|不适用)?$/i;
const explicitAmount = /^([+-]?)([¥￥$€£]?)([+-]?)\s*((?:0|[1-9]\d*)(?:\.\d+)?|[1-9]\d{0,2}(?:,\d{3})+(?:\.\d+)?)\s*(%|‰|CNY|RMB|USD|HKD|JPY|KRW|SGD|EUR|GBP|元|万元|亿元|万亿|万|亿|股|只|手|天|日|倍|点|百分点)?$/i;
const explicitDate = /^(\d{4})([-/])(\d{2})\2(\d{2})(?:[T ]((?:[01]\d|2[0-3]):[0-5]\d(?::[0-5]\d(?:\.\d{1,3})?)?)(Z|[+-]\d{2}:\d{2})?)?$/i;

function amountSortValue(text) {
  const match = explicitAmount.exec(text);
  if (!match) return null;
  const [, sign, currency, trailingSign, digits, unit = ''] = match;
  if ((sign && trailingSign) || (currency && unit)) return null;
  const value = Number((sign || trailingSign) + digits.replaceAll(',', ''));
  return Number.isFinite(value) ? {value, unit: (currency === '￥' ? '¥' : currency) + unit.toUpperCase()} : null;
}

function dateSortValue(text) {
  const match = explicitDate.exec(text);
  if (!match) return null;
  const [, year, , month, day, time, zone] = match;
  const date = `${year}-${month}-${day}`;
  const midnight = new Date(`${date}T00:00:00Z`);
  if (!Number.isFinite(midnight.valueOf()) || !midnight.toISOString().startsWith(date)) return null;
  const value = Date.parse(`${date}T${time || '00:00'}${zone || 'Z'}`);
  return Number.isFinite(value) ? {value, unit: zone ? 'zoned' : 'calendar'} : null;
}

export function inferMarkdownColumn(cells) {
  const values = cells.map(cell => {
    const text = cell.trim().replaceAll('−', '-');
    return emptyCell.test(text) ? null : text;
  });
  const present = values.filter(value => value !== null);
  if (new Set(present).size < 2) return null;
  for (const [type, parse] of [['date', dateSortValue], ['number', amountSortValue]]) {
    const parsed = values.map(value => value === null ? null : parse(value));
    const known = parsed.filter(value => value !== null);
    if (known.length !== present.length) continue;
    // Keep an ambiguous column in source order. No currency/unit conversion or local time assumption.
    if (!known.every(({unit}) => unit === known[0].unit)) return null;
    return {type, values: parsed.map(item => item?.value ?? null)};
  }
  return {type: 'text', values};
}

function sortMarkdownTable(table, order) {
  const headers = table.tHead?.rows;
  const rows = [...(table.tBodies[0]?.rows ?? [])];
  if (headers?.length !== 1 || table.tBodies.length !== 1 || rows.length < 2) return;
  const columns = [...headers[0].cells];
  if (rows.some(row => row.cells.length !== columns.length)) return;
  const inferred = columns.map((cell, index) => cell.textContent.trim()
    ? inferMarkdownColumn(rows.map(row => row.cells[index].textContent)) : null);
  if (!inferred.some(Boolean)) return;
  for (const [index, row] of rows.entries()) setSortValues(row, inferred.map(column => column?.values[index]));
  makeSortable(table, inferred.map((column, index) => column && {key: String(index), type: column.type}), order);
}

function addNavigation(target, prefix, {stripTitle, headerLevel, title}, sortStates) {
  if (target.firstElementChild?.matches('h1') && (stripTitle || target.firstElementChild.textContent.trim() === title)) {
    target.firstElementChild.remove();
  }
  const headings = [...target.querySelectorAll('h1,h2,h3,h4,h5,h6')];
  const min = headings.reduce((level, node) => Math.min(level, Number(node.tagName[1])), 6);
  const occurrences = new Map();
  const fragments = new Map();
  const outline = headings.map((node) => {
    const level = Math.min(6, headerLevel + Number(node.tagName[1]) - min);
    const stem = slug(node.textContent);
    let count = occurrences.get(stem) ?? 0;
    while (fragments.has(count ? `${stem}-${count}` : stem)) count += 1;
    occurrences.set(stem, count + 1);
    const key = count ? `${stem}-${count}` : stem;
    const heading = target.ownerDocument.createElement(`h${level}`);
    heading.id = `${prefix}-${key}`;
    heading.tabIndex = -1;
    heading.replaceChildren(...node.childNodes);
    node.replaceWith(heading);
    fragments.set(key, heading.id);
    return {id: heading.id, title: heading.textContent, level};
  });

  for (const link of target.querySelectorAll('a[href]')) {
    const safe = safeReportLink(link.getAttribute('href'));
    if (safe?.startsWith('#')) {
      let fragment = safe.slice(1);
      try { fragment = decodeURIComponent(fragment); } catch { /* Use the literal fragment. */ }
      const id = fragments.get(slug(fragment));
      if (id) link.setAttribute('href', '#' + id);
      else link.removeAttribute('href');
    } else if (safe) {
      link.href = safe;
      link.target = '_blank';
      link.rel = 'noopener noreferrer';
    } else link.removeAttribute('href');
  }

  for (const [index, grid] of [...target.querySelectorAll('table')].entries()) {
    const wrapper = target.ownerDocument.createElement('div');
    wrapper.className = 'markdown-table';
    wrapper.tabIndex = 0;
    wrapper.setAttribute('role', 'region');
    wrapper.setAttribute('aria-label', `报告数据表 ${index + 1}`);
    for (const header of grid.querySelectorAll('thead th')) header.scope = 'col';
    grid.before(wrapper);
    wrapper.append(grid);
    if (!sortStates[index]) sortStates[index] = {};
    sortMarkdownTable(grid, sortStates[index]);
  }
  for (const item of target.querySelectorAll('li')) {
    const leading = [...item.childNodes].find((child) => child.nodeType !== 3 || child.textContent.trim());
    const container = leading?.nodeName === 'P' ? leading : item;
    const first = [...container.childNodes].find((child) => child.nodeType !== 3 || child.textContent.trim());
    const task = first?.nodeType === 3 ? /^\[([ xX])\]\s+/.exec(first.textContent) : null;
    if (!task) continue;
    first.textContent = first.textContent.slice(task[0].length);
    const check = target.ownerDocument.createElement('input');
    check.type = 'checkbox';
    check.checked = task[1] !== ' ';
    check.disabled = true;
    check.setAttribute('aria-label', check.checked ? '已完成' : '待完成');
    item.classList.add('markdown-task');
    container.insertBefore(check, first);
  }
  return outline;
}

export async function renderMarkdown(target, source, {prefix, headerLevel = 3, title, stripTitle = false} = {}) {
  const cache = renders.get(target)?.cache ?? new Map();
  let document = cache.get(prefix);
  if (!document || document.source !== source) cache.set(prefix, document = {source, sortStates: []});
  const render = {cache};
  renders.set(target, render);
  const html = markdown.render(source);
  if (typeof target.setHTML === 'function') {
    target.setHTML(html, {sanitizer: {elements, attributes}});
  } else {
    purifier ??= import('dompurify').then(({default: sanitize}) => sanitize);
    const DOMPurify = await purifier;
    if (renders.get(target) !== render) return null;
    target.replaceChildren(DOMPurify.sanitize(html, {
      ALLOWED_TAGS: [...elements, '#text'], ALLOWED_ATTR: attributes, ALLOW_ARIA_ATTR: false, ALLOW_DATA_ATTR: false,
      KEEP_CONTENT: false, RETURN_DOM_FRAGMENT: true,
    }));
  }
  return addNavigation(target, prefix, {stripTitle, headerLevel, title}, document.sortStates);
}
