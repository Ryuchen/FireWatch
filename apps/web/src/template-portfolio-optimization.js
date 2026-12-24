export const portfolio_optimizationTemplate = `
      <section id="portfolio-optimization-view" class="market-overview" aria-labelledby="po-title" hidden>
        <header class="market-workspace-heading">
          <div><h1 id="po-title" tabindex="-1">组合优化</h1><p class="market-caption">资产配置模型、风险指标、调仓清单与压力测试</p></div>
        </header>
        <section class="panel market-block po-panel" aria-label="优化参数">
          <h2>优化模型与参数</h2>
          <div class="po-presets" id="po-presets" aria-label="资产类别快捷填入"></div>
          <form id="po-form">
            <div class="po-fields">
              <div class="field"><label for="po-symbols-input">标的名称（2–40 个，可多选）</label><div class="stock-capsule-box" id="po-symbols-box"><input id="po-symbols-input" type="text" data-placeholder="输入名称搜索后点选或回车添加" placeholder="输入名称搜索后点选或回车添加" autocomplete="off"></div><input type="hidden" name="symbols" id="po-symbols-value" value="sh510300 sh510500 sh511010 sh518880"><div class="stock-suggest-list" id="po-symbols-suggest" hidden></div><p class="stock-capsule-status">支持股票与 ETF 中文名称，点选候选加入胶囊</p></div>
              <label class="field">优化方法<select name="method" id="po-method">
                <option value="min_variance">最小方差</option>
                <option value="max_sharpe" selected>最大夏普</option>
                <option value="risk_parity">风险平价</option>
                <option value="black_litterman">Black-Litterman</option>
                <option value="kelly">Kelly 长期增长</option>
              </select></label>
              <label class="field">回看交易日数<input name="lookback_days" type="number" min="20" max="1500" value="252"></label>
              <label class="field">无风险利率（%）<input name="risk_free_rate" type="number" step="0.1" value="2.0"></label>
              <label class="field">组合总市值（元）<input name="portfolio_value" type="number" min="1" step="any" value="1000000"></label>
              <label class="field">佣金费率（万分之）<input name="commission_rate" type="number" step="0.1" value="3"></label>
            </div>
            <div id="po-bl-fields" hidden>
              <div class="po-fields">
                <label class="field">市场均衡权重 JSON<textarea class="po-textarea" name="market_weights" placeholder='{"sh510300":0.3,"sh510500":0.3,"sh511010":0.4}'></textarea></label>
                <label class="field">观点列表 JSON<textarea class="po-textarea" name="views" placeholder='[{"symbols":["sh510300"],"weights":[1],"expected_return":0.12,"confidence":0.7}]'></textarea></label>
                <label class="field">风险厌恶系数<input name="risk_aversion" type="number" step="0.1" value="2.5"></label>
                <label class="field">缩放因子 tau<input name="tau" type="number" step="0.01" value="0.05"></label>
              </div>
            </div>
            <div id="po-rebalance-fields">
              <details class="portfolio-details">
                <summary>调仓输入（当前权重与现价，可选）</summary>
                <div class="po-fields">
                  <label class="field">当前权重 JSON<textarea class="po-textarea" name="current_weights" placeholder='{"sh510300":0.4,"sh510500":0.4,"sh511010":0.2}'></textarea></label>
                  <label class="field">现价 JSON<textarea class="po-textarea" name="prices" placeholder='{"sh510300":3.8,"sh510500":5.6,"sh511010":115}'></textarea></label>
                </div>
              </details>
            </div>
            <div id="po-stress-fields">
              <details class="portfolio-details">
                <summary>压力测试情景 JSON（可选）</summary>
                <label class="field">情景列表<textarea class="po-textarea" name="scenarios" placeholder='[{"name":"A股下跌20%","shocks":{"sh510300":-0.2}}]'></textarea></label>
              </details>
            </div>
            <div class="portfolio-actions">
              <button type="submit" class="button button-accent">运行组合优化</button>
              <p class="market-caption">留空行情数据时自动拉取日线；也可通过接口直接传入历史净值序列。</p>
            </div>
          </form>
          <p class="po-status" id="po-status" role="status"></p>
        </section>
        <div id="po-results" hidden></div>
      </section>
`;
