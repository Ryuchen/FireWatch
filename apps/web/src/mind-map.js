import {selectedMarket, inMarket} from './market-scope.js';
import {branchTypes, buildMindMap} from './mind-state.js';
import {displayTicker} from './state.js';
import {runTime} from './research-state.js';
import {linkedCitations, restoreReportCitations} from './report-citations.js';
import {mindPositions} from './mind-layout.js';
import {createMindCamera} from './mind-camera.js';
import {replaceSelectOptions} from './select-control.js';

const $ = (id) => document.getElementById(id);
const statuses = {open: '待复核', verified: '已验证', invalid: '已失效'};
const labels = {sector: '研究主题', stock: '标的', run: '研究问答', citation: '机构研报', ...branchTypes};
const kindLabel = node => node.run?.turn.reportFile ? '调研报告' : labels[node.kind];

export function createMindMap({account, threads, reportFiles, catalog, persist, el, option, button, renderIcons, showEvidence, openRun, openConversation, openFollowup, openPaper, startResearch}) {
  const viewport = $('mind-viewport');
  const surface = $('mind-surface');
  const camera = createMindCamera(viewport, surface, (scale, min, max) => {
    $('mind-zoom-reset').textContent = Math.round(scale * 100) + '%';
    $('mind-zoom-out').disabled = min;
    $('mind-zoom-in').disabled = max;
  });
  // Lucian UX/UI Prompt #475 · MIT © 2026 Seokwoooo · https://lucianlabs.dev/uxui-prompt/
  const menu = $('mind-options-panel'), menuToggle = $('mind-options-toggle');
  function placeOptions() {
    const bounds = menuToggle.getBoundingClientRect();
    const width = Math.min(244, window.innerWidth - 24);
    const left = Math.max(12, Math.min(bounds.right - width, window.innerWidth - width - 12));
    menu.style.setProperty('--mind-menu-x', left + 'px');
    const below = window.innerHeight - bounds.bottom;
    const above = bounds.top;
    const opensAbove = below < 180 && above > below;
    menu.style.setProperty('--mind-menu-top', opensAbove ? 'auto' : bounds.bottom + 5 + 'px');
    menu.style.setProperty('--mind-menu-bottom', opensAbove ? window.innerHeight - bounds.top + 5 + 'px' : 'auto');
    menu.style.setProperty('--mind-menu-height', Math.max(0, (opensAbove ? above : below) - 16) + 'px');
  }
  menu.addEventListener('beforetoggle', event => { if (event.newState === 'open') placeOptions(); });
  menu.addEventListener('toggle', event => {
    const listen = event.newState === 'open' ? 'addEventListener' : 'removeEventListener';
    window[listen]('resize', placeOptions);
    window[listen]('scroll', placeOptions, true);
  });
  const reader = $('mind-reader');
  const dialog = $('mind-dialog');
  const form = $('mind-form');
  const views = new Map();
  const controls = new Map();
  let graph, view, editing, positions, drag;
  const svgNS = 'http://www.w3.org/2000/svg';
  const edges = new Map();
  const restoring = new Set();

  function citationList(entries, compact = false) {
    const list = el('ul', compact ? 'mind-citations compact' : 'mind-citations');
    list.setAttribute('aria-label', '引用的机构研报');
    for (const {row, run} of entries) {
      const item = el('li');
      const original = el('a', '', row.title);
      original.href = row.url;
      original.target = '_blank';
      original.rel = 'noopener noreferrer';
      original.title = row.title + ' · 打开机构原文';
      const round = '第 ' + run.round + ' 轮问答';
      const location = [run.thread.title, round].filter(Boolean).join(' · ');
      const back = button(compact ? round : location, 'mind-citation-turn', null, () => openConversation(run), location);
      back.setAttribute('aria-label', '回到引用《' + row.title + '》的问答 · ' + location);
      const meta = el('div');
      meta.append(el('small', '', row.institution), back);
      item.append(original, meta);
      list.append(item);
    }
    return list;
  }

  function openSource(run) {
    if (run.turn.reportFile) openRun(run);
    else openConversation(run);
  }

  function link(text, action, icon) {
    return button(text, 'button', icon, action);
  }

  function describe(node) {
    if (node.symbol) return displayTicker(node.symbol);
    if (node.row) return node.row.institution;
    if (node.run) {
      const {turn} = node.run;
      return ({failed: '未完成', interrupted: '已中断', stopped: '已停止', running: '研究中'})[turn.status]
        || runTime(turn.completedAt);
    }
    return statuses[node.status];
  }

  function showReader(node) {
    reader.hidden = !node;
    reader.replaceChildren();
    if (!node) return;
    const sources = [...graph.sources.get(node.id)];
    showEvidence(node.run?.turn ?? sources[0]?.turn ?? null);
    const header = el('header', 'mind-reader-head');
    header.append(el('small', 'mind-kind', kindLabel(node)), el('h2', '', node.title));
    reader.append(header);
    reader.scrollTop = 0;
    if (node.summary || node.note) reader.append(el('p', 'mind-detail-note', node.summary || node.note));
    const actions = el('div', 'workspace-actions mind-actions');
    actions.append(link('从此追问', () => openFollowup(node, {symbols: node.symbols}), 'messages-square'));
    if (node.manual) actions.append(link('编辑笔记', () => editBranch(node), 'pencil'));
    if (node.symbols.length === 1) actions.append(link('模拟交易', () => openPaper(node.symbols[0], node), 'wallet'));
    reader.append(actions);
    if (sources.length) {
      const list = el('ul', 'mind-related');
      for (const run of sources) {
        const li = el('li');
        const name = run.turn.reportFile ? '打开报告原文' : node.run === run ? '回到第 ' + run.round + ' 轮问答' : '第 ' + run.round + ' 轮 · ' + run.question;
        li.append(link(name, () => openSource(run)));
        list.append(li);
      }
      reader.append(el('h3', '', '研究原文'), list);
    }
    const citations = linkedCitations(sources).filter(({row}) => !node.row || row.id === node.row.id);
    if (citations.length) reader.append(el('h3', '', '引用研报'), citationList(citations));
    const related = graph.neighbors.get(node.id);
    if (related.length) {
      const list = el('ul', 'mind-related');
      for (const {id, label} of related) {
        const li = el('li');
        li.append(link(label + ' · ' + graph.nodes.get(id).title, () => reveal(id)));
        list.append(li);
      }
      const details = el('details', 'mind-stock-refs');
      details.append(el('summary', '', '关联节点 · ' + related.length), list);
      reader.append(details);
    }
    renderIcons();
  }

  function select(id) {
    view.selected = id;
    for (const [key, {card}] of controls) card.setAttribute('aria-pressed', String(key === id));
    for (const [edge, wire] of edges) {
      const active = edge.from === id || edge.to === id;
      wire.path.classList.toggle('selected', active);
      wire.label.style.display = active && graph.neighbors.get(id).length <= 8 ? '' : 'none';
    }
    $('mind-locate').value = id || '';
    $('mind-focus').disabled = !id;
    $('mind-reader-toggle').disabled = !id;
    $('mind-status').textContent = id ? '已选择 ' + graph.nodes.get(id).title : '';
    showReader(graph.nodes.get(id));
  }

  function cardItem(node) {
    const item = el('div', 'mind-item');
    item.dataset.nodeId = node.id;
    const pin = el('div', 'mind-pin');
    const card = button('', 'mind-card', null, (event) => {
      if (event.detail && card.dataset.moved) { delete card.dataset.moved; return; }
      select(node.id);
      const sources = [...graph.sources.get(node.id)];
      if (node.run) openSource(node.run);
      else if (sources.length === 1) openSource(sources[0]);
    }, node.title);
    card.removeAttribute('aria-label');
    card.dataset.kind = node.kind;
    const line = el('span', 'mind-card-line');
    line.append(el('span', 'mind-kind', kindLabel(node)));
    const meta = describe(node);
    if (meta) line.append(el('small', '', meta));
    card.append(line, el('strong', '', node.title));
    if (node.summary || node.note) card.append(el('span', 'mind-preview', node.summary || node.note));
    const entries = linkedCitations(node.run ? [node.run] : node.row ? graph.sources.get(node.id) : [])
      .filter(({row}) => !node.row || node.row.id === row.id);
    if (entries.length) {
      const group = el('article', 'mind-cited-card');
      group.append(card, citationList(entries.slice(0, 1), true));
      pin.append(group);
    } else pin.append(card);
    controls.set(node.id, {card, item, pin});
    item.append(pin);
    return item;
  }

  function positionCard(id) {
    const {x, y} = positions.get(id);
    controls.get(id).item.style.transform = `translate(${x}px, ${y}px)`;
  }

  function drawEdge(edge, {path, label}) {
    const point = id => {
      const {x, y} = positions.get(id), pin = controls.get(id).pin;
      return [x + pin.offsetWidth / 2, y + pin.offsetHeight / 2];
    };
    const [x, y] = point(edge.from), [tx, ty] = point(edge.to);
    label.setAttribute('x', (x + tx) / 2);
    label.setAttribute('y', (y + ty) / 2 - 5);
    path.setAttribute('d', `M ${x} ${y} L ${tx} ${ty}`);
  }

  function shiftCard(id, point) {
    positions.set(id, point);
    positionCard(id);
    for (const [edge, path] of edges) if (edge.from === id || edge.to === id) drawEdge(edge, path);
  }

  function endDrag(event) {
    if (drag?.pointer !== event.pointerId) return;
    const {id, start, moved, card} = drag;
    drag = null;
    if (!moved) return;
    card.dataset.moved = 'true';
    if (event.type !== 'pointerup') { shiftCard(id, start); return; }
    const current = account(), prior = current.mapPositions;
    current.mapPositions = {...prior, [id]: positions.get(id)};
    if (!persist()) {
      current.mapPositions = prior;
      shiftCard(id, start);
      $('mind-status').textContent = '位置未保存，已还原卡片。';
    }
  }
  surface.addEventListener('pointerdown', event => {
    const card = event.target.closest('.mind-card');
    if (!card || drag || event.button !== 0 || !event.isPrimary) return;
    delete card.dataset.moved;
    const id = card.closest('.mind-item').dataset.nodeId;
    drag = {id, pointer: event.pointerId, card, x: event.clientX, y: event.clientY, start: positions.get(id)};
    card.setPointerCapture(event.pointerId);
  });
  surface.addEventListener('pointermove', event => {
    if (drag?.pointer !== event.pointerId) return;
    const dx = event.clientX - drag.x, dy = event.clientY - drag.y;
    if (!drag.moved && Math.hypot(dx, dy) < 4) return;
    drag.moved = true;
    shiftCard(drag.id, {x: drag.start.x + dx / view.scale, y: drag.start.y + dy / view.scale});
  });
  for (const type of ['pointerup', 'pointercancel', 'lostpointercapture']) surface.addEventListener(type, endDrag);

  function renderGraph() {
    controls.clear();
    edges.clear();
    drag = null;
    const lines = document.createElementNS(svgNS, 'svg');
    lines.classList.add('mind-wires');
    lines.setAttribute('aria-hidden', 'true');
    const cards = document.createDocumentFragment();
    const visible = view.focused && new Set([view.focused, ...graph.neighbors.get(view.focused).map(n => n.id)]);
    for (const node of graph.nodes.values()) {
      if (visible && !visible.has(node.id)) continue;
      cards.append(cardItem(node));
      positionCard(node.id);
    }
    for (const edge of graph.links) {
      if (!controls.has(edge.from) || !controls.has(edge.to)) continue;
      const path = document.createElementNS(svgNS, 'path');
      const label = document.createElementNS(svgNS, 'text');
      label.textContent = edge.label;
      lines.append(path, label);
      edges.set(edge, {path, label});
    }
    surface.replaceChildren(lines, cards);
    edges.forEach((path, edge) => drawEdge(edge, path));
    $('mind-focus').setAttribute('aria-pressed', String(Boolean(view.focused)));
    $('mind-focus').textContent = view.focused ? '显示全图' : '只看直接关联';
    select(view.selected);
    renderIcons();
  }

  function reveal(id, moveFocus = true) {
    if (!graph.nodes.has(id)) return;
    if (!controls.has(id)) {
      view.focused = null;
      renderGraph();
    }
    view.pendingStock = null;
    $('mind-empty').hidden = true;
    select(id);
    const target = controls.get(id)?.card;
    if (view.scale < .6) camera.zoom(.85);
    camera.center(target);
    if (moveFocus) target?.focus({preventScroll: true});
  }

  function refresh(id, fallback) {
    const current = account();
    graph = buildMindMap(current, threads(), catalog, reportFiles(), inMarket, selectedMarket);
    positions = mindPositions(graph, current.mapPositions);
    if (!restoring.has(current.id)) {
      restoring.add(current.id);
      restoreReportCitations(threads(), current.id).then(changed => {
        if (!changed) return;
        persist();
        if (account().id === current.id && !$('mind-view').hidden) refresh();
      }).catch(() => {
        if (account().id === current.id) $('mind-status').textContent = '暂未载入历史研报引用。';
      }).finally(() => restoring.delete(current.id));
    }
    const key = JSON.stringify([current.id, selectedMarket]);
    const fresh = !views.has(key);
    if (fresh) views.set(key, {selected: null, focused: null, scale: 1, x: 0, y: 0});
    view = views.get(key);
    if (!graph.nodes.has(view.selected)) view.selected = null;
    if (!graph.nodes.has(view.focused)) view.focused = null;
    const missing = [id, fallback].find(key => key?.startsWith('stock:') && !graph.nodes.has(key));
    if (id || fallback) view.pendingStock = graph.nodes.has(id) || graph.nodes.has(fallback) ? null : missing?.slice(6);
    if (graph.nodes.has('stock:' + view.pendingStock)) view.pendingStock = null;
    const empty = $('mind-empty');
    empty.hidden = Boolean(graph.nodes.size && !view.pendingStock);
    empty.replaceChildren();
    if (!empty.hidden) {
      empty.append(el('h2', '', view.pendingStock ? displayTicker(view.pendingStock) + ' 尚无关联节点' : '从一个选股问题开始'),
        el('p', '', '研究中的判断、标的和引用会在这里相连。'),
        link('发起研究', () => startResearch(view.pendingStock), 'messages-square'));
      if (view.pendingStock && graph.nodes.size) empty.append(link('查看已有研究', () => { view.pendingStock = null; refresh(); }));
    }
    $('mind-account').textContent = [...graph.nodes.values()].filter(n => n.run && !n.run.turn.reportFile).length + ' 轮问答';
    replaceSelectOptions($('mind-locate'), option('', '定位节点'), ...[...graph.nodes.values()].map(n => option(n.id, kindLabel(n) + ' · ' + n.title)));
    camera.attach(view);
    renderGraph();
    if (graph.nodes.has(id)) reveal(id);
    else if (graph.nodes.has(fallback)) reveal(fallback);
    else if (fresh || (graph.nodes.size && !view.hasContent)) {
      camera.fit();
      if (view.scale < .65) {
        camera.zoom(.85);
        camera.center(controls.values().next().value?.card);
      }
    }
    view.hasContent = graph.nodes.size > 0;
  }

  function editBranch(node) {
    editing = node;
    form.reset();
    $('mind-form-title').textContent = node ? '编辑研究笔记' : '添加研究笔记';
    const parent = graph.nodes.get(node ? node.parent : view.selected);
    $('mind-form-parent').textContent = parent ? '关联 · ' + parent.title : '独立笔记';
    replaceSelectOptions($('mind-note-link'), option('', '无'), ...[...graph.nodes.values()]
      .filter(n => n.id !== node?.id && n.id !== parent?.id).map(n => option(n.id, kindLabel(n) + ' · ' + n.title)));
    $('mind-note-link').value = node?.links?.[0] || '';
    $('mind-form-error').textContent = '';
    if (node) for (const key of ['title', 'kind', 'status', 'note']) form.elements[key].value = node[key] ?? '';
    dialog.showModal();
  }

  form.addEventListener('submit', (event) => {
    event.preventDefault();
    const {related, ...fields} = Object.fromEntries(new FormData(form));
    fields.title = fields.title.trim();
    fields.note = fields.note.trim();
    if (!fields.title) {
      $('mind-form-error').textContent = '请输入笔记标题。';
      form.elements.title.focus();
      return;
    }
    const current = account();
    const previous = current.mapBranches ?? [];
    const branch = {...editing, ...fields, links: related ? [related] : [], market: selectedMarket, id: editing?.id ?? 'branch:' + crypto.randomUUID(), parent: editing ? editing.parent : view.selected};
    current.mapBranches = editing ? previous.map((item) => item.id === branch.id ? branch : item) : [...previous, branch];
    if (!persist()) {
      current.mapBranches = previous;
      $('mind-form-error').textContent = '保存失败，请检查浏览器存储空间。';
      return;
    }
    dialog.close();
    refresh(branch.id);
    $('mind-status').textContent = '已保存笔记 ' + branch.title;
  });
  $('mind-add').addEventListener('click', () => editBranch());
  $('mind-locate').addEventListener('change', (event) => reveal(event.target.value, false));
  $('mind-focus').addEventListener('click', () => {
    view.focused = view.focused ? null : view.selected;
    renderGraph();
    camera.fit();
  });
  $('mind-zoom-out').addEventListener('click', () => camera.zoom(view.scale / 1.2));
  $('mind-zoom-reset').addEventListener('click', () => camera.zoom(1));
  $('mind-zoom-in').addEventListener('click', () => camera.zoom(view.scale * 1.2));
  $('mind-fit').addEventListener('click', () => camera.fit());

  return {refresh};
}
