export const reviewLimit = 10;

export function screeningReviewRows(result, visible) {
  const number = value => Number.isFinite(value) ? String(Number(value.toFixed(2))) : '—';
  return result.rows.filter(row => visible.has(row.symbol) && row.state !== 'excluded' && Number.isInteger(row.rank))
    .sort((a, b) => a.rank - b.rank).slice(0, reviewLimit).map(row => ({
      symbol: row.symbol, date: row.date || result.trading_date || null,
      summary: [
        '原排名 ' + row.rank, row.name, '收盘 ' + number(row.close),
        '前20日高 ' + number(row.prior_high), '日线量比 ' + number(row.rvol),
        '5期超额 ' + number(row.excess_5) + ' 个百分点',
        row.adjustment === 'qfq' ? '前复权' : row.adjustment, row.state,
      ].filter(Boolean).join(' · '),
    }));
}
