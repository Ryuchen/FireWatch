export const screeningId = 'firewatcher-stock-screening';
export const defaultPlan = Object.freeze({depth: 'standard', criteria: Object.freeze({})});
export const depthLabels = Object.freeze({light: '轻量', standard: '标准', deep: '深度'});
export const matchLabels = Object.freeze({pass: '满足条件', fail: '不符条件', unknown: '待验证'});
const criteriaFields = ['breakout', 'min_rvol', 'min_excess_5', 'min_bullish'];

export function screeningDraft(question, selected, catalog) {
  const alias = /^[/\$]([^\s]+)/.exec(question.trim())?.[1].toLowerCase();
  const command = alias && [...catalog.values()].find((skill) => skill.id === alias || skill.aliases?.includes(alias));
  return (command?.id ?? selected) === screeningId;
}

export function planKey(plan = defaultPlan) {
  return JSON.stringify([plan.depth, ...criteriaFields.map((key) => plan.criteria[key] ?? null)]);
}

export function planLabels(plan = defaultPlan) {
  // Older or hand-written artifacts may omit `criteria`; labels must degrade to the depth line, not throw.
  const criteria = plan.criteria ?? {};
  const labels = ['深度 · ' + depthLabels[plan.depth]];
  if (criteria.breakout) labels.push(criteria.breakout === 'confirmed' ? '须放量确认' : '须收盘突破');
  for (const [key, name, unit] of [
    ['min_rvol', '量比', '倍'], ['min_excess_5', '近 5 期超额', '个百分点'], ['min_bullish', '严格多头', '个周期'],
  ]) {
    if (criteria[key] != null) labels.push(`${name} ≥ ${criteria[key]} ${unit}`);
  }
  return labels;
}

const $ = (id) => document.getElementById(id);

export function createPlanEditor({applicable, summary}) {
  const dialog = $('plan-dialog');
  const form = $('plan-form');
  const fields = form.elements;
  let draft = defaultPlan;

  function refresh() {
    $('plan-open').hidden = !applicable();
    const count = Object.keys(draft.criteria).length;
    $('plan-label').textContent = count ? `${depthLabels[draft.depth]} · ${count} 条` : `方案 · ${depthLabels[draft.depth]}`;
    $('plan-open').setAttribute('aria-label', '研究方案，' + $('plan-label').textContent);
  }

  function updateDepth() {
    const light = fields.depth.value === 'light';
    fields.min_bullish.disabled = light;
    $('plan-bullish-help').hidden = !light;
  }

  function fill(plan) {
    fields.depth.value = plan.depth;
    for (const key of criteriaFields) fields[key].value = plan.criteria[key] ?? '';
    updateDepth();
  }

  $('plan-open').addEventListener('click', () => {
    fill(draft);
    $('plan-scope').textContent = summary();
    dialog.showModal();
  });
  form.addEventListener('change', updateDepth);
  $('plan-reset').addEventListener('click', () => fill(defaultPlan));
  form.addEventListener('submit', (event) => {
    event.preventDefault();
    const criteria = {};
    for (const key of criteriaFields) {
      const field = fields[key];
      if (field.disabled || !field.value) continue;
      criteria[key] = key === 'breakout' ? field.value : Number(field.value);
    }
    draft = {depth: fields.depth.value, criteria};
    refresh();
    dialog.close();
  });

  return {refresh, value: () => draft, reset(plan = defaultPlan) { draft = plan; refresh(); }};
}
