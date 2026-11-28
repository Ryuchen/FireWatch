import MarkdownIt from 'markdown-it';
import {safeReportLink} from './report-format.js';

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

function addNavigation(target, prefix, {stripTitle, headerLevel, title}) {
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
  const render = {};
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
  return addNavigation(target, prefix, {stripTitle, headerLevel, title});
}
