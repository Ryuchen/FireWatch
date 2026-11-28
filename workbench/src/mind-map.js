import {branchTypes, buildMindMap, mindScope, stockNode} from './mind-state.js';
import {displayTicker} from './state.js';
import {runTime, screeningResult} from './research-state.js';
import {createMindCamera} from './mind-camera.js';
import {replaceSelectOptions} from './select-control.js';

const $ = (id) => document.getElementById(id);
const statuses = {open: '待复核', verified: '已验证', invalid: '已失效'};
const labels = {account: '账户', sector: '板块', stock: '股票', run: '研究成果', ...branchTypes};

export function createMindMap({account, threads, reportFiles, catalog, persist, el, option, button, renderIcons, showEvidence, openRun, openFollowup, openPaper}) {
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
  let tree, view, editing;

  function link(text, action, icon) {
    return button(text, 'button', icon, action);
  }

  function describe(node) {
    if (node.kind === 'stock') return displayTicker(node.symbol) + (node.watched ? ' · 自选' : '');
    if (node.kind === 'run') return runTime(node.run.turn.completedAt) || node.run.turn.scope;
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
    if (node.kind === 'run') actions.append(link('打开研究成果', () => openRun(node.run), 'book-open'));
    if (node.kind === 'stock' || (node.kind !== 'account' && symbols.length === 1)) {
      actions.append(link('模拟交易', () => openPaper(symbols[0], node), 'wallet'));
    }
    if (Object.hasOwn(branchTypes, node.kind)) actions.append(link('编辑分支', () => editBranch(node), 'pencil'));
    actions.append(link(node.kind === 'run' ? '从此追问' : '从此发起研究', () => openFollowup(node, {symbols}), 'messages-square'));
    if (node.parent) actions.append(link('定位上级', () => reveal(node.parent)));
    reader.append(actions);

    const ids = node.kind === 'sector' ? tree.sectorReports.get(node.sector) : tree.related.get(node.symbol);
    const related = ids?.map((id) => tree.nodes.get(id)) ?? [];
    if (related.length) {
      const list = el('ul', 'mind-related');
      for (const item of related) {
        const li = el('li');
        li.append(link(item.title, () => reveal(item.id)));
        list.append(li);
      }
      reader.append(el('h3', '', '关联研究'), list);
    }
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
    const item = el('li', 'mind-item');
    const pin = el('div', 'mind-pin');
    const card = button('', 'mind-card', null, () => select(node.id), node.title);
    card.removeAttribute('aria-label');
    card.setAttribute('aria-pressed', String(node.id === view.selected));
    card.dataset.kind = node.kind;
    const kind = el('span', 'mind-node-kind card-chip', labels[node.kind]);
    if (node.kind === 'risk') kind.dataset.tone = 'warning';
    if (node.kind === 'run' || node.kind === 'sector') kind.dataset.tone = 'accent';
    card.append(kind, el('strong', '', node.title));
    const meta = describe(node);
    if (meta) card.append(el('small', '', meta));
    pin.append(card);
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
    controls.set(node.id, {card, toggle});
    item.append(pin);
    if (node.children.length && !collapsed) {
      const children = el('ul', 'mind-children');
      for (const child of node.children) children.append(treeItem(child));
      item.append(children);
    }
    return item;
  }

  function ancestorOf(ancestor, id) {
    for (let node = tree.nodes.get(id); node; node = tree.nodes.get(node.parent)) if (node.id === ancestor) return true;
    return false;
  }

  function renderTree() {
    controls.clear();
    const list = el('ul', 'mind-tree');
    list.append(treeItem(tree.nodes.get(view.focused) ?? tree.root));
    surface.replaceChildren(list);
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
      if (fresh) camera.fit();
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
