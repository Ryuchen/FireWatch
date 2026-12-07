import {replaceSelectOptions} from './select-control.js';
import './institutional-reports.css';

export function setupReportLibrary(focusComposer) {
  const get = id => document.getElementById(id);
  const dialog = get('reports-dialog'), query = get('reports-query'), institution = get('reports-institution');
  const results = get('reports-results'), status = get('reports-status');
  const prev = get('reports-prev'), next = get('reports-next'), pages = get('reports-pages');
  const size = 10;
  let offset = 0, request;

  function cite(row) {
    const prompt = get('prompt'), tag = '[[report:' + row.id + ']]';
    if (!prompt.value.includes(tag)) {
      const value = (prompt.value.trimEnd() + '\n《' + row.title + '》' + tag).trimStart();
      if (value.length > prompt.maxLength || (value.match(/\[\[report:/g) || []).length > 8) {
        status.textContent = '请缩短问题或减少引用，每个问题最多引用 8 篇。';
        return;
      }
      prompt.value = value;
      prompt.dispatchEvent(new Event('input', {bubbles: true}));
    }
    dialog.close();
    focusComposer();
  }

  // Lucian UX/UI Prompt #449 · MIT © 2026 Seokwoooo · https://lucianlabs.dev/uxui-prompt/
  function showPages(total, keepFocus) {
    const active = Math.floor(offset / size) + 1;
    const last = Math.ceil(total / size);
    const numbers = [...new Set([1, active - 1, active, active + 1, last])].filter(page => page >= 1 && page <= last).sort((a, b) => a - b);
    pages.replaceChildren();
    for (const [index, page] of numbers.entries()) {
      if (page > numbers[index - 1] + 1) {
        const gap = document.createElement('span');
        gap.textContent = '…';
        gap.setAttribute('aria-hidden', 'true');
        pages.append(gap);
      }
      const button = document.createElement('button');
      button.type = 'button';
      button.className = 'button';
      button.textContent = page;
      button.dataset.reportPage = page;
      button.setAttribute('aria-label', '第 ' + page + ' 页');
      if (page === active) button.setAttribute('aria-current', 'page');
      else button.addEventListener('click', () => search((page - 1) * size));
      pages.append(button);
    }
    if (keepFocus) pages.querySelector('[aria-current="page"]')?.focus({preventScroll: true});
  }

  async function search(start) {
    const keepFocus = pages.contains(document.activeElement);
    request?.abort();
    const controller = new AbortController();
    request = controller;
    prev.disabled = next.disabled = true;
    pages.setAttribute('aria-busy', 'true');
    results.replaceChildren();
    status.textContent = '正在读取研报索引…';
    try {
      const params = new URLSearchParams({q: query.value.trim(), institution: institution.value, limit: size, offset: start});
      const response = await fetch('/api/research-index?' + params, {signal: controller.signal});
      if (!response.ok) throw new Error();
      const page = await response.json();
      if (controller.signal.aborted) return;
      const selected = institution.value;
      replaceSelectOptions(institution, new Option('全部机构', ''), ...page.institutions.map(name => new Option(name, name)));
      institution.value = selected;
      offset = start;
      for (const row of page.items) {
        const item = document.createElement('li'), body = document.createElement('div');
        const link = document.createElement('a'), info = document.createElement('small'), button = document.createElement('button');
        link.href = row.url;
        link.target = '_blank';
        link.rel = 'noopener noreferrer';
        link.textContent = row.title;
        info.textContent = [row.institution, row.region, row.published ? row.published + ' 发布' : row.first_seen + ' 收录'].join(' · ');
        button.type = 'button';
        button.className = 'button';
        button.textContent = '引用';
        button.setAttribute('aria-label', '引用 ' + row.title);
        button.onclick = () => cite(row);
        body.append(link, info);
        item.append(body, button);
        results.append(item);
      }
      const range = page.total ? (offset + 1) + '–' + (offset + page.items.length) + ' / ' + page.total + ' 篇' : '没有匹配的研报';
      status.textContent = range + ' · ' + ({github: 'GitHub 索引', cached: '本地缓存', bundled: '随附索引'}[page.source]);
      prev.disabled = offset === 0;
      next.disabled = offset + size >= page.total;
      showPages(page.total, keepFocus);
      results.scrollTop = 0;
    } catch {
      if (!controller.signal.aborted) status.textContent = '暂时无法读取索引，可点击搜索重试。';
    } finally {
      if (request === controller) pages.removeAttribute('aria-busy');
    }
  }
  for (const id of ['reports-open', 'reports-cite']) get(id).onclick = () => {
    dialog.showModal();
    query.focus();
    search(0);
  };
  get('reports-close').onclick = () => dialog.close();
  dialog.addEventListener('close', () => request?.abort());
  get('reports-search').onsubmit = event => { event.preventDefault(); search(0); };
  institution.onchange = () => search(0);
  prev.onclick = () => search(Math.max(0, offset - size));
  next.onclick = () => search(offset + size);
}
