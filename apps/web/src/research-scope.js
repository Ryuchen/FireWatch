// Research scope selection and assistant portfolio sync: renders the scope
// select, composer scope resolution, screening tools and skill selection.
// Extracted from research-conversation.js unchanged in behavior.
import {assistantExamples, fetchResearchPortfolios, saveResearchPortfolios} from './assistant-context.js';
import {displayTicker, sectorNames, watchSectorLabels} from './state.js';
import {$, el, button, option} from './dom.js';
import {workspace, account, thread, persist, preferredName, scopeAccount, skills} from './workspace-state.js';
import {mindDraft, researchDetailSymbol, selectedSkill, setSelectedSkill, poolResearchScope, workspaceModules, updateMarket} from './navigation.js';
import {setChartDraft, setPageDraft, suggestQuestion} from './research-conversation.js';
import {focusResearch} from './navigation.js';
import {identity} from './identity.js';
import {replaceSelectOptions} from './select-control.js';
import {screeningId} from './research-plan.js';

const portfolioPullAt = new Map();
const portfolioPushTimers = new Map();

function schedulePortfolioPush(acct) {
  if (!acct?.id || !Array.isArray(acct.portfolios)) return;
  clearTimeout(portfolioPushTimers.get(acct.id));
  portfolioPushTimers.set(acct.id, setTimeout(() => {
    saveResearchPortfolios(acct.id, acct.portfolios).catch(() => {});
  }, 400));
}

export function persistCatalog() {
  const ok = persist();
  if (ok) schedulePortfolioPush(account());
  return ok;
}

export async function pullAssistantPortfolios(acct = scopeAccount()) {
  if (!acct?.id) return;
  const last = portfolioPullAt.get(acct.id) ?? 0;
  if (Date.now() - last < 4000) return;
  portfolioPullAt.set(acct.id, Date.now());
  try {
    const remote = await fetchResearchPortfolios(acct.id);
    if (remote.length) {
      const normalized = remote.filter(group => group && typeof group.id === 'string' && typeof group.name === 'string' && Array.isArray(group.stocks))
        .map(group => ({...group, stocks: group.stocks.map(stock => ({...stock, sector: stock.sector ?? ''}))}));
      acct.portfolios = normalized;
      persist();
      if (scopeAccount().id === acct.id) renderScope();
    } else if (acct.portfolios?.length) {
      await saveResearchPortfolios(acct.id, acct.portfolios);
    }
  } catch { /* Keep local groups when sync endpoint is unreachable. */ }
}

function renderAssistantAccountOptions() {
  const accountSelect = $('assistant-account');
  replaceSelectOptions(accountSelect, ...workspace.accounts.map(item =>
    option(item.id, item.broker ? `${item.name} · ${item.broker}` : item.name)));
  accountSelect.value = scopeAccount().id;
  accountSelect.title = '选择研究使用的证券账户自选与组合';

  const userSelect = $('assistant-user');
  replaceSelectOptions(userSelect,
    option('current', identity ? `${identity.username} · 当前` : '本机工作区 · 访客'),
    option('switch-user', identity ? '切换 / 登录其他用户…' : '登录用户账户…'));
  userSelect.value = 'current';
}

export function renderScope() {
  renderAssistantAccountOptions();
  const ctx = scopeAccount();
  const select = $('scope');
  const prior = select.value;
  const watchScopes = el('optgroup');
  watchScopes.label = '自选股板块';
  watchScopes.append(option('watch-sector:', '自选 · 未分类'),
    ...Object.entries(watchSectorLabels(ctx.stocks)).map(([id, label]) => option('watch-sector:' + id, '自选 · ' + label)));
  const groups = (ctx.portfolios ?? []).filter(group => group.stocks.length);
  const groupOptions = el('optgroup');
  groupOptions.label = '自建组合';
  groupOptions.append(...groups.map(group => option('portfolio:' + group.id, `${group.name}（${group.stocks.length} 只）`)));
  const stockOptions = el('optgroup');
  stockOptions.label = '单只股票';
  stockOptions.append(...ctx.stocks.map(stock => option('stock:' + stock.symbol, `${preferredName(stock.symbol) || stock.name} · ${displayTicker(stock.symbol)}`)));
  if (researchDetailSymbol && !ctx.stocks.some(({symbol}) => symbol === researchDetailSymbol)) {
    stockOptions.append(option('stock:' + researchDetailSymbol, preferredName(researchDetailSymbol) + ' · ' + displayTicker(researchDetailSymbol)));
  }
  replaceSelectOptions(select,
    option('auto', thread()?.symbols?.length ? '沿用会话范围' : '会话默认范围'),
    ...(mindDraft ? [option('mind', '脑图 · ' + mindDraft.title)] : []),
    option('account', ctx.name + ' · 自选池'),
    ...(poolResearchScope?.owner === ctx.id ? [option('pool-sample', poolResearchScope.title)] : []),
    ...(workspaceModules.paper.symbols().length && ctx.id === account().id ? [option('paper', '模拟持仓标的')] : []),
    ...(groupOptions.children.length ? [groupOptions] : []),
    ...(stockOptions.children.length ? [stockOptions] : []),
    watchScopes,
    ...Object.entries(sectorNames).map(([id, label]) => option('sector:' + id, label + '板块样本')),
  );
  if ([...select.options].some((item) => item.value === prior)) select.value = prior;
  updateScope();
}

export function composerScope(value) {
  if (value === 'pool-sample' && poolResearchScope?.owner === scopeAccount().id) return {symbols: poolResearchScope.symbols};
  if (value === 'mind' && mindDraft) return mindDraft.scope;
  if (value === 'paper' && scopeAccount().id === account().id) return {symbols: workspaceModules.paper.symbols()};
  return resolveScope(value, scopeAccount(), thread(), workspaceModules.catalog);
}
import {resolveScope} from './state.js';

export function updateScope() {
  const attached = !$('screening-dataset-control').hidden && $('screening-dataset').files.length > 0;
  const selection = composerScope($('scope').value);
  if (chartDraft && $('scope').value !== 'stock:' + chartDraft.symbol) setChartDraft(null);
  if (pageDraft && $('scope').value !== pageDraft.scopeKey) setPageDraft(null);
  const maxSymbols = skills.get(selectedSkill)?.max_symbols ?? 6;
  const label = selection.sector ? sectorNames[selection.sector] + '板块'
    : selection.symbols.length === 1 ? displayTicker(selection.symbols[0])
    : selection.symbols.length ? Math.min(selection.symbols.length, maxSymbols) + ' 只标的 / 次' : '可输入股票代码';
  $('scope').disabled = attached || Boolean(pageDraft);
  $('scope').closest('label').hidden = $('scope').disabled;
  const scopeSummary = $('scope-summary');
  scopeSummary.classList.remove('sr-only');
  $('dataset-clear').hidden = !attached;
  scopeSummary.textContent = attached ? '文件与问题定范围' : pageDraft ? '已带入研究范围' : label;
  $('scope').title = $('scope').selectedOptions[0]?.textContent ?? '';
  updateMarket();
}
import {chartDraft, pageDraft} from './research-conversation.js';

export function refreshScreeningTools() {
  $('send').disabled = Boolean(workspaceModules.activeResearch) || !$('prompt').value.trim();
  const usesScreening = screeningDraft($('prompt').value, selectedSkill, skills);
  const control = $('screening-dataset-control');
  const changed = control.hidden !== !usesScreening;
  control.hidden = !usesScreening;
  $('screening-templates').hidden = !skills.get(screeningId)?.workflows?.length;
  if (changed) updateScope();
  workspaceModules.planEditor.refresh();
}
import {screeningDraft} from './research-plan.js';

export function selectSkill(id) {
  const skill = skills.get(id);
  if (skill) { setChartDraft(null); setPageDraft(null); }
  const newDraft = !skill || selectedSkill !== skill.id;
  setSelectedSkill(skill?.id ?? null);
  $('skill-label').textContent = skill?.name ?? '研究技能';
  $('active-skill-name').textContent = skill?.name ?? '';
  $('active-skill-name').title = skill?.name ?? '';
  $('active-skill-name').hidden = !skill;
  $('skills-open').dataset.selected = String(Boolean(skill));
  if (!skill?.accepts_dataset) {
    $('screening-dataset').value = '';
    $('screening-dataset').setCustomValidity('');
  }
  refreshScreeningTools();
  updateScope();
  if (newDraft) workspaceModules.planEditor.reset();
  else workspaceModules.planEditor.refresh();
}

export function openScreeningTemplates(selection = $('scope').value) {
  const workflows = skills.get(screeningId)?.workflows;
  if (!workflows?.length) return;
  const dialog = $('screening-dialog');
  const scope = composerScope(selection);
  const scopeLabel = [...$('scope').options].find((item) => item.value === selection)?.textContent;
  const attached = !$('screening-dataset-control').hidden && $('screening-dataset').files.length;
  $('screening-context').textContent = attached ? `导入文件 · ${$('screening-dataset').files[0].name}`
    : `${scopeLabel ?? '当前自选范围'} · ${scope.symbols.length} 只标的`;
  $('screening-draft-note').textContent = $('prompt').value.trim()
    ? '载入模板会替换当前问题，发送前可编辑。' : '载入一个模板，编辑问题后发送。';
  $('screening-workflows').replaceChildren(...workflows.map((workflow) => {
    const item = el('li');
    const control = button('', 'skill-option', null, () => {
      $('prompt').value = workflow.prompt;
      selectSkill(screeningId);
      $('scope').value = selection;
      updateScope();
      workspaceModules.planEditor.reset({...workspaceModules.planEditor.value(), depth: workflow.depth});
      dialog.close();
      focusResearch();
    }, workflow.name);
    control.removeAttribute('aria-label');
    const title = el('span', 'skill-option-title');
    title.append(el('strong', '', workflow.name));
    control.append(title, el('span', 'skill-option-summary', workflow.detail),
      el('small', 'skill-option-source', workflow.evidence));
    item.append(control);
    return item;
  }));
  dialog.showModal();
}

export function useSkill(skill) {
  selectSkill(skill.id);
  suggestQuestion(skill.prompt);
  focusResearch();
}

export function openSkills() {
  const list = $('skill-list');
  list.replaceChildren();
  for (const skill of skills.values()) {
    const card = button('', 'skill-option', null, () => {
      $('skills-dialog').close();
      useSkill(skill);
    }, skill.name);
    card.removeAttribute('aria-label');
    card.dataset.skill = skill.id;
    card.setAttribute('aria-pressed', String(selectedSkill === skill.id));
    const title = el('span', 'skill-option-title');
    title.append(el('strong', '', skill.name), el('code', '', skill.command));
    const source = skill.requires_model ? '开源技能 · 需要大模型'
      : skill.accepts_dataset ? '腾讯财经 · 支持导入研究 JSON' : '需要 ' + skill.required;
    card.append(title, el('span', 'skill-option-summary', skill.summary), el('small', 'skill-option-source', source));
    list.append(card);
  }
  $('skill-clear').disabled = selectedSkill === null;
  $('skills-dialog').showModal();
}