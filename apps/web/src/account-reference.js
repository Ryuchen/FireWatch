// The strategy is account-scoped; holdings and cash are read from the paper ledger.
import { el } from './dom.js';

export function createAccountReference({account, request}) {
  const panel = document.getElementById('account-reference');
  const status = document.getElementById('account-reference-status');
  const body = document.getElementById('account-reference-content');
  let owner, serial = 0;

  function render(snapshot) {
    const details = el('details');
    details.append(el('summary', '', snapshot.strategy.title));
    const rules = el('ul');
    for (const rule of snapshot.strategy.rules) rules.append(el('li', '', rule));
    details.append(rules);
    body.replaceChildren(
      el('p', 'market-caption', '规则用于研究和手动模拟，不会自动成交。历史记录保留券商来源；两个账户的模拟现金在此合并显示。'),
      details
    );
  }

  async function refresh(force = false) {
    const current = account();
    if (!force && owner === current.id) return;
    owner = current.id;
    const read = ++serial;
    panel.hidden = !current.has_reference;
    status.textContent = '';
    body.replaceChildren();
    if (panel.hidden) return;
    status.textContent = '正在读取账户快照…';
    try {
      const snapshot = await request('accounts/' + encodeURIComponent(current.id) + '/reference');
      if (serial !== read) return;
      render(snapshot);
      status.textContent = '';
    } catch (error) {
      if (serial !== read) return;
      status.textContent = error.message || '未能读取账户快照。';
      const retry = el('button', 'button', '重试');
      retry.type = 'button';
      retry.addEventListener('click', () => refresh(true));
      body.replaceChildren(retry);
    }
  }
  return {refresh};
}
