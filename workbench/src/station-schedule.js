import {clientId} from './tracking.js';
import {sectorNames} from './state.js';
import {runTime} from './research-state.js';

const $ = (id) => document.getElementById(id);

export async function stationRequest(owner, path, {method = 'GET', body, signal, before, market} = {}) {
  const client = clientId(method !== 'GET');
  if (!client) return null;
  const params = new URLSearchParams({account: owner});
  if (market) params.set('market', market);
  if (before != null) params.set('before', String(before));
  const response = await fetch('/api/station' + path + '?' + params, {
    method, headers: {'X-FireWatch-Client': client, ...(body ? {'Content-Type': 'application/json'} : {})},
    signal: signal ?? AbortSignal.timeout(12000), ...(body ? {body: JSON.stringify(body)} : {}),
  });
  const data = await response.json();
  if (!response.ok) {
    const error = new Error(typeof data.detail === 'string' ? data.detail : '报告请求未完成。');
    error.status = response.status;
    throw error;
  }
  return data;
}

export function boardScope(value) {
  return value === 'all' ? Object.keys(sectorNames) : [value];
}

export function createStationSchedule({account, workspace, option}) {
  const form = $('station-schedule-form'), fields = form.elements;
  const status = $('station-schedule-status'), next = $('station-schedule-next');
  const jobs = new Map();
  let owner, loading, saving, settings, applied;

  fields.board.append(...Object.entries(sectorNames).map(([key, name]) => option(key, name)));

  function updateSchedule(config) {
    settings = config;
    if (!config?.enabled) {
      next.textContent = '自动报告未开启。';
      return;
    }
    if (!workspace.sources.daily) {
      next.textContent = '日 K 线通道已关闭，自动报告等待恢复。';
      return;
    }
    const pending = Object.entries(config.today).map(([kind, state]) => `${kind === 'pre' ? '盘前' : '盘后'} ${
      {done: '已完成', running: '生成中', waiting: '等待行情后重试', missed: '已错过开市前窗口'}[state]}`);
    const times = Object.entries(config.next_at).flatMap(([kind, value]) => value
      ? [`下次${kind === 'pre' ? '盘前' : '盘后'} ${runTime(value)}`] : []);
    next.textContent = [...pending, ...times].join(' · ') || '等待上交所发布可用交易日历。';
  }

  function scheduleScope() {
    return {watch: account().stocks.map(({symbol}) => symbol), daily: workspace.sources.daily};
  }

  function syncScope() {
    if (!settings?.scope) return;
    const target = owner, body = scheduleScope();
    const key = JSON.stringify(body);
    if (key === applied) return;
    applied = key;
    const job = (jobs.get(target) ?? Promise.resolve()).catch(() => {})
      .then(() => stationRequest(target, '/schedule/scope', {method: 'PUT', body}));
    jobs.set(target, job);
    job.catch(() => {
      if (owner === target && applied === key) {
        applied = null;
        status.textContent = '定时自选同步暂未完成。';
      }
    }).finally(() => { if (jobs.get(target) === job) jobs.delete(target); });
  }

  async function refresh({populate = false} = {}) {
    const current = account().id;
    if (owner !== current) {
      owner = current;
      loading = null;
      saving = null;
      applied = null;
      settings = null;
      form.reset();
      form.querySelector('button').disabled = false;
      status.textContent = '';
      next.textContent = '';
      populate = true;
    }
    if (loading || saving) return;
    const token = Symbol();
    loading = token;
    const control = form.querySelector('button');
    if (populate) control.disabled = true;
    try {
      const config = await stationRequest(current, '/schedule');
      if (owner !== current || loading !== token) return;
      updateSchedule(config);
      if (populate && config) {
        fields.enabled.checked = config.enabled;
        fields.pre.value = config.times.pre;
        fields.post.value = config.times.post;
        const boards = config.scope?.boards ?? [];
        fields.board.value = boards.length === 1 ? boards[0] : 'all';
        applied = config.scope && JSON.stringify({watch: config.scope.watch, daily: config.scope.daily});
      }
      syncScope();
    } catch (error) {
      if (owner === current && populate) status.textContent = error.message;
    } finally {
      if (loading === token) {
        loading = null;
        control.disabled = false;
      }
    }
  }

  form.addEventListener('submit', async (event) => {
    event.preventDefault();
    if (saving) return;
    const current = owner, token = Symbol();
    saving = token;
    const control = form.querySelector('button');
    control.disabled = true;
    status.textContent = '正在保存…';
    const scope = scheduleScope();
    const draft = {...scope, enabled: fields.enabled.checked, pre: fields.pre.value,
      post: fields.post.value, boards: boardScope(fields.board.value)};
    try {
      await jobs.get(current)?.catch(() => {});
      const config = await stationRequest(current, '/schedule', {method: 'PUT', body: draft});
      if (saving !== token || owner !== current) return;
      updateSchedule(config);
      applied = JSON.stringify(scope);
      syncScope();
      status.textContent = '交易日定时已保存。';
    } catch (error) {
      if (saving === token && owner === current) status.textContent = error.message;
    } finally {
      if (saving === token) {
        saving = null;
        control.disabled = false;
      }
    }
  });

  return {refresh, syncScope};
}
