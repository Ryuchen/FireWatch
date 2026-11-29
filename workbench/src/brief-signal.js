import {markets, marketFor} from './state.js';

const days = Object.fromEntries(Object.entries(markets).map(([key, [, , timeZone]]) =>
  [key, new Intl.DateTimeFormat('sv-SE', {timeZone, dateStyle: 'short'})]));

export function conditionSignal(condition, session, quote, now = Date.now()) {
  const clock = days[marketFor(condition.symbol)];
  const stamp = Date.parse(quote?.as_of);
  if (!session || clock.format(now) !== session) return {label: '非计划交易日'};
  if (!Number.isFinite(stamp) || clock.format(stamp) !== session) return {label: '等待当日报价'};
  const amount = condition.code === 'volume';
  const actual = amount ? quote.volume : quote.price;
  if (!Number.isFinite(actual) || !Number.isFinite(condition.threshold)) return {label: '数据不足'};
  if (quote.stale || now - stamp > 15000 || stamp - now > 10000) return {actual, label: '延时快照'};
  const hit = amount ? actual >= condition.threshold : condition.code === 'upper' ? actual > condition.threshold : actual < condition.threshold;
  return {actual, hit, label: hit ? amount ? '量能达标' : '盘中触达' : '跟踪中'};
}
