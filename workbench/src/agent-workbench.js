import {slidingSelection} from './research-controls.js';
import {researchHeaders} from './identity.js';
const $ = (id) => document.getElementById(id);

async function request(path, method = 'GET', body) {
  const response = await fetch('/api/agent/' + path, {
    method, cache: 'no-store', signal: AbortSignal.timeout(15000),
    headers: {...researchHeaders(), ...(body ? {'Content-Type': 'application/json'} : {})},
    body: body ? JSON.stringify(body) : undefined,
  }).catch(() => { throw new Error('无法连接本地 Agent 配置服务。'); });
  if (response.status === 204) return;
  const data = await response.json().catch(() => ({}));
  if (!response.ok) {
    const detail = data.detail;
    const error = new Error(typeof detail === 'string' ? detail : detail?.message ?? '请求失败，请重试。');
    error.field = detail?.field;
    error.status = response.status;
    throw error;
  }
  return data;
}

function feedback(id, message, error = false) {
  $(id).textContent = message;
  $(id).dataset.error = String(error);
}

function createAgentEditor(el, onAgent) {
  const form = $('agent-editor');
  const reader = $('agent-reader'), edit = $('agent-edit'), cancel = $('agent-cancel');
  const save = $('agent-save');
  const reset = $('agent-reset');
  const reload = $('agent-reload');
  const name = $('agent-name'), importer = $('agent-import-file');
  const fields = new Map();
  let configuration, busy = false;

  function lock(value) {
    busy = value;
    reload.disabled = cancel.disabled = name.disabled = value;
    edit.disabled = save.disabled = reset.disabled = importer.disabled = value || !configuration;
    for (const block of form.querySelectorAll('fieldset')) block.disabled = value;
  }

  function blockTitle(node, block) {
    node.append(el('span', 'agent-letter', block.letter), el('strong', '', block.label),
      el('span', 'agent-block-title', block.title));
    return node;
  }

  function showSaved() {
    const blocks = el('div', 'agent-blocks');
    for (const block of configuration.blocks) {
      const section = el('section', 'agent-block agent-read-block');
      const list = el('dl', 'agent-fields');
      for (const field of block.fields) {
        const pair = el('div');
        pair.append(el('dt', '', field.label), el('dd', '', configuration.prompt[block.id][field.id]));
        list.append(pair);
      }
      section.append(blockTitle(el('h3'), block), list);
      blocks.append(section);
    }
    const saved = el('details', 'settings-disclosure agent-saved');
    saved.append(el('summary', '', '查看已保存指令 · ' + configuration.name), blocks);
    reader.replaceChildren(saved);
    reader.hidden = edit.hidden = false;
    form.hidden = true;
    fields.clear();
    $('agent-blocks').replaceChildren();
  }

  function apply(data) {
    name.value = data.name;
    fill(data.prompt);
  }

  function fill(prompt) {
    for (const [group, key, input] of fields.values()) {
      input.value = prompt[group][key];
      input.removeAttribute('aria-invalid');
      input.removeAttribute('aria-describedby');
    }
  }

  function build(data) {
    fields.clear();
    $('agent-blocks').replaceChildren(...data.blocks.map((block) => {
      const group = el('fieldset', 'agent-block');
      const legend = blockTitle(el('legend'), block);
      const controls = el('div', 'agent-fields');
      for (const field of block.fields) {
        const name = block.id + '.' + field.id;
        const label = el('label', 'field agent-field');
        const input = el('textarea');
        input.name = name;
        input.id = 'agent-' + block.id + '-' + field.id;
        input.maxLength = data.limit;
        input.rows = 3;
        input.required = true;
        label.htmlFor = input.id;
        label.append(el('span', '', field.label), input);
        controls.append(label);
        fields.set(name, [block.id, field.id, input]);
      }
      group.append(legend, controls);
      return group;
    }));
  }

  async function load(force = false) {
    if (busy || configuration && !force) return;
    lock(true);
    feedback('agent-feedback', '正在读取 Agent Prompt…');
    try {
      configuration = await request('prompt');
      showSaved();
      onAgent(configuration);
      reload.hidden = true;
      feedback('agent-feedback', '');
    } catch (error) {
      feedback('agent-feedback', error.message, true);
      reload.hidden = false;
    } finally {
      lock(false);
      if (force && reload.hidden) edit.focus();
    }
  }

  edit.addEventListener('click', () => {
    build(configuration);
    apply(configuration);
    form.hidden = false;
    reader.hidden = edit.hidden = true;
    feedback('agent-feedback', '');
    name.focus();
  });
  cancel.addEventListener('click', () => {
    showSaved();
    name.removeAttribute('aria-invalid');
    name.removeAttribute('aria-describedby');
    if (reload.hidden) feedback('agent-feedback', '');
    edit.focus();
  });

  form.addEventListener('input', (event) => {
    if (event.target.tagName !== 'TEXTAREA' && event.target !== name) return;
    event.target.removeAttribute('aria-invalid');
    event.target.removeAttribute('aria-describedby');
    if (reload.hidden) feedback('agent-feedback', '');
  });
  form.addEventListener('submit', async (event) => {
    event.preventDefault();
    if (busy || form.hidden) return;
    const prompt = {};
    for (const [group, key, input] of fields.values()) (prompt[group] ??= {})[key] = input.value;
    lock(true);
    feedback('agent-feedback', '正在保存…');
    try {
      configuration = await request('prompt', 'PUT', {revision: configuration.revision, name: name.value, prompt});
      showSaved();
      onAgent(configuration);
      reload.hidden = true;
      feedback('agent-feedback', 'Agent Prompt 已保存。');
    } catch (error) {
      feedback('agent-feedback', error.message, true);
      if (error.status === 409) reload.hidden = false;
      const field = error.field === 'name' ? name : fields.get(error.field)?.[2];
      if (field) {
        lock(false);
        field.setAttribute('aria-invalid', 'true');
        field.setAttribute('aria-describedby', 'agent-feedback');
        field.focus();
      }
    } finally {
      lock(false);
      if (form.hidden) edit.focus();
    }
  });
  reset.addEventListener('click', () => {
    apply({name: configuration.default_name, prompt: configuration.default});
    feedback('agent-feedback', '已将默认指令填入草稿。保存后生效。');
  });
  importer.addEventListener('change', async () => {
    const file = importer.files[0];
    if (!file) return;
    lock(true);
    try {
      if (file.size > 24000) throw new Error('Agent 文件不能超过 24 KB。');
      const draft = await request('prompt/import', 'POST', {document: await file.text()});
      apply(draft);
      feedback('agent-feedback', '已导入「' + draft.name + '」至草稿。核对字段后保存。');
    } catch (error) { feedback('agent-feedback', error.message, true); }
    finally {
      importer.value = '';
      lock(false);
    }
  });
  reload.addEventListener('click', () => load(true));
  return load;
}

export function createAgentWorkbench({el, button, openSkills, openImport, useSkill, onCatalog, onAgent}) {
  const loadEditor = createAgentEditor(el, onAgent);
  const query = $('library-query');
  const filters = $('skill-library-view').querySelector('.library-filters');
  const filterButtons = [...filters.querySelectorAll('[data-skill-filter]')];
  const syncFilter = slidingSelection(filters, '[aria-pressed="true"]');
  const list = $('library-skills');
  const removeDialog = $('library-remove-dialog');
  const opened = new Set(), previews = new Map();
  let items, loading, category = 'all', imported, removing, savingImport = false;

  function sync(next) {
    items = next;
    onCatalog(items);
    render();
  }

  async function refreshSkills() {
    if (items || loading) return;
    loading = true;
    feedback('library-feedback', '正在读取技能库…');
    try {
      const data = await request('skills');
      feedback('library-feedback', '');
      sync(data.items);
    } catch (error) {
      feedback('library-feedback', error.message, true);
    } finally { loading = false; }
  }

  async function showInstructions(skill, content) {
    if (content.getAttribute('aria-busy') === 'true') return;
    content.setAttribute('aria-busy', 'true');
    content.textContent = '正在读取技能说明…';
    try {
      const detail = previews.get(skill.id) ?? await request('skills/' + skill.id);
      if (!items?.some((item) => item.id === skill.id)) return;
      previews.set(skill.id, detail);
      content.replaceChildren(el('pre', 'skill-instructions', detail.instructions));
    } catch (error) { content.textContent = error.message; }
    finally { content.removeAttribute('aria-busy'); }
  }

  function skillCard(skill) {
    const community = skill.kind === 'community';
    const card = el('li', 'library-skill');
    card.id = 'library-card-' + skill.id;
    const head = el('div', 'library-skill-head');
    const name = el('div', 'library-skill-name');
    const title = el('h2', '', skill.name);
    title.tabIndex = -1;
    name.append(title, el('code', '', skill.command));
    const status = el('span', 'card-chip skill-state', community ? (skill.enabled ? '已启用' : '已停用') : '内置');
    if (community && skill.enabled) status.dataset.active = 'true';
    head.append(name, status);
    card.append(head, el('p', 'library-description', skill.summary));
    const metadata = el('div', 'library-metadata');
    if (community) {
      metadata.append(el('span', '', '需要大模型'), el('span', '', skill.license || '未标注许可证'));
      if (skill.source) {
        const link = el('a', '', 'GitHub 源文件');
        link.href = skill.source;
        link.target = '_blank';
        link.rel = 'noopener noreferrer';
        metadata.append(link);
      } else metadata.append(el('span', '', '本地导入'));
    } else {
      metadata.append(el('span', '', skill.required), el('span', '', skill.max_symbols + ' 只标的上限'));
      if (skill.accepts_dataset) metadata.append(el('span', '', '支持导入研究 JSON'));
    }
    card.append(metadata);
    if (community) {
      if (skill.compatibility) card.append(el('p', 'library-compatibility', skill.compatibility));
      const details = el('details', 'library-preview');
      const content = el('div', 'library-preview-content');
      details.append(el('summary', '', '查看技能指令'), content);
      details.open = opened.has(skill.id);
      details.addEventListener('toggle', () => {
        if (details.open) {
          opened.add(skill.id);
          if (!content.firstElementChild) void showInstructions(skill, content);
        } else opened.delete(skill.id);
      });
      if (details.open) void showInstructions(skill, content);
      card.append(details);
    }
    const actions = el('div', 'library-actions');
    if (skill.enabled) actions.append(button('用于研究', 'button', null, () => useSkill(skill)));
    if (community) actions.append(
      button(skill.enabled ? '停用' : '启用', 'button', null, (event) => toggle(skill, event.currentTarget),
        (skill.enabled ? '停用 ' : '启用 ') + skill.name),
      button('移除', 'button button-quiet', null, () => confirmRemoval(skill), '移除 ' + skill.name),
    );
    card.append(actions);
    return card;
  }

  function render() {
    for (const filter of filterButtons) {
      const active = filter.dataset.skillFilter === category;
      filter.setAttribute('aria-pressed', String(active));
      filter.tabIndex = active ? 0 : -1;
    }
    syncFilter();
    const term = query.value.trim().toLowerCase();
    const filtered = (items ?? []).filter((item) => (category === 'all' || category === item.kind)
      && (!term || [item.name, item.summary, item.command].some((field) => field.toLowerCase().includes(term))));
    list.replaceChildren(...filtered.map(skillCard));
    $('library-count').textContent = !items ? '' : filtered.length ? '共 ' + filtered.length + ' 个技能'
      : category === 'community' && !term ? '还没有开源技能。可从设置导入 SKILL.md。' : '没有匹配的技能。';
  }

  async function toggle(skill, trigger) {
    trigger.disabled = true;
    try {
      const next = await request('skills/' + skill.id, 'PUT', {enabled: !skill.enabled});
      previews.set(next.id, next);
      sync(items.map((item) => item.id === next.id ? next : item));
      $('library-card-' + next.id)?.querySelector('h2').focus();
      feedback('library-feedback', next.enabled ? '已启用 ' + skill.name + '。' : '已停用 ' + skill.name + '。');
    } catch (error) {
      feedback('library-feedback', error.message, true);
      trigger.disabled = false;
      trigger.focus();
    }
  }

  function confirmRemoval(skill) {
    removing = skill;
    $('library-remove-copy').textContent = '从本机技能库移除 ' + skill.name + '？已有研究记录仍可查看。';
    feedback('library-remove-feedback', '');
    removeDialog.showModal();
  }

  $('library-remove-form').addEventListener('submit', async (event) => {
    event.preventDefault();
    const skill = removing, submit = event.submitter;
    if (!skill || submit.disabled) return;
    submit.disabled = true;
    try {
      await request('skills/' + skill.id, 'DELETE');
      opened.delete(skill.id);
      previews.delete(skill.id);
      sync(items.filter((item) => item.id !== skill.id));
      removeDialog.close();
      $('skill-library-title').focus();
      feedback('library-feedback', '已移除 ' + skill.name + '。');
    } catch (error) { feedback('library-remove-feedback', error.message, true); }
    finally { submit.disabled = false; }
  });

  async function importSkill(event) {
    event.preventDefault();
    if (savingImport) return;
    const form = event.currentTarget;
    const file = form.elements.file?.files[0];
    const url = form.elements.url?.value.trim();
    if (file && (file.size > 64 * 1024 || file.name !== 'SKILL.md')) {
      feedback('skill-import-feedback', '请选择大小不超过 64 KiB 的 SKILL.md 文件。', true);
      form.elements.file.focus();
      return;
    }
    savingImport = true;
    // requestSubmit() without a submitter (keyboard Enter, scripted submit) leaves
    // event.submitter null; disabling it blindly throws and strands savingImport.
    const submitter = event.submitter ?? form.querySelector('button[type="submit"]');
    if (submitter) submitter.disabled = true;
    feedback('skill-import-feedback', '正在导入技能…');
    try {
      imported = await request('skills', 'POST', file ? {text: await file.text()} : {url});
      previews.set(imported.id, imported);
      if (items) sync([...items, imported]);
      form.reset();
      $('skill-import-review').hidden = false;
      feedback('skill-import-feedback', '已导入 ' + imported.name + '。在技能库查看指令后即可启用。');
    } catch (error) { feedback('skill-import-feedback', error.message, true); }
    finally {
      savingImport = false;
      if (submitter) submitter.disabled = false;
    }
  }

  $('library-search').addEventListener('submit', (event) => event.preventDefault());
  query.addEventListener('input', render);
  for (const filter of filterButtons) filter.addEventListener('click', () => {
    category = filter.dataset.skillFilter;
    render();
  });
  filters.addEventListener('keydown', event => {
    const index = filterButtons.indexOf(event.target);
    if (index < 0) return;
    const arrow = {ArrowLeft: -1, ArrowRight: 1}[event.key];
    const next = event.key === 'Home' ? filterButtons[0] : event.key === 'End' ? filterButtons.at(-1)
      : arrow ? filterButtons[(index + arrow + filterButtons.length) % filterButtons.length] : null;
    if (!next) return;
    event.preventDefault();
    next.click();
    next.focus();
  });
  $('library-import-open').addEventListener('click', openImport);
  $('settings-library-open').addEventListener('click', openSkills);
  $('skill-import-url').addEventListener('submit', importSkill);
  $('skill-import-file').addEventListener('submit', importSkill);
  $('skill-import-review').addEventListener('click', async () => {
    category = 'community';
    query.value = '';
    opened.add(imported.id);
    openSkills();
    await refreshSkills();
    render();
    $('library-card-' + imported.id)?.querySelector('h2').focus();
  });

  return {loadEditor, refreshSkills};
}
