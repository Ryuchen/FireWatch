import {researchHeaders} from './identity.js';
import {replaceSelectOptions} from './select-control.js';

const $ = (id) => document.getElementById(id);

async function request(path = '', method = 'GET', body, signal) {
  let response;
  try {
    response = await fetch('/api/model-settings' + path, {
      method, cache: 'no-store', signal: signal ?? AbortSignal.timeout(12000),
      headers: {...researchHeaders(), ...(body ? {'Content-Type': 'application/json'} : {})},
      body: body ? JSON.stringify(body) : undefined,
    });
  } catch (error) {
    if (signal?.aborted) throw error;
    throw new Error('无法连接本地模型配置服务。');
  }
  const payload = await response.json().catch(() => ({}));
  if (!response.ok || !Object.keys(payload).length) throw new Error(payload.detail || '本地模型配置服务暂不可用。');
  return payload;
}

export function createModelSettings(option, onActive, notify) {
  const form = $('model-form');
  const fields = form.elements;
  const selector = fields.provider;
  const dock = $('dock-model');
  const list = $('model-catalog');
  const discoverButton = $('model-discover');
  const saveButton = $('model-save');
  let editingDraft = false;
  let configuration, loading, discovery, discoverOnLoad, discoveryPending = true;

  function announce(message, error = false) {
    $('model-feedback').textContent = message;
    $('model-feedback').dataset.error = String(error);
  }

  function resetModels(label = '请先拉取模型') {
    discovery?.abort();
    discovery = undefined;
    replaceSelectOptions(list, option('', label));
    list.disabled = true;
    discoverButton.disabled = false;
  }

  function draft() {
    return {provider: selector.value, base_url: fields.base_url.value.trim(), model: fields.model.value.trim(),
      ...(!fields.label.disabled ? {label: fields.label.value.trim()} : {}),
      api_key: fields.api_key.value.trim(), clear_key: fields.clear_key.checked};
  }

  function updateProviders(next) {
    configuration = next;
    const custom = next.providers.find(({id}) => id === 'custom');
    // Keep an independent, empty draft so adding a connection cannot inherit a saved key.
    if (custom.saved_url) {
      next.providers.push({id: 'custom-' + crypto.randomUUID().replaceAll('-', ''), name: '添加自定义模型…',
        base_url: '', saved_url: '', label: '', model: '', has_key: false, requires_key: false});
    }
    replaceSelectOptions(selector, ...next.providers.map((item) =>
      option(item.id, item.id === 'custom' && !item.saved_url ? '添加自定义模型…' : item.name)));
  }

  function activeLabel() {
    const current = configuration.providers.find(({id}) => id === configuration.active);
    // 只有保存过接口且选定模型的连接才能用于研究；没有可用连接时提示去设置配置。
    const available = configuration.providers.filter((item) =>
      item.saved_url && item.model && (!item.requires_key || item.has_key));
    const options = available.map(item => option(item.id, `${item.name} · ${item.model}`));
    const ready = available.some(item => item.id === current.id);
    const feedback = ready ? '' : current.model ? '当前模型连接未就绪，请检查接口地址和凭证。' : '尚未配置大模型。请先配置连接，再发送研究问题。';
    $('model-active').textContent = ready ? `当前使用 ${current.name} · ${current.model}` : feedback;
    if (!ready) {
      const missing = option('', current.model ? current.name + ' · 连接未就绪' : '未配置大模型');
      missing.disabled = true;
      options.unshift(missing);
    }
    replaceSelectOptions(dock, ...options);
    dock.value = ready ? current.id : '';
    dock.title = ready ? '研究模型 · ' + dock.selectedOptions[0].textContent : '可在设置中配置大模型 API';
    dock.disabled = !available.length;
    $('dock-model-feedback').textContent = feedback;
    onActive(ready ? current : null);
  }

  function selectProvider(id, automatic = true) {
    const preset = configuration.providers.find((item) => item.id === id);
    const custom = id === 'custom' || id.startsWith('custom-');
    selector.value = id;
    $('model-fields').hidden = $('model-fields').disabled = false;
    $('model-label-field').hidden = fields.label.disabled = !custom;
    fields.label.required = custom;
    fields.label.value = preset.label || (custom && preset.saved_url ? preset.model : '');
    fields.base_url.value = preset.saved_url || preset.base_url;
    fields.model.value = preset.model;
    fields.api_key.value = '';
    fields.api_key.placeholder = preset.has_key ? '已保存，留空继续使用' : '';
    fields.clear_key.checked = false;
    $('model-clear-field').hidden = preset.requires_key || !preset.has_key;
    $('model-key-help').textContent = preset.requires_key ? '拉取模型和生成研究需要该地址的 API 密钥。'
      : '本地 Ollama 通常直接连接。自定义接口可按需填写密钥。';
    $('model-url-help').textContent = id === 'ollama' ? '填写 Ollama 服务根地址，例如 http://127.0.0.1:11434。'
      : custom ? '填写 OpenAI 兼容接口的根地址，例如 https://gateway.example/v1。'
        : '接口地址可编辑，保存后会跟随此服务商。';
    resetModels();
    announce('');
    if (automatic && fields.base_url.value && (!preset.requires_key || preset.has_key)) void discover();
  }

  async function discover() {
    const body = draft();
    if (!fields.base_url.reportValidity()) return;
    resetModels('正在拉取…');
    const controller = new AbortController();
    discovery = controller;
    discoverButton.disabled = true;
    announce('正在拉取可用模型…');
    try {
      const {models} = await request('/models', 'POST', body, controller.signal);
      if (discovery !== controller) return;
      replaceSelectOptions(list, option('', models.length ? '选择可用模型' : '未返回模型'), ...models.map((model) => option(model, model)));
      list.disabled = !models.length;
      if (models.includes(fields.model.value)) list.value = fields.model.value;
      announce(models.length ? `已取得 ${models.length} 个模型。` : '服务商未返回模型，可手动填写模型 ID。');
    } catch (error) {
      if (discovery !== controller) return;
      replaceSelectOptions(list, option('', '拉取失败'));
      announce(error.message, true);
    } finally {
      if (discovery === controller) discoverButton.disabled = false;
    }
  }

  async function refresh({automatic = true} = {}) {
    if (configuration) {
      if (automatic && discoveryPending) {
        discoveryPending = false;
        if (!editingDraft) selectProvider(configuration.active);
      }
      return;
    }
    if (loading) {
      discoverOnLoad ||= automatic;
      return;
    }
    discoverOnLoad = automatic;
    loading = true;
    announce('正在读取模型配置…');
    try {
      updateProviders(await request());
      activeLabel();
      selectProvider(configuration.active, discoverOnLoad);
      discoveryPending = !discoverOnLoad;
      selector.disabled = saveButton.disabled = false;
    } catch (error) {
      announce(error.message, true);
      replaceSelectOptions(dock, option('', '模型配置未取得'));
      dock.disabled = true;
      $('dock-model-feedback').textContent = '无法读取模型配置。请在设置中检查连接后重试。';
      onActive(null);
    }
    finally { loading = false; }
  }

  dock.addEventListener('change', async () => {
    const preset = configuration.providers.find((item) => item.id === dock.value);
    const editing = selector.value;
    dock.disabled = saveButton.disabled = true;
    try {
      updateProviders(await request('/active/' + encodeURIComponent(preset.id), 'PUT'));
      if (editingDraft) {
        selector.value = configuration.providers.some((item) => item.id === editing) ? editing : configuration.providers.at(-1).id;
      } else selectProvider(configuration.active, false);
      activeLabel();
      announce('研究模型已切换为' + preset.name);
      notify('研究模型已切换为' + preset.name);
    } catch (error) {
      activeLabel();
      const message = '模型切换失败：' + error.message + '。请检查连接后重试。';
      $('dock-model-feedback').textContent = message;
      $('composer-model-settings').hidden = false;
      announce(message, true);
    } finally {
      dock.disabled = !Array.from(dock.options).some(item => item.value && !item.disabled);
      saveButton.disabled = false;
    }
  });
  form.addEventListener('input', () => { editingDraft = true; });
  selector.addEventListener('change', () => selectProvider(selector.value));
  discoverButton.addEventListener('click', discover);
  for (const control of [fields.base_url, fields.api_key, fields.clear_key]) control.addEventListener('input', () => {
    resetModels();
    announce('');
  });
  list.addEventListener('change', () => { if (list.value) fields.model.value = list.value; });
  fields.model.addEventListener('input', () => { if (list.value !== fields.model.value) list.value = ''; });
  form.addEventListener('submit', async (event) => {
    event.preventDefault();
    if (saveButton.disabled) return;
    const body = draft();
    resetModels();
    dock.disabled = fields.provider.disabled = $('model-fields').disabled = saveButton.disabled = true;
    try {
      updateProviders(await request('', 'PUT', body));
      activeLabel();
      selectProvider(configuration.active, false);
      editingDraft = false;
      announce('模型设置已保存。');
    } catch (error) { announce(error.message, true); }
    finally {
      dock.disabled = !Array.from(dock.options).some(item => item.value && !item.disabled);
      fields.provider.disabled = saveButton.disabled = false;
      $('model-fields').disabled = $('model-fields').hidden;
    }
  });
  return {refresh};
}
