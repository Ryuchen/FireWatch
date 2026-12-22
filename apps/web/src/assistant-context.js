import {researchHeaders} from './identity.js';

export const assistantExamples = [
  '比较自选股最近 20 日的趋势、量能与风险',
  '当前自选中有哪些标的存在明显回撤风险？',
  '梳理自选股相关的近期研报观点与分歧',
];

export const reasoningEffortKey = 'fw-reasoning-effort';
const validEfforts = new Set(['', 'low', 'medium', 'high']);

export function readReasoningEffort(storage) {
  try {
    const value = storage?.getItem(reasoningEffortKey) ?? '';
    return validEfforts.has(value) ? value : '';
  } catch { return ''; }
}

export function writeReasoningEffort(storage, value) {
  const normalized = validEfforts.has(value) ? value : '';
  try { storage?.setItem(reasoningEffortKey, normalized); } catch { /* storage optional */ }
  return normalized;
}

async function requestPortfolios(accountId, body) {
  const response = await fetch('/api/identity/portfolios' + (body ? '' : '?account=' + encodeURIComponent(accountId)), {
    method: body ? 'PUT' : 'GET',
    cache: 'no-store',
    headers: {...researchHeaders(), ...(body ? {'Content-Type': 'application/json'} : {})},
    body: body ? JSON.stringify({account: accountId, portfolios: body}) : undefined,
    signal: AbortSignal.timeout(8000),
  });
  const data = await response.json().catch(() => ({}));
  if (!response.ok) throw new Error(typeof data.detail === 'string' ? data.detail : '自建组合同步暂不可用');
  return Array.isArray(data.portfolios) ? data.portfolios : [];
}

export function fetchResearchPortfolios(accountId) {
  return requestPortfolios(accountId, null);
}

export function saveResearchPortfolios(accountId, portfolios) {
  const clean = (portfolios ?? []).map(group => ({
    id: group.id,
    name: group.name,
    stocks: (group.stocks ?? []).map(stock => ({symbol: stock.symbol, name: stock.name ?? stock.symbol, sector: stock.sector ?? ''})),
  }));
  return requestPortfolios(accountId, clean);
}
