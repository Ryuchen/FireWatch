const CAMPAIGN_STATUS = {
  ready: ['待启动', 'muted'], running: ['进化中', 'accent'], pause_requested: ['暂停中', 'warning'],
  paused: ['已暂停', 'warning'], completed: ['已完成', 'down'], failed: ['失败', 'up'],
};

const HYPOTHESIS_STATUS = {
  proposed: ['待处理', 'muted'], validating: ['验证中', 'accent'], critic_rejected: ['红队否决', 'warning'],
  gate_passed: ['通过门控', 'down'], gate_failed: ['未过门控', 'muted'], error: ['验证异常', 'up'], ai_error: ['AI 异常', 'up'],
};

const STAGE_LABELS = {
  idle: '就绪', cio: 'CIO ReAct 决策', alpha: '生成假设', critic: '红队审查', validation: '回测与稳健性验证',
  attribution: '归因复盘', done: '已完成', paused: '已暂停',
};

export const FAILURE_LABELS = {
  alpha_confirmed: '信号机制得到验证', none: '通过全部门控', insufficient_trades: '样本外交易不足', signal_negative: '信号收益不足',
  overfit_oos_decay: '样本外过拟合衰减', drawdown_excess: '回撤超出预算', robustness_fragile: '邻域稳健性脆弱',
  cost_sensitive: '成本吞噬收益', shadow_decay: '近期留出恶化', data_or_engine_error: '数据或引擎异常',
};

export const TEMPLATE_LABELS = {
  breakout: '放量突破', ma_cross: 'EMA 趋势交叉', rsi_reversion: 'RSI 均值回归', boll_reversion: 'BOLL 均值回归',
};

export function campaignStatusMeta(status) {
  const [label, tone] = CAMPAIGN_STATUS[status] ?? [status || '未知', 'muted'];
  return {label, tone};
}

export function hypothesisStatusMeta(hypothesis) {
  if (hypothesis.paper_strategy_id) return {label: '已部署模拟', tone: 'accent'};
  const [label, tone] = HYPOTHESIS_STATUS[hypothesis.status] ?? [hypothesis.status || '未知', 'muted'];
  return {label, tone};
}

export function stageLabel(stage) {
  return STAGE_LABELS[stage] ?? stage ?? '';
}

export function failureModeLabel(mode) {
  return FAILURE_LABELS[mode] ?? mode ?? '';
}

export function modeMeta(mode) {
  const map = {
    react_ai: ['AI 驱动 · ReAct', 'accent'], model_required: ['需配置模型', 'warning'],
    model: ['模型驱动', 'accent'], heuristic_fallback: ['启发式降级', 'warning'],
  };
  const [label, tone] = map[mode] ?? ['规则记录', 'muted'];
  return {label, tone};
}

export function generatorLabel(hypothesis) {
  if (hypothesis.generator === 'react_ai') return 'AI · ReAct';
  if (hypothesis.generator === 'model') return '模型生成';
  return '历史代码记录';
}

const ROLE_TRACE_LABELS = {
  cio: 'CIO 总调度', alpha: 'Alpha 研究员', critic: '红队审查官',
  validator: '回测验证器', attribution: '归因分析师',
};

export function roleTraceLabel(role) {
  return ROLE_TRACE_LABELS[role] ?? role ?? '智能体';
}

export function traceSummaryLabel(t) {
  const steps = Number(t?.steps) || 0;
  const tools = Number(t?.tool_calls) || 0;
  const suffix = t?.status === 'error' ? ' · 执行异常' : '';
  return `${roleTraceLabel(t?.role)} · ${steps} 步 / ${tools} 次工具${suffix}`;
}

export function traceKindLabel(kind) {
  return ({tool_call: '调用工具', final: '输出结论', final_error: '结论自纠', tool_error: '工具异常', format_error: '格式自纠'})[kind] || kind;
}

export function formatPct(value) {
  if (value === null || value === undefined || typeof value !== 'number' || !Number.isFinite(value)) return '—';
  return `${value.toFixed(2)}%`;
}

export function formatNumber(value) {
  return typeof value === 'number' && Number.isFinite(value) ? String(value) : '—';
}

export function specChips(spec) {
  const strategy = spec?.strategy ?? {};
  const params = Object.entries(strategy.parameters ?? {}).map(([key, value]) => `${key}=${value}`).join(' ');
  const rules = spec?.rules ?? {};
  const plan = spec?.plan ?? {};
  const chips = [TEMPLATE_LABELS[strategy.template] ?? strategy.template ?? '未知模板'];
  if (params) chips.push(params);
  chips.push(`持有${rules.hold_sessions ?? '—'}日`, `仓位${rules.position_pct ?? '—'}%`, spec?.variant === 'all' ? '全池变体' : '优选变体');
  if (plan.criteria?.min_rvol !== undefined) chips.push(`量比≥${plan.criteria.min_rvol}`);
  return chips;
}

export function groupByGeneration(hypotheses) {
  const groups = new Map();
  for (const item of hypotheses ?? []) {
    const gen = item.generation ?? 1;
    if (!groups.has(gen)) groups.set(gen, []);
    groups.get(gen).push(item);
  }
  return [...groups.entries()].sort((a, b) => a[0] - b[0]).map(([generation, items]) => ({
    generation,
    items: [...items].sort((a, b) => (a.seq ?? 0) - (b.seq ?? 0)),
  }));
}

export function gateSummary(run) {
  if (!run || run.status === 'running') return '等待验证';
  if (run.status === 'error') return `验证异常：${run.gate?.reasons?.[0] ?? '未知错误'}`;
  const gate = run.gate;
  if (!gate) return '尚无门控结果';
  const passedCount = (gate.checks ?? []).filter(check => check.passed).length;
  const total = (gate.checks ?? []).length;
  if (gate.passed) return `通过 ${passedCount}/${total} 项硬门控`;
  return `通过 ${passedCount}/${total} · ${(gate.reasons ?? [])[0] ?? '未达门控'}`;
}

export function campaignProgress(campaign) {
  const max = Math.max(1, Number(campaign?.config?.max_generations) || 1);
  const done = Math.max(0, Number(campaign?.completed_generations) || 0);
  return {done, max, ratio: Math.min(1, done / max)};
}

export function universeNamesLabel(campaign, max = 8) {
  const symbols = campaign?.symbols ?? [];
  const names = campaign?.names ?? {};
  const labels = symbols.map(symbol => names[symbol] ?? symbol);
  if (!labels.length) return '—';
  const head = labels.slice(0, max).join('、');
  return labels.length > max ? `${head} 等 ${labels.length} 只` : head;
}
