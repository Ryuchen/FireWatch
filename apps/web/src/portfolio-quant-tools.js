/** Optional quant-math tooling for portfolio backtest results. */

const percent = value => `${value.toFixed(2)}%`;

function dailyReturns(equitySeries) {
  const returns = [];
  for (let i = 1; i < equitySeries.length; i += 1) {
    const previous = equitySeries[i - 1].equity;
    const current = equitySeries[i].equity;
    if (previous > 0) returns.push(current / previous - 1);
  }
  return returns;
}

export function riskAnalysisPanel({run, el, table, disclosure, request, account, percent: pct = percent}) {
  const content = el('div', 'portfolio-detail-content');
  const status = el('p', 'market-caption', '点击按钮使用 quant-trading-math 对选中规则的日收益做风险摘要。');
  status.setAttribute('role', 'status');

  const variantSelect = el('select');
  const captions = {all: '原规则 · 所有确认信号', top: '集中度限制 · 同日只取第一', walk: '滚动样本外'};
  for (const variant of run.variants) {
    variantSelect.append(new Option(captions[variant.id] ?? variant.id, variant.id));
  }

  const button = el('button', 'button', '运行风险分析');
  button.type = 'button';

  const result = el('div', 'portfolio-detail-content');

  button.addEventListener('click', async () => {
    const variant = run.variants.find(v => v.id === variantSelect.value);
    const returns = dailyReturns(variant.daily);
    if (returns.length < 2) {
      status.textContent = '日收益序列过短，无法计算。';
      return;
    }
    if (returns.every(r => Math.abs(r) < 1e-12)) {
      status.textContent = '选中规则在回测期内没有产生交易，日收益全部为零，无法计算风险指标。';
      return;
    }
    button.disabled = true;
    status.textContent = '正在调用 quant-trading-math…';
    try {
      const client = account();
      const response = await fetch('/api/research/quant/qtmath-risk', {
        method: 'POST',
        headers: {'Content-Type': 'application/json', 'X-FireWatch-Client': client},
        body: JSON.stringify({returns, periods_per_year: 252}),
        signal: AbortSignal.timeout(30000),
      });
      const data = await response.json();
      if (!response.ok) throw new Error(typeof data.detail === 'string' ? data.detail : '风险分析失败');
      result.replaceChildren(table(
        [['指标', 'string'], ['数值', 'string']],
        [
          ['Sharpe', data.sharpe.toFixed(3)],
          ['年化 Sharpe', data.annualized_sharpe.toFixed(3)],
          ['年化波动率', pct(data.volatility_annualized)],
          ['最大回撤', pct(data.max_drawdown)],
          ['95% VaR', pct(data.var)],
          ['95% ES', pct(data.expected_shortfall)],
          ['Kelly 比例', data.kelly_fraction.toFixed(3)],
          ['样本数', String(data.sample_count)],
        ],
        'quant-trading-math 风险摘要'
      ));
      status.textContent = `来源: ${data.source}`;
    } catch (error) {
      status.textContent = error.message;
    } finally {
      button.disabled = false;
    }
  });

  const controls = el('div', 'workspace-actions');
  controls.append(el('label', 'field', '规则'), variantSelect, button);
  content.append(controls, status, result);
  return disclosure('quant-trading-math 风险分析', content);
}

export function kronosForecastPanel({run, el, table, disclosure, account, percent: pct = percent}) {
  const content = el('div', 'portfolio-detail-content');
  const status = el('p', 'market-caption', '使用 Kronos 基础模型，基于选中规则的日收益曲线预测未来 K 线。首次运行需从 HuggingFace 下载模型。');
  status.setAttribute('role', 'status');

  const variantSelect = el('select');
  const captions = {all: '原规则 · 所有确认信号', top: '集中度限制 · 同日只取第一', walk: '滚动样本外'};
  for (const variant of run.variants) {
    variantSelect.append(new Option(captions[variant.id] ?? variant.id, variant.id));
  }

  const predInput = el('input');
  predInput.type = 'number';
  predInput.min = '1';
  predInput.max = '30';
  predInput.value = '5';
  predInput.className = 'input';

  const button = el('button', 'button', '运行 Kronos 预测');
  button.type = 'button';

  const result = el('div', 'portfolio-detail-content');

  button.addEventListener('click', async () => {
    const variant = run.variants.find(v => v.id === variantSelect.value);
    if (!variant || !variant.daily || variant.daily.length < 3) {
      status.textContent = '日收益序列过短，无法预测。';
      return;
    }
    const predLen = Math.max(1, Math.min(30, parseInt(predInput.value, 10) || 5));
    const bars = variant.daily.map(row => ({
      time: row.date + 'T15:00:00+08:00',
      open: row.equity,
      high: row.equity,
      low: row.equity,
      close: row.equity,
      volume: 0,
    }));
    button.disabled = true;
    status.textContent = '正在调用 Kronos 模型…';
    try {
      const client = account();
      const response = await fetch('/api/research/quant/kronos-forecast', {
        method: 'POST',
        headers: {'Content-Type': 'application/json', 'X-FireWatch-Client': client},
        body: JSON.stringify({bars, pred_len: predLen}),
        signal: AbortSignal.timeout(300000),
      });
      const data = await response.json();
      if (!response.ok) throw new Error(typeof data.detail === 'string' ? data.detail : 'Kronos 预测失败');
      result.replaceChildren(table(
        [['时间', 'date'], ['开盘', 'number'], ['最高', 'number'], ['最低', 'number'], ['收盘', 'number']],
        data.forecast.map(bar => [bar.time, bar.open, bar.high, bar.low, bar.close]),
        `Kronos 预测 · 未来 ${data.forecast.length} 根 K 线`
      ));
      status.textContent = `来源: ${data.forecast[0]?.source ?? 'kronos'} · ${data.forecast[0]?.source_url ?? ''}`;
    } catch (error) {
      status.textContent = error.message;
    } finally {
      button.disabled = false;
    }
  });

  const controls = el('div', 'workspace-actions');
  controls.append(el('label', 'field', '规则'), variantSelect, el('label', 'field', '预测步数'), predInput, button);
  content.append(controls, status, result);
  return disclosure('Kronos K 线预测', content);
}
