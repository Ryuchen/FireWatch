# 量化开源生态调研与 FireWatch 功能路线

调研日期：2026-12-16。范围：GitHub 上 16 个量化研究、回测、模拟执行、绩效分析和组合配置项目的官方仓库，以及 LEAN、Qlib、Freqtrade 的关键官方文档。结论是产品能力对照，不代表对这些项目的数据质量、收益或实时执行能力作背书。

## 1. 调研方法

先盘点 FireWatch 已有能力，再按六个维度读取项目资料：研究数据、策略表达、回测与样本外验证、组合与风险、模拟执行、报告与运维。优先级遵循三个条件：

1. 能否增强“盘前计划—研究—回测—模拟—盘后复盘”的现有闭环。
2. 能否保留行情时点、复权口径、来源、版本哈希和账户隔离。
3. 数据与依赖是否已具备；缺少公司行动、汇率或历史成分时，不给出貌似精确的结果。

FireWatch 已有不可变策略版本、冻结行情复跑、滚动样本外验证、单因素敏感性、逐股与成本归因、敞口风控、模拟委托回执和日终检查。因此不建议替换回测引擎或重复建设 dry-run。

## 2. 项目对照

| 项目 | 核心设计 | 可转化功能 | 采用判断 |
| --- | --- | --- | --- |
| [QuantConnect LEAN](https://github.com/QuantConnect/Lean) | 事件驱动、模块化研究/回测/执行；[Algorithm Framework](https://www.quantconnect.com/docs/v2/writing-algorithms/algorithm-framework/overview) 将 Universe、Alpha、Portfolio、Risk、Execution 分开 | 策略阶段契约、可替换风控、公司行动账本 | 保留 FireWatch 当前信号/风控/执行分层；参考其[分红、拆股与持仓调整](https://www.quantconnect.com/docs/v2/writing-algorithms/securities/asset-classes/us-equity/corporate-actions)，不引入 C# 引擎 |
| [Microsoft Qlib](https://github.com/microsoft/qlib) | 数据处理、模型训练、回测、评估和在线滚动；模型与数据集工作流 | 因子实验、IC 分析、含成本超额评估、模型版本管理 | [Point-in-Time 文档](https://qlib.readthedocs.io/en/latest/advanced/PIT.html)证明公告时点的重要性；先做确定性因子，不急于引入模型动物园 |
| [NautilusTrader](https://github.com/nautechsystems/nautilus_trader) | Rust 核心、确定性事件架构，同一策略用于回测和实时执行，多资产与高精度金额 | 统一时间语义、订单生命周期、回测—模拟偏差报告 | FireWatch 继续复用同一策略到模拟计划；不引入 Rust 或实盘适配器。项目为 LGPL-3.0，依赖决策需单独审查 |
| [VeighNa / vn.py](https://github.com/vnpy/vnpy) | Gateway/App 按需组合，CTA、组合、仿真、算法执行、风控、数据管理 | 子组合盈亏、执行算法、模块边界 | 借鉴 portfolio manager 与 paper account 的产品分工；TWAP/冰山仅作为模拟执行路线 |
| [Freqtrade](https://github.com/freqtrade/freqtrade) | Dry-run、保护规则、回测、参数实验、WebUI 和状态报告 | 参数实验管理、账户级停止开仓、前视偏差诊断 | 已有 dry-run 与停止开仓；后续参考[截断数据对照的 lookahead-analysis](https://www.freqtrade.io/en/stable/lookahead-analysis/)，同时说明覆盖与误报/漏报边界 |
| [vectorbt](https://github.com/polakowo/vectorbt) | NumPy/Numba 向量化、参数广播、热力图、交易统计、滚动验证 | 双因素网格、参数稳定区、交互报告 | 产品模式适合策略实验室；其 Apache 2.0 + Commons Clause 不适合作为 FireWatch 直接依赖 |
| [RQAlpha](https://github.com/ricequant/rqalpha) | Mod 化账户、撮合、税费、风控、分析；A 股数据与公司行动 | A 股交易约束、权益事件、CSV 分析报告 | 只借鉴设计。仓库声明仅限非商业使用，不复制代码或引入为核心依赖 |
| [Backtrader](https://github.com/mementum/backtrader) | Analyzer、Sizer、佣金模型、订单类型、多数据与多周期 | 独立绩效分析器、仓位与执行假设 | 本期将绩效计算独立为纯模块；不把撮合与分析继续耦合在组合模块 |
| [Zipline-reloaded](https://github.com/stefan-jansen/zipline-reloaded) | 事件驱动、日历、数据 bundle、PyData 研究输出 | 冻结输入、可复用研究产物 | FireWatch 已有等价快照；项目当前以维护、兼容与安全修复为主，不作为新核心 |
| [Hummingbot](https://github.com/hummingbot/hummingbot) | 实时行情纸交易、Controller/Executor、订单状态与 PnL 监控 | 模拟执行器、实时偏差和状态监控 | 不采用交易所连接器；远期可比较 TWAP 等模拟执行假设 |
| [QuantStats](https://github.com/ranaroussi/quantstats) | 收益/风险指标、回撤、月度热力图、滚动统计、HTML tear sheet | 完整绩效报告与离线分享 | 本期直接落地。特别沿用其“期间指标与逐笔交易指标分开”的口径；自行计算以避免 pandas/scipy/绘图依赖链 |
| [PyPortfolioOpt](https://github.com/robertmartin8/PyPortfolioOpt) | 期望收益、协方差收缩、有效前沿、约束与离散股数 | 约束配置、离散调仓与剩余现金 | 优化结果必须同时给等权/逆波动基线、样本外结果和成本，不能只展示样本内最大 Sharpe |
| [Riskfolio-Lib](https://github.com/dcajasn/Riskfolio-Lib) | 下行/回撤风险、CVaR、风险贡献、HRP/HERC、换手约束 | 风险贡献、压力情景、组合优化 | 先提供可解释的组合诊断，再评估 CVXPY 求解器依赖 |
| [skfolio](https://github.com/skfolio/skfolio) | sklearn API、Walk-forward、purged CV、压力测试、因子模型、朴素基线 | 样本外选参、数据泄漏防护、压力测试 | 参数选择绑定验证窗口与最少交易数；组合优化保留等权和逆波动对照 |
| [OpenBB](https://github.com/OpenBB-finance/OpenBB) | “connect once, consume everywhere”，统一向 Python、API、研究工作台供数 | 数据适配层与统一输出 | 延续 FireWatch provider registry；新来源仍需授权、限速、字段映射和时点证据 |
| [AKShare](https://github.com/akfamily/akshare) | 中文金融数据接口、接口目录检索、本地 HTTP 服务 | 可选中文数据适配器 | 接口存在不代表数据授权或历史时点完整；不能直接替代 FireWatch 的证据与降级链 |

## 3. 共性规律与产品缺口

### 3.1 可信研究优先于策略数量

LEAN 的公司行动、Qlib 的 Point-in-Time、Freqtrade 的前视检查、skfolio 的样本外设计都在解决同一问题：历史结果是否使用了当时不可知的信息。FireWatch 已有时点财报、历史概念成分和冻结快照，后续任何因子或优化功能都必须沿用这套约束。

### 3.2 收益需要拆成四层

- **期间收益**：累计、年化、月度、基准超额。
- **期间风险**：波动、下行波动、回撤、尾部损失、跟踪误差。
- **已平仓交易**：胜率、盈亏比、Profit Factor、期望、持有期。
- **执行质量**：费用、滑点、拒单、未成交、回测与模拟偏差。

原回测摘要主要覆盖第一层和少量风险/成本，缺少可复用的绩效读模型与分享格式。

### 3.3 参数最优不等于策略稳健

vectorbt 的热力图适合发现稳定区，Freqtrade 和 skfolio 则提醒优化需要偏差检查与样本外验证。FireWatch 后续网格实验必须保留单因素基线、设置最少交易数、固定评价目标，并把训练与验证区间分开。

### 3.4 组合诊断先于组合优化

PyPortfolioOpt 自身也说明均值—方差对输入敏感，skfolio 强调朴素组合经常具有更强的样本外表现。FireWatch 应先展示集中度、相关性、风险贡献和压力情景，再考虑优化权重。

## 4. 已交付：P0 策略绩效与风险报告

后端 `firewatch_performance` 从冻结 history 和原始 result 派生报告。新建、历史读取、版本对比响应均覆盖全区间 variants 和 walk-forward selected/alternatives。Web 提供策略切换、指标卡、原生 SVG、月度收益、主要回撤、交易统计、等价数据表和自包含 HTML 导出。

绩效是**派生读模型**：不写入原始 BLOB，不改变 `input_hash`、`strategy_version`、敏感性 `result_hash` 或旧记录 `/verify` 的逐字段比较。金额继续使用整数分；不可用值返回 `null` 和原因，不使用零或无穷替代。

### 4.1 期间收益与风险口径

设起始资金为 \(C\)，第 \(t\) 日权益为 \(E_t\)，首日前权益 \(E_0=C\)，日简单收益为：

\[
r_t=E_t/E_{t-1}-1
\]

首个交易日也计入收益样本。设有效样本数为 \(N\)，年化交易日为 252，无风险利率当前固定为 0。

| 指标 | 公式或规则 |
| --- | --- |
| 累计收益 | \(E_N/C-1\) |
| 年化收益 | \((E_N/C)^{252/N}-1\)；权益非正时不可用 |
| 年化波动 | 日收益的样本标准差（分母 \(N-1\)）乘以 \(\sqrt{252}\) |
| Sharpe | 日收益均值 ÷ 日收益样本标准差 × \(\sqrt{252}\)；零方差不可用 |
| Sortino | 日收益均值 ÷ \(\sqrt{\operatorname{mean}(\min(r_t,0)^2)}\) × \(\sqrt{252}\)；无下行波动时不可用 |
| 最大回撤 | 从起始资金和历史权益峰值到后续权益的最大百分比跌幅 |
| 回撤持续期 | 峰值日至恢复日；未恢复时计算到最后一个交易日。另列谷底至恢复的交易日数 |
| Calmar | 年化收益 ÷ 最大回撤；最大回撤为零时不可用 |
| 月度收益 | 同一自然月内日收益连乘：\(\prod(1+r_t)-1\) |
| 正收益交易日 | 日收益大于 0 的天数 ÷ 有效交易日数；它不是已平仓交易胜率 |
| 平均暴露 | 每日 `market_value / equity` 的算术平均；权益非正的日期不进入均值 |
| 区间单边换手 | `(买入成交额 + 卖出成交额) / 2 / 区间平均权益`，不年化 |
| 95% VaR | 至少 20 个日收益样本；升序第 `ceil(5% × N)` 个收益对应亏损的正绝对值 |
| 95% CVaR | 上述最差尾部样本亏损均值的正绝对值 |

### 4.2 基准与超额口径

- 基准首日收益使用首个策略交易日之前最近一个可用收盘，后续使用相邻可用交易日收盘。
- 策略与基准按相同日期配对，不用未来日期补值；缺少任一共同日期时，Alpha、Beta、跟踪误差和信息比率为不可用。
- Beta 为策略与基准日收益的样本协方差 ÷ 基准日收益样本方差。
- 年化 Alpha 为 `(策略日均收益 − Beta × 基准日均收益) × 252`。
- 跟踪误差为策略减基准日收益的样本标准差 × \(\sqrt{252}\)。
- 信息比率为超额日收益均值 ÷ 超额日收益样本标准差 × \(\sqrt{252}\)。
- 图表把首日前策略与基准都归一为 100；缺基准的日期保留断点。

### 4.3 已平仓交易口径

按标的以先进先出方式配对买卖；同一买入回合的多次卖出累计已实现盈亏。当前组合回测每标的同时只持有一个回合，未平仓不计入交易胜率、盈亏比、Profit Factor 或每笔期望。

- 胜率：盈利已平仓回合 ÷ 全部已平仓回合。
- 盈亏比：平均盈利 ÷ 平均亏损绝对值。
- Profit Factor：总盈利 ÷ 总亏损绝对值；没有盈利或没有亏损时不可用，不输出无穷。
- 每笔期望：已平仓回合净盈亏的算术平均，包含费用。
- 平均持有：卖出交易日索引减买入交易日索引的均值，按回测交易日而非自然日。

## 5. 后续路线

### P1 · 公司行动与权益账本

**目标**：解决持仓期复权变化只能停止估值的问题。

事件至少包含 `symbol`、`kind`、`ex_date`、`record_date`、`pay_date`、`currency`、`ratio/amount`、`source`、`observed_at`。支持现金分红、送拆股，再评估配股。事件进入冻结快照，确定性调整现金、数量、成本和待成交委托；缺少事件时继续明确报未知。

**验收**：同一权益事件在回测和模拟账本中给出一致现金与持仓；变更事件会改变输入哈希，旧记录仍可复跑。

### P1 · 策略稳健性实验室

双因素网格/热力图、最少交易数门槛、显式选择目标、滚动样本外选参、截断复跑前视检查。保留现有单因素敏感性作为解释基线。

**验收**：每个候选参数都有相同冻结行情、训练/验证边界和费用口径；验证期不能参与参数选择；检查结果标明触发样本覆盖。

### P1 · 回测—模拟偏差分析

围绕同一策略版本比较信号、计划、实际模拟成交、拒单原因、费用与滑点，区分行情缺失、风控、流动性和人工撤单。

### P2 · 组合风险实验室

HHI、Top-N、板块集中度、相关矩阵、波动与风险贡献、历史和自定义压力情景。估值或历史不足时仅抑制受影响指标。

### P2 · 因子研究

首批 27 项趋势、动量、波动和量能因子已通过 `firewatch_factors` 落地，并与 EMA、RSI、BOLL 模板共用定义，详见 `docs/indicators-factors-strategies.md`。后续增加声明式因子覆盖率、IC/RankIC、分层收益、换手与衰减；财报严格按公告时点，不执行上传的任意 Python。先提供可解释因子，再评估 ML 工作流。

### P2 · 跨市场回测

先抽象市场日历、交易单位、费用、币种、汇率、基准和公司行动，再逐市场开放。不得把 A 股 T+1、100 股一手或费率直接复制到 US/HK/JP/KR/SG。

### P3 · 配置与执行研究

等权、逆波动、风险平价和约束优化必须同页比较，包含离散股数、剩余现金与换手成本；TWAP 等执行算法只用于模拟，不接真实订单。

## 6. 验证要求

- 指标由手工可算 fixture 和边界测试固定，旧回测创建/读取的派生结果一致。
- 全量后端、Web、Flutter 测试与构建通过，依赖守卫无环。
- 浏览器实际运行策略切换、历史读取、缺失基准和 HTML 下载；导出文件断网可读，无外部脚本或用户文本注入。
- 后续路线中的每一项都必须复用账户隔离、来源时间戳和“缺失不等于零”的产品约束。
