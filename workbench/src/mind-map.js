import {branchTypes, buildMindMap, mindScope, stockNode} from './mind-state.js';
import {displayTicker} from './state.js';
import {runTime, screeningResult} from './research-state.js';
import {linkedCitations, restoreReportCitations} from './report-citations.js';
import {mindPositions} from './mind-layout.js';
import {createMindCamera} from './mind-camera.js';
import {replaceSelectOptions} from './select-control.js';

const $ = (id) => document.getElementById(id);
const statuses = {open: '待复核', verified: '已验证', invalid: '已失效'};
const labels = {account: '账户', sector: '板块', stock: '股票', run: '研究成果', ...branchTypes};

export function createMindMap({account, threads, reportFiles, catalog, persist, el, option, button, renderIcons, showEvidence, openRun, openConversation, openFollowup, openPaper}) {
  const viewport = $('mind-viewport');
  const surface = $('mind-surface');
  const camera = createMindCamera(viewport, surface, (scale, min, max) => {
    $('mind-zoom-reset').textContent = Math.round(scale * 100) + '%';
    $('mind-zoom-out').disabled = min;
    $('mind-zoom-in').disabled = max;
  });
  const reader = $('mind-reader');
  const dialog = $('mind-dialog');
  const form = $('mind-form');
  const views = new Map();
  const controls = new Map();
  let tree, view, editing, positions, drag;
  const svgNS = 'http://www.w3.org/2000/svg';
  const edges = new Map();
  const restoring = new Set();

  function origins(node) {
    if (node.run) return [node.run];
    const matches = new Set(tree.sources.get(node.id));
    for (let parent = tree.nodes.get(node.parent); parent; parent = tree.nodes.get(parent.parent)) {
      if (parent.run) { matches.add(parent.run); break; }
    }
    return [...matches];
  }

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
    if (node.kind === 'stock') return displayTicker(node.symbol) + (node.watched ? ' · 自选' : '');
    if (node.kind === 'run') {
      const {turn} = node.run;
      return ({failed: '研究失败', interrupted: '研究中断', stopped: '已停止', running: '研究中'})[turn.status]
        || runTime(turn.completedAt) || turn.scope;
    }
    if (node.kind === 'sector') return node.symbols.length + ' 只股票';
    return statuses[node.status] ?? '';
  }

  function showReader(node) {
    const header = el('header', 'mind-reader-head');
    header.append(el('span', 'mind-node-kind card-chip', labels[node.kind]), el('h2', '', node.title));
    const meta = describe(node);
    if (meta) header.append(el('p', 'card-meta', meta));
    reader.replaceChildren(header);
    reader.scrollTop = 0;
    let evidenceNode = node;
    while (evidenceNode && !evidenceNode.run) evidenceNode = tree.nodes.get(evidenceNode.parent);
    showEvidence(evidenceNode?.run?.turn ?? null);
    const {symbols} = mindScope(node, tree.nodes);
    if (node.kind === 'run') {
      const {turn} = node.run;
      const result = screeningResult(turn);
      if (result) reader.append(el('p', 'mind-detail-line', `${result.trading_date ?? '日期未知'} · ${result.eligible}/${result.total} 只可比较`));
      const notes = turn.researchNotes;
      if (notes?.text) reader.append(el('p', 'mind-detail-note', notes.text));
      if (notes?.checks?.length) {
        const checks = el('ul', 'mind-checks');
        for (const item of notes.checks) checks.append(el('li', '', (item.done ? '已验证 · ' : '待验证 · ') + item.text));
        reader.append(checks);
      }
    }
    if (node.note) reader.append(el('p', 'mind-detail-note', node.note));
    const actions = el('div', 'workspace-actions mind-actions');
    if (node.run && (node.run.turn.reportFile || (node.run.turn.status === 'done' && node.run.turn.content))) actions.append(link('打开研究成果', () => openRun(node.run), 'book-open'));
    if (node.kind === 'stock' || (node.kind !== 'account' && symbols.length === 1)) {
      actions.append(link('模拟交易', () => openPaper(symbols[0], node), 'wallet'));
    }
    if (Object.hasOwn(branchTypes, node.kind)) actions.append(link('编辑分支', () => editBranch(node), 'pencil'));
    actions.append(link(node.kind === 'run' ? '从此追问' : '从此发起研究', () => openFollowup(node, {symbols}), 'messages-square'));
    if (node.parent) actions.append(link('定位上级', () => reveal(node.parent)));
    reader.append(actions);

    const sources = origins(node);
    const citations = linkedCitations(sources);
    if (citations.length) reader.append(el('h3', '', '引用的机构研报'), citationList(citations));
    reader.append(el('h3', '', '研究来源'));
    if (sources.length) {
      const list = el('ul', 'mind-related');
      for (const run of sources) {
        const li = el('li');
        const title = run.turn.reportFile ? '报告原文' : '原始问答 · 第 ' + run.round + ' 轮';
        li.append(link(title + ' · ' + run.question, () => openSource(run)));
        list.append(li);
      }
      reader.append(list);
    } else reader.append(el('p', 'mind-detail-line', '此节点尚未关联研究，可从此发起研究。'));
    if (node.sectors?.length) {
      const list = el('ul', 'mind-related');
      for (const sector of node.sectors) {
        const board = tree.nodes.get('sector:' + sector);
        const li = el('li');
        li.append(link(board.title, () => reveal(board.id)));
        list.append(li);
      }
      reader.append(el('h3', '', '关联板块'), list);
    }
    if (node.kind === 'run' && symbols.length) {
      const relatedStocks = el('details', 'mind-stock-refs');
      const list = el('ul', 'mind-related');
      for (const symbol of symbols) {
        const stock = tree.nodes.get(stockNode(symbol));
        if (!stock) continue;
        const li = el('li');
        li.append(link(`${stock.title} · ${displayTicker(symbol)}`, () => reveal(stock.id)));
        list.append(li);
      }
      relatedStocks.append(el('summary', '', `关联股票 · ${symbols.length} 只`), list);
      reader.append(relatedStocks);
    }
    renderIcons();
  }

  function select(id) {
    controls.get(view.selected)?.card.setAttribute('aria-pressed', 'false');
    view.selected = id;
    controls.get(id)?.card.setAttribute('aria-pressed', 'true');
    $('mind-locate').value = id;
    $('mind-focus').disabled = !view.focused && id === tree.root.id;
    $('mind-status').textContent = '已选择 ' + tree.nodes.get(id).title;
    showReader(tree.nodes.get(id));
  }

  function treeItem(node) {
    const item = el('div', 'mind-item');
    item.dataset.nodeId = node.id;
    const pin = el('div', 'mind-pin');
    const card = button('', 'mind-card', null, (event) => {
      if (event.detail && card.dataset.moved) { delete card.dataset.moved; return; }
      select(node.id);
      const sources = origins(node);
      if (sources.length === 1 && !sources[0].turn.reportFile) openConversation(sources[0]);
      else if (node.run?.turn.reportFile) openRun(node.run);
    }, node.title);
    card.removeAttribute('aria-label');
    card.setAttribute('aria-pressed', String(node.id === view.selected));
    card.dataset.kind = node.kind;
    const kind = el('span', 'mind-node-kind card-chip', (node.run && !node.run.turn.reportFile ? '研究问答' : labels[node.kind]));
    if (node.kind === 'risk') kind.dataset.tone = 'warning';
    if (node.kind === 'run' || node.kind === 'sector') kind.dataset.tone = 'accent';
    card.append(kind, el('strong', '', node.title));
    const meta = describe(node);
    if (meta) card.append(el('small', '', meta));
    const sources = origins(node);
    const preview = node.note || node.run?.turn.content || sources[0]?.question;
    const citations = linkedCitations(sources);
    if (citations.length) {
      const group = el('article', 'mind-cited-card');
      kind.append(document.createTextNode(' · ' + citations.length + ' 条研报引用'));
      group.append(card, citationList(citations, true));
      pin.append(group);
    } else {
      if (preview) card.append(el('span', 'mind-preview', preview.slice(0, 220)));
      card.append(el('small', 'mind-source-count', sources.length ? sources.length + ' 条研究来源' : '尚无研究来源'));
      pin.append(card);
    }
    const collapsed = view.collapsed.has(node.id);
    let toggle;
    if (node.children.length) {
      toggle = button('', 'mind-fold', collapsed ? 'plus' : 'minus', () => {
        if (collapsed) view.collapsed.delete(node.id);
        else view.collapsed.add(node.id);
        if (!collapsed && ancestorOf(node.id, view.selected)) view.selected = node.id;
        renderTree();
        controls.get(node.id)?.toggle.focus();
      }, (collapsed ? '展开 ' : '收起 ') + node.title);
      toggle.setAttribute('aria-expanded', String(!collapsed));
      pin.append(toggle);
    }
    controls.set(node.id, {card, item, pin, toggle});
    item.append(pin);
    return item;
  }

  function positionCard(id) {
    const {x, y} = positions.get(id);
    controls.get(id).item.style.transform = `translate(${x}px, ${y}px)`;
  }

  function drawEdge(id, path) {
    const parent = positions.get(tree.nodes.get(id).parent);
    const child = positions.get(id);
    const x = parent.x + controls.get(tree.nodes.get(id).parent).card.offsetWidth;
    const y = parent.y + controls.get(tree.nodes.get(id).parent).pin.offsetHeight / 2;
    const end = child.y + controls.get(id).pin.offsetHeight / 2;
    const bend = Math.max(32, Math.abs(child.x - x) / 2);
    path.setAttribute('d', `M ${x} ${y} C ${x + bend} ${y}, ${child.x - bend} ${end}, ${child.x} ${end}`);
  }

  function shiftCard(id, point) {
    positions.set(id, point);
    positionCard(id);
    for (const [child, path] of edges) {
      if (child === id || tree.nodes.get(child).parent === id) drawEdge(child, path);
    }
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

  function ancestorOf(ancestor, id) {
    for (let node = tree.nodes.get(id); node; node = tree.nodes.get(node.parent)) if (node.id === ancestor) return true;
    return false;
  }

  function renderTree() {
    controls.clear();
    edges.clear();
    drag = null;
    positions = mindPositions(tree.root, account().mapPositions);
    const lines = document.createElementNS(svgNS, 'svg');
    lines.classList.add('mind-wires');
    lines.setAttribute('aria-hidden', 'true');
    const cards = document.createDocumentFragment();
    function visit(node) {
      cards.append(treeItem(node));
      positionCard(node.id);
      if (controls.has(node.parent)) {
        const path = document.createElementNS(svgNS, 'path');
        lines.append(path);
        edges.set(node.id, path);
      }
      if (!view.collapsed.has(node.id)) node.children.forEach(visit);
    }
    visit(tree.nodes.get(view.focused) ?? tree.root);
    surface.replaceChildren(lines, cards);
    edges.forEach((path, id) => drawEdge(id, path));
    const focus = $('mind-focus');
    focus.setAttribute('aria-pressed', String(Boolean(view.focused)));
    focus.replaceChildren(document.createTextNode(view.focused ? '返回全图' : '聚焦分支'));
    select(view.selected);
    renderIcons();
  }

  function reveal(id, moveFocus = true) {
    if (!tree.nodes.has(id)) return;
    if (view.focused && !ancestorOf(view.focused, id)) view.focused = null;
    for (let node = tree.nodes.get(tree.nodes.get(id).parent); node; node = tree.nodes.get(node.parent)) view.collapsed.delete(node.id);
    view.selected = id;
    renderTree();
    const target = controls.get(id)?.card;
    if (view.scale < .6) camera.zoom(.82);
    camera.center(target);
    if (moveFocus) target?.focus({preventScroll: true});
  }

  function refresh(id, fallback) {
    const current = account();
    tree = buildMindMap(current, threads(), catalog, reportFiles());
    if (!restoring.has(current.id)) {
      restoring.add(current.id);
      restoreReportCitations(threads(), current.id).then(changed => {
        if (!changed) return;
        persist();
        if (account().id === current.id && !$('mind-view').hidden) renderTree();
      }).catch(() => {
        if (account().id === current.id) $('mind-status').textContent = '历史研报引用暂未载入，下次打开脑图时会重试。';
      }).finally(() => restoring.delete(current.id));
    }
    const fresh = !views.has(current.id);
    if (fresh) views.set(current.id, {selected: tree.root.id, focused: null, collapsed: new Set(), scale: 1, x: 0, y: 0});
    view = views.get(current.id);
    if (!tree.nodes.has(view.selected)) view.selected = tree.root.id;
    if (!tree.nodes.has(view.focused)) view.focused = null;
    $('mind-account').textContent = `${current.name} · ${[...tree.nodes.values()].filter((node) => node.kind === 'stock').length} 只股票`;
    replaceSelectOptions($('mind-locate'), ...[...tree.nodes.values()].map((node) => option(node.id, `${labels[node.kind]} · ${node.title}`)));
    camera.attach(view);
    if (tree.nodes.has(id)) reveal(id);
    else if (tree.nodes.has(fallback)) reveal(fallback);
    else {
      renderTree();
      if (fresh) {
        camera.fit();
        if (view.scale < .75) {
          camera.zoom(.85);
          camera.center(controls.get(tree.root.id).card);
        }
      }
    }
  }

  function editBranch(node) {
    editing = node;
    form.reset();
    $('mind-form-title').textContent = node ? '编辑分支' : '添加分支';
    const parent = tree.nodes.get(node?.parent ?? view.selected);
    $('mind-form-parent').textContent = '上级 · ' + parent.title;
    $('mind-form-error').textContent = '';
    if (node) for (const key of ['title', 'kind', 'status', 'note']) form.elements[key].value = node[key] ?? '';
    dialog.showModal();
  }

  form.addEventListener('submit', (event) => {
    event.preventDefault();
    const fields = Object.fromEntries(new FormData(form));
    fields.title = fields.title.trim();
    fields.note = fields.note.trim();
    if (!fields.title) {
      $('mind-form-error').textContent = '请输入分支标题。';
      form.elements.title.focus();
      return;
    }
    const current = account();
    const previous = current.mapBranches ?? [];
    const branch = {...fields, id: editing?.id ?? 'branch:' + crypto.randomUUID(), parent: editing?.parent ?? view.selected};
    current.mapBranches = editing ? previous.map((item) => item.id === branch.id ? branch : item) : [...previous, branch];
    if (!persist()) {
      current.mapBranches = previous;
      $('mind-form-error').textContent = '保存失败，请检查浏览器存储空间。';
      return;
    }
    dialog.close();
    refresh(branch.id);
    $('mind-status').textContent = '已保存分支 ' + branch.title;
  });
  $('mind-add').addEventListener('click', () => editBranch());
  $('mind-locate').addEventListener('change', (event) => reveal(event.target.value, false));
  $('mind-focus').addEventListener('click', () => {
    view.focused = view.focused ? null : view.selected;
    reveal(view.selected, false);
  });
  $('mind-zoom-out').addEventListener('click', () => camera.zoom(view.scale / 1.2));
  $('mind-zoom-reset').addEventListener('click', () => camera.zoom(1));
  $('mind-zoom-in').addEventListener('click', () => camera.zoom(view.scale * 1.2));
  $('mind-fit').addEventListener('click', () => camera.fit());

  return {refresh};
}
