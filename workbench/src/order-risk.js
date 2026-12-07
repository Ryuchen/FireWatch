import {displayTicker} from './state.js';

const money = new Intl.NumberFormat('zh-CN', {style: 'currency', currency: 'CNY'});
const yuan = cents => cents == null ? '待核对' : money.format(cents / 100);

export function orderRiskDetail(el, risk) {
  if (!risk) return '—';
  const {requested_quantity: requested, approved_quantity: approved} = risk;
  const detail = el('details', 'order-risk');
  const status = risk.missing_marks?.length ? '持仓待估值' : !approved ? '未获额度' : approved < requested ? '已缩量' : '通过';
  detail.append(el('summary', '', status));
  const body = el('div', 'order-risk-body');
  body.append(el('strong', '', `预算可买 ${requested} 股 · 核准 ${approved} 股`),
    el('p', '', `可用现金 ${yuan(risk.cash_before)} · 本单预算 ${yuan(risk.budget)}`));
  if (risk.matched_quantity != null) {
    body.append(el('p', '', `盘口撮合 ${risk.matched_quantity} 股 · 金额 ${yuan(risk.matched_amount)} · 费用 ${yuan(risk.matched_fee)} · 开盘估值 ${yuan(risk.matched_open_value)}`));
  }
  if (risk.nav_before != null) {
    body.append(el('p', '', `人民币净值 ${yuan(risk.nav_before)} → ${yuan(risk.nav_after)}`));
  }
  if (risk.limits.length) {
    const limits = el('ul');
    for (const limit of risk.limits) {
      const name = limit.key === 'stock_exposure_pct' ? displayTicker(limit.name) : limit.name;
      const row = el('li');
      row.append(el('strong', '', name + ' · ' + limit.pct + '%'),
        el('span', '', `${yuan(limit.before)} → ${yuan(limit.after)} / 上限 ${yuan(limit.ceiling)}`));
      if (limit.binding) row.append(el('span', 'market-caption', '原委托超限'));
      limits.append(row);
    }
    body.append(limits);
  }
  for (const item of risk.missing_marks ?? []) {
    body.append(el('p', '', displayTicker(item.symbol) + ' · ' + item.reason));
  }
  if (risk.holdings.length) {
    const holdings = el('details');
    holdings.append(el('summary', '', `开盘持仓估值（${risk.holdings.length}）`));
    for (const stock of risk.holdings) {
      holdings.append(el('p', '', [displayTicker(stock.symbol), stock.quantity + ' 股', yuan(stock.value),
        ...(stock.groups ?? [])].join(' · ')));
    }
    body.append(holdings);
  }
  detail.append(body);
  return detail;
}
