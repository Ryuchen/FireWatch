# Python 数据源 Adapter 架构重整与多资产观测台实施规划

状态：已批准方向（用户要求先规划后实现），按 Wave 1–4 依次交付、独立门禁合并到 `develop`。

## 1. 第一性原理：观测系统到底要回答什么问题

观测台不是把接口字段摆成卡片，而是让用户在最短时间内回答四层递进问题，并能一路点到证据：

1. **市场处于什么状态？（环境与温度）**：全市场真实上涨/平盘/下跌家数、涨跌停与强弱分布、成交总额、涨跌中位数；核心基准指数位置与日内区间。统计样本和口径必须写清，严禁拿「指数+自选」几十只冒充全市场宽度，严禁把停牌/缺失行情当平盘或 0。
2. **资金与强弱集中在哪里？（结构与主线）**：行业（31 个一级行业）与概念板块的今日/5日/20日涨跌、板块内上涨家数占比、成交额、主力净流入、领涨股；强弱是普涨还是仅龙头拉升。
3. **板块/品种内部是谁在驱动？（拆解与下钻）**：点击板块或资产列表项立即下钻到成分/合约/标的表格，再点击任意标的下钻到该资产类别专属详情（K 线、盘口、估值或合约参数、跨源报价对照、关联标的）。
4. **我的自选相对市场怎样？（组合对照）**：自选按行业板块或研究分组（`sector`）分组表格展示，组内真实行情自动补全，显示组均涨幅与所属行业整体涨幅对比、自选均涨与全市场宽度对比；缺失明确标 `—` 并给出计数。

用户新增要求：整个观测体系按资产类别覆盖 **股指（股票与指数）、ETF、期货、加密货币、大宗商品**，并补齐「数据源已经提供但界面没展示」的字段。

## 2. 现状实证病灶（代码与实测证据）

1. **单 provider 粗粒度熔断株连其它健康接口**：`firewatch_data.call()` 用 `breaker_for(provider)`（如 `eastmoney`），K 线主机 `push2his.eastmoney.com` RST 故障会把涨停池主机 `push2ex.eastmoney.com` 一起熔断跳过。项目已有按 host 键的 `breaker_key_for_url`（`firewatch_chat` 在用），但 `call()` 未用。
2. **部分 fetcher 裸 `client.get` 绕过限流与重试**：`fetch_quotes`、`firewatch_catalog.ranked` / `hk_ranked`、`firewatch_observatory._rank_data` 等直接请求，限流、重试、熔断策略不统一。
3. **单源直取无降级或数据本身缺行情**：
   - `/api/market/pool/{kind}` 只调 `eastmoney_pool`，东财故障直接 502。
   - 行业/概念排行若只依赖腾讯 `pt/getRank`，该端点故障则整个板块表为空。
   - 原生股票池 `/api/catalog/securities` 只返回本地静态名录（无 `quote` 行情字段），导致股票池大量指标列显示 `—`。
   - `fetch_quotes_chain` 本身不分批（大列表直接拼 URL 会超长），且只支持股票代码路由（`market_for` 对非股票代码误路由到 US 股票链）。
4. **资产类别覆盖断层**：
   - A 股 ETF（`sh510300`）代码已能过 `normalize` 和现有腾讯报价/K 线，但界面没有 ETF 列表与分类入口。
   - 期货、加密货币、大宗商品没有统一的规范标的 ID、报价/K 线链与详情视图；CoinGecko K 线模块已存在但未接入报价链。
   - 期货涨跌口径必须「较昨结算」（而非股票「较昨收」），不同品种单位差异大（元/克、元/吨、美元/桶、美元/盎司），必须在适配器层归一并保留单位与合约溯源。
5. **数据源已返回但未展示的字段**：腾讯个股行情已返回五档买卖盘口（`bid/ask`）、涨跌停价（`limit_up/down`）、振幅、换手率、量比、市盈率、市净率、总市值/流通市值；腾讯板块排行已返回 5日/20日/60日涨跌、主力流入/流出、换手率、领涨股；东财涨停池已返回连板数、封单资金、首次/最后封板时间、所属行业。界面大多未呈现。

### 本机实测可达性（规划当日真实探测，非纸面假设）

- 腾讯 `qt.gtimg.cn`：A股 ETF（`sh510300` 沪深300ETF、`sh518880` 黄金ETF）、美股 ETF（`usQQQ`）、港股 ETF（`hk02800`）报价正常；国际期货 `hf_GC`（纽约黄金）、`hf_CL`（原油）逗号分隔格式返回正常。
- 腾讯 `proxy.finance.qq.com` 排行接口：`pt/getRank`（31 个一级行业一次拿全，含 `zgb`、`lzg`、`zljlr`、`zdf_d5/d20`），`hs/getBoardRankList`（`aStock` 全 A `total=5584`，`count=200` 分页验证可用，`count=500` 被拒）。
- 新浪 `hq.sinajs.cn`（带 Referer）：国内期货主力 `nf_IF0`（沪深300指数期货连续）、`nf_AU0`（黄金连续）与国际 `hf_CL`/`hf_GC` 返回 200 完整字段（含持仓量、昨结算、买卖价）。
- 东财 `push2` `clist`：ETF 池 `fs=b:MK0021`（1417 只，含价格、涨跌幅、成交额、主力净流入）200；期货池 `fs=m:113,m:114,m:115,m:142`（964 个合约，含成交量、成交额、昨结）200；东财板块 `m:90+t:2` 可用作行业/概念排行备源（`BK...` 代码、`f104/f105` 涨跌家数、`f128/f140` 领涨股）。
- Yahoo `query1.finance.yahoo.com/v8/finance/chart`：`GC=F`（COMEX 黄金）、`BTC-USD` 均 200 返回价格、前值与币种。
- Binance 公开接口 `api.binance.com/api/v3/ticker/24hr`：无需密钥返回 `BTCUSDT` 最新价与 24h 涨跌幅（200）。CoinGecko 模块已内置。

## 3. 目标后端架构：端口 + 适配器 + 运行时治理 + 门面合并

新增子包 `apps/api/firewatch_adapters/`（含 `__init__.py`，每模块带模块 docstring，递归 `dependency_guard` 保证无环、不 import 测试模块）：

```
上层路由 / server FeedBus / MarketResearch / observatory / assets routes
        │  只依赖门面与标准模型
        ▼
MarketDataFacade（facade.py：数据集编排、链选择、部分合并、缓存与单飞刷新）
        │  通过 Adapter Port 调用，传入统一查询参数
        ▼
MarketDataAdapter（ports.py：Protocol/ABC，声明支持的资产类别与能力、默认超时、私有代码映射）
        │  所有外部 HTTP/TCP 请求统一走执行内核
        ▼
ProviderRuntime（runtime.py：host 级熔断 + provider 聚合健康记账 + 双层 RateGate + 超时舱壁 + 重试分类）
        ▼
Tencent / Eastmoney / Sina / Yahoo / SinaFutures / Binance / CoinGecko / Baostock / AkShare / Yfinance / apilot 适配器
```

### 3.1 核心契约（`ports.py`）

- **`MarketDataAdapter`** 基类/Protocol：
  - 类属性：`id`（如 `tencent`、`sina`、`eastmoney`、`binance`）、`name`、`asset_classes`（`frozenset[str]`）、`capabilities`（如 `{"quotes","bars","intraday","board_rank","etf_list","futures_list","pools"}`）、`rate_limit`、`burst`、`default_timeout`。
  - 方法按能力默认抛 `UnsupportedCapability`（门面直接跳过未声明能力，不计失败）：
    - `async fetch_quotes(ctx, refs: list[AssetRef]) -> dict[str, dict]`
    - `async fetch_bars(ctx, ref: AssetRef, period: str, adjustment: str, cutoff) -> tuple[list[dict], str | None, str | None]`（rows, basis, source_url）
    - `async fetch_board_rank(ctx, kind: str, direction: str, limit: int) -> list[dict]`
    - `async fetch_asset_list(ctx, asset_class: str, query: AssetListQuery) -> tuple[list[dict], int]`
    - `async fetch_limit_pool(ctx, kind: str) -> dict`
  - 私有符号映射由适配器内部函数负责（`to_native(ref)` / `from_native(code)`），对内绝不泄漏 `secid`、`nf_` 等源私有代码（原始合约代码作为 `instrument` 溯源字段保留）。
- **`DatasetEnvelope`** 标准返回信封（对外 JSON 亦带这些元字段）：
  - `data`（列表或字典）、`source`（主来源 adapter id）、`sources`（实际贡献来源 id 列表）、`partial`（是否有未补齐的缺失项或部分源降级）、`stale`（是否来自过期缓存）、`as_of`、`fetched_at`、`asset_class`、`missing`（未取到行情的标的/键列表）、`degraded`（`[{adapter, reason}]` 结构化降级原因，供 UI 显示「东财暂不可用，已由腾讯补齐」提示，但不遮罩可用数据）、`instrument`/`currency`/`adjustment`/`change_basis` 溯源信息。
  - **核心不变量**：只要链上还有任一来源能给出合法数据，`data` 就非空且正常返回 200（附 `partial`/`degraded` 标注）；只有所有来源都失败且无任何可用缓存时才抛 502/上游错误，并在 detail 中带 `degraded` 列表，绝不伪造 0 或凭空填满。

### 3.2 执行内核治理（`runtime.py`）

- **Host 级熔断隔离 + Provider 聚合健康记账**：
  - 所有经 `runtime.http_request` / 改造后的 `firewatch_data.call()` 请求，熔断跳过判定使用 `breaker_for(breaker_key_for_url(url))`（host 键，与 `firewatch_chat` 同一命名空间，`reset_breakers()` 一并清理）。
  - 每次失败/成功仍同步更新 `breaker_for(provider)` 的失败计数与状态供 `/api/market/providers` 汇总健康展示，但**不再用聚合 provider 熔断器去拦截其它 host**（`test_firewatch_transport.py` 只断言聚合 failures 计数，保持兼容；新增测试验证 `push2his` 熔断不影响 `push2ex` 请求发出）。
- **双层限流**：provider 级 `RateGate`（沿用 `PROVIDERS` spec）+ 重载批量端点独立 host 级 `RateGate`（如 `proxy.finance.qq.com` 单独 4/s burst 8、`hq.sinajs.cn` 单独 2.5/s burst 5），防止全市场宽度 28 页拉取挤占个股报价额度。
- **超时舱壁**：门面按能力施加总 deadline（单批报价 5s、板块排行单页 6s、ETF/期货列表 6s、单源 K 线 10s）；每源每能力限制最大并发（如全市场分页每波 4 页、波间 sleep 0.08s，与现有 `CatalogSync` 合规节奏一致）。慢源只占自己的超时窗口，不无限阻塞线程池/协程。
- **错误分类**：沿用 `classify`（`retry` 网络/RST/5xx 可重试、`blocked` 403/429/WAF 熔断+`penalize` 冷却、参数/schema 错误短退避且不误伤同 provider 其它主机）。

### 3.3 统一标的模型（`firewatch_assets.py`，新顶层模块）

- 资产类别常量 `AssetClass`：`equity`（股票）、`index`（股指指数）、`etf`、`futures`、`commodity`、`crypto`。UI 顶层类别「股指」对应 `index + equity`（内嵌区域市场 A股/美股/港股/日/韩/新切换，仅在股指 Tab 显示，不在全局跨页面存在）。
- 规范标的 ID（`symbol`）向后兼容规则：
  - 股票与 A 股场内 ETF：完全沿用现有格式（`sh600519`、`sh000001`、`sh510300`），`cnkey`、`market_for` 行为不变，现有持仓、自选、回测、券商账户零迁移。
  - 港股/美股 ETF：沿用 `02800.HK` / `QQQ` 形式，在 `AssetRef` 与接口返回中以 `asset_class="etf"` 标注类别，不靠代码猜测资产类型时结合目录/显式类别字段。
  - 国内期货：`FUT:IF0`（主力连续 `IF0`）、`FUT:AU2602`（具体合约）——大写命名空间，`normalize` 白名单正则 `FUT:[A-Z]{1,4}[0-9]{0,4}`；适配器映射到新浪 `nf_IF0`、东财 `secid`（`113/114/115/142/225`）。
  - 加密货币：`CRYPTO:BTC`（基准币种 USDT 或 USD，字段 `quote_currency` 明确标注 `USDT`/`USD`）——正则 `CRYPTO:[A-Z0-9]{2,15}`；映射 Binance `BTCUSDT`、Yahoo `BTC-USD`、CoinGecko coin id。
  - 大宗商品基准：`CMDTY:GOLD` 等固定白名单枚举键（见 4.5），`normalize` 白名单放行；映射 Yahoo `GC=F`、腾讯 `hf_GC` 或新浪 `hf_GC`。
  - **路由隔离**：新门面 `MarketDataFacade.quotes` 内部先经 `parse_asset_ref(symbol, asset_class_hint)` 解析为 `AssetRef`（带 `asset_class`、`market`、`currency`、`timezone`、`instrument_kind`、`native_hint`），再按 `asset_class` 选各自 Adapter 链；旧 `fetch_quotes_chain` 仅接收传统股票/ETF 代码，避免 `FUT:`/`CMDTY:` 被 `market_for` 误当美股。`normalize()` 扩展放行上述三类显式前缀，`cnkey` 保持不变。

## 4. 各数据集的适配器链与故障降级策略

### 4.1 报价 `quotes`（按资产类别分链，逐标的补缺 + 批量分块 ≤50）

| 资产类别 | 首选 → 备选一 → 备选二 → 本地兜底 |
| --- | --- |
| A股/ETF | 腾讯 `qt.gtimg.cn` → 新浪 `hq.sinajs.cn` → 东财 → Yahoo（经 `QUOTE_CHANNELS`） |
| 港/美/日/韩/新股与 ETF | 腾讯 → Yahoo → 新浪/东财（按现有链顺序） |
| 国内期货 | 新浪 `nf_` 期货报价 → 东财期货合约报价（东财 `ulist`/`clist` 过滤） |
| 国际期货 | 腾讯 `hf_` 报价 / 新浪 `hf_` 报价 → Yahoo `=F` |
| 加密货币 | Binance 24hr 批量 ticker → Yahoo `BTC-USD` 系报价 → CoinGecko `simple/price` |
| 大宗商品基准 | Yahoo `GC=F` 等 chart 报价 → 腾讯 `hf_GC` / 新浪 `hf_GC` |

- 门面按 `chunk_size=50` 分批调用 Adapter（保证 URL 长度安全），每批内部仍做逐标的链式补缺；多批并发受信号量限制（≤3）。任何一批失败只影响该批对应标的进入下一源/记入 `missing`，绝不让整组自选或整张列表失败。
- 保留 `firewatch_data.fetch_quotes_chain` 原签名与行为作为薄委托（供现有测试与 `server.py` FeedBus 调用），内部或新增门面共享底层批次与分块保护。

### 4.2 板块排行 `board_rank`（行业/概念）

链顺序：
1. **Tencent 适配器**：`pt/getRank`（`hy` 31 个、`gn` top 12~20、`hy2`），字段最全（今日/5日/20日、上涨家数/总家数 `zgb`、主力净流入 `zljlr`、成交额、领涨股 `lzg`）。
2. **Eastmoney 适配器**：`push2 clist` 板块行情（行业板块精选口径或全量板块过滤 `BK` 代码，含 `f3` 涨跌幅、`f6` 成交额、`f62` 主力净流入、`f104/f105` 涨跌家数、`f128/f140` 领涨股；`pct_5d/pct_20d` 该源无此字段时置 `None` 不编 0）。
3. **LocalComputed 本地计算兜底适配器**：用本地 `catalog_boards`/`catalog_members`（经 `firewatch_catalog.CatalogStore` 所有者方法，不写跨模块 SQL）取板块成分，调门面多源 `quotes` 批量补齐成分行情，计算板块等权平均涨跌幅、上涨家数/总数、成交额合计与领涨股（`turnover_amount` 加权或等权口径在 `basis` 字段注明），`main_inflow` 无来源标 `None`。

跨源板块标识统一：每条板块结果带 `canonical_board_id`（匹配本地 `catalog_boards.name` 对应的本地板块 id，用于统一下钻 `board-members`）与 `source_board_id`（来源自己的代码如 `pt...` 或 `BK...`），保证即使用东财兜底出排行，点击下钻仍能查到本地成分股。

### 4.3 全市场宽度 `breadth`

1. **Tencent 分页快照**（`hs/getBoardRankList` `aStock`，`count=200`，4 并发波 + 0.08s 间隔，服务端缓存 20s + 单飞锁）。
2. **Eastmoney `clist` 全 A 分页**（全 A `fs` 组合，页大小 200 并发 ≤4，字段 `f2/f3/f12/f13` 计算涨跌平盘、成交额 `f6` 合计，涨停按东财证券代码规则换算价格精度判定）。
3. **本地 `catalog_securities` 全 A 名录 + 门面多源批量报价计算**（缓存名录兜底）。

`breadth` 始终包含 `up/down/flat/traded/unquoted/total/limit_up/limit_down/strong_up/strong_down/median_pct/turnover_amount/buckets/scope_note`；非 CN 市场 `breadth=None` 并在 `warnings` 说明仅接入沪深京 A 股，绝不填假值。

### 4.4 涨停/跌停池 `pools`（改造现有单源接口）

- `/api/market/pool/{kind}` 改走门面 `limit_pool(kind)` 链：Eastmoney `getTopicZTPool/DTPool`（保留 `streak` 连板、`turnover_amount` 封单/成交额、封板时间、`industry`）→ LocalComputed 本地计算涨停/跌停名单（基于全市场快照或批量报价 + `limit_prices` 精确价比较，特有字段 `streak` 等无来源置 `None`，附 `basis: "price-limit-derived"`）。
- 保持 `/api/market/pool/{kind}` 响应顶层键（`kind/date/count/rows/...`）向后兼容，额外增量字段 `source/partial/degraded` 通过 `extra="allow"` 或模型透传。

### 4.5 多资产列表与行情补齐

| 类别 | 列表来源与规模 | 核心字段（已提供尽量展示） | 主备与兜底 |
| --- | --- | --- | --- |
| **ETF** | 东财 ETF 池 `b:MK0021`（1417 只）；本地目录 ETF 名录兜底 + 门面批量行情 | 代码（大写）、名称、分类、最新价、涨跌幅、涨跌额、成交额、换手率、振幅、主力净流入、开高低昨收 | 东财主源 → 本地 ETF 名录 + 多源 `quotes` 批量补行情。分类按透明关键词规则：宽基指数/行业主题/跨境海外/商品与黄金/债券固收/货币理财/其他 |
| **期货** | 国内主力连续白名单约 28 个品种（股指 IF/IC/IM/IH、国债 T/TF、贵金属 AU/AG、有色 CU/AL/ZN/PB/NI/SS、黑色 RB/HC/I/JM/J、能源 SC/FU/LU/BU/PG、化工 TA/MA/PP/PE/EG/PVC/FG/SA/UR、农副 M/Y/P/CF/SR/C/CS/JD/LH、新能源 LC/SI 等）+ 东财全合约池 964 个可切「具体合约」；国际期货约 10 个品种（GC/SI/CL/BZ/HG/NG/PL 等） | 合约/品种名、代码（大写展示）、最新价、涨跌幅（**较昨结算**）、涨跌额、成交量（手）、持仓量、昨结算、今开、最高、最低、成交额、交易日期时间、交易所 | 国内主力：新浪 `nf_` 批量（一次请求全拿）→ 东财期货池对应主力/合约映射兜底；具体合约：东财期货池分页 → 新浪单合约补；国际期货：腾讯 `hf_`/新浪 `hf_` → Yahoo `=F` |
| **加密货币** | 主流币白名单约 20 个（BTC/ETH/SOL/BNB/XRP/DOGE/ADA/AVAX/LINK/TRX/LTC/BCH/DOT/TON/NEAR/SUI/UNI/ATOM/ETC/APT 等）+ 自定义代码查询 | 币种、名称、最新价、计价币（USD 或 USDT 明确标注不混列）、24h涨跌幅、24h高/低、24h成交量、24h成交额、跨源报价价差%（可选对照） | Binance 批量 `ticker/24hr?symbols=[...]` → Yahoo `*-USD` → CoinGecko `simple/price`（含市值若有） |
| **大宗商品** | 固定基准白名单 10 个：黄金 GOLD(`GC=F`)、白银 SILVER(`SI=F`)、WTI原油 WTI(`CL=F`)、布伦特 BRENT(`BZ=F`)、铜 COPPER(`HG=F`)、天然气 NATGAS(`NG=F`)、大豆 SOYBEAN(`ZS=F`)、玉米 CORN(`ZC=F`)、小麦 WHEAT(`ZW=F`)、铂金 PLATINUM(`PL=F`) | 基准名、跟踪合约代码（instrument 溯源）、报价币种与单位（USD/盎司、USD/桶、USD/磅、USD/蒲式耳等明确标注）、最新价、涨跌幅、开高低昨收、日内位置；**内外盘联动列**：国内对应期货主力涨跌幅与报价单位、相关商品 ETF 代码与涨跌幅 | 国际报价 Yahoo 主源 → 腾讯 `hf_` → 新浪 `hf_`；国内联动列由期货适配器提供，ETF 联动由 ETF 报价提供——三路各自独立降级，一路失败不影响另两路展示 |

### 4.6 K 线与标的详情接口（按资产类别裁剪，不请求不支持的财报股东接口）

- **K 线统一入口** `GET /api/market/assets/bars?symbol=...&asset_class=...&period=...`（或并入 instrument bundle）：
  - 股票/ETF：沿用 `MarketResearch.series` 现有链（含仓库缓存、qfq/raw），不改现有 `/api/market/series` 行为与测试接缝。
  - 期货：东财期货 K 线（`push2his` secid 带期货 market id，复用 `eastmoney_bars` 支持 `secid` 映射的参数化）/ 新浪期货日 K → Yahoo（国际 `=F`）。
  - 加密货币：Binance `/api/v3/klines`（支持 `15m/1h/4h/1d` 多周期）→ CoinGecko OHLC（已有模块）→ Yahoo `BTC-USD` K 线。
  - 大宗商品：Yahoo `=F` K 线（`yahoo_bars` 参数化支持 symbol 透传）→ 国内对应期货主力 K 线兜底。
  - 返回统一 OHLCV 行 `{time, open, high, low, close, volume, amount?}` + `basis`/`adjustment`/`currency`/`source`/`stale`/`as_of`。
- **详情聚合接口** `GET /api/market/assets/detail?symbol=...&asset_class=...`：按 `asset_class` 只聚合该类别支持的块（一次请求返回或分块并行容错，每块独立降级，单块失败不影响其它块）：
  - `equity/index`：个股沿用现有 `/api/market/fundamentals/{symbol}`、`StockDetailView` 链路；补齐盘口五档/估值/涨跌停（直接由 facade 实时 quote 合并给出 `bid/ask/limit_up/limit_down/turnover_pct/relative_volume/amplitude_pct/market_cap/float_cap/pe/pb`）。指数类不做财报请求，改展示跟踪成分/行业（或 K 线与估值近似标注）。
  - `etf`：行情 quote + K 线 + 本地目录归属板块/行业 + 同分类 ETF 预览。
  - `futures`：行情 quote + K 线 + 合约信息（交易所、报价单位、计价币种、较昨结算口径、持仓量、交易日期）+ 同品种其它合约/国内关联商品基准联动（能拿到才填，否则 `None`）。
  - `crypto`：行情 quote + K 线 + 多源报价对照（Binance/Yahoo/CoinGecko 各自最新价、报价时间、相对主源价差%——单源失败仅该项标 unavailable）+ 基础市场信息（市值若 CoinGecko 返回）。
  - `commodity`：基准行情 quote + K 线 + 三市场联动表（国际基准、国内主力期货、对应商品 ETF 各自的最新价、涨跌幅、报价单位、来源、更新时间）。

## 5. REST API 契约（全部带 `response_model`）

保持现有 URL 不删不改语义，新增接口集中在 `/api/market/observatory` 与 `/api/market/assets`（放在 `firewatch_observatory.py` 与新 `firewatch_asset_routes.py`，门面通过 `request.app.state.market_facade` 单例访问，lifespan 创建并清理缓存）：

| 方法 & 路径 | 用途 | 备注 |
| --- | --- | --- |
| `GET /api/market/observatory/overview?market=CN` | 大盘真实宽度 + 31 行业 + top 概念 | 走门面链与缓存，返回 `breadth/industries/concepts/warnings/stale/as_of` |
| `POST /api/market/observatory/watchlist-enrich` | 多资产自选行情补全 + 行业归属 | 支持股票/ETF/`FUT:`/`CRYPTO:`/`CMDTY:`，按资产类别分组路由各自链；返回 `quotes/industries/asset_classes/missing` |
| `GET /api/market/observatory/board-members?board=...&offset=&limit=` | 板块成分下钻行情表 | 兼容本地 `pt...` board_id；返回成分行情（多源补全）、缺失计数、每行大写代码展示所需 `symbol` |
| `GET /api/market/pool/{kind}` | 涨停/跌停池（原路径） | 内部改走门面降级链，原返回字段保留 |
| `GET /api/market/assets/list?asset_class=etf|futures|commodity|crypto&category=&market=CN&sort=&offset=&limit=` | 多资产列表（ETF 分类、期货主力/全部合约/国际、商品基准、主流加密） | 统一分页与排序（服务端默认按涨跌幅/成交额），返回 `rows/total/asset_class/partial/stale/source/degraded/as_of` |
| `GET /api/market/assets/bars?symbol=...&asset_class=...&period=...` | 各资产类别 K 线 | 周期按类别白名单校验（422 非法周期），返回 `rows/basis/source/as_of` |
| `GET /api/market/assets/detail?symbol=...&asset_class=...` | 多资产详情聚合 | 按类别返回支持的块，块内独立降级 |
| `GET /api/market/providers` 扩展（原路径不变） | 数据源健康改为「provider + 各能力/host scope」视图 | 增量字段 `scopes`/`adapter_health`，旧字段保留 |

目录本地查询一律由 `CatalogStore` 在 `firewatch_catalog.py` 内新增方法暴露（表所有权守卫零违规）；K 线本地缓存继续走 `WarehouseStore` 公开方法。

## 6. 客户端界面规划（macOS 原生为主，Web 同源对齐）

### 6.1 信息架构调整

- 「市场观测台」顶部的全局区域市场条改为**资产类别主 Tab**：
  `股指` | `ETF` | `期货` | `加密货币` | `大宗商品`
  - 区域市场切换（A股/美股/港股/日本/韩国/新加坡）**仅在「股指」Tab 内显示**（落实用户此前「市场切换按业务诉求出现、不全局存在」的要求）。
  - 自选支持多资产：任何 Tab 列表中的标的可「加自选」（ETF 走 `addWatch` 存规范 symbol；期货/加密/商品按资产类别存入自选并打资产标签——非股票资产自选的移除与展示统一在「自选观测」里按资产类别或分组展示）。为避免跨资产自选与券商账户隔离语义混淆：**自选分组表格默认按当前资产类别过滤显示**（股指 Tab 显示股票/ETF 自选，期货 Tab 显示期货自选等，或统一在顶部「自选」区提供资产筛选胶囊）。具体实现选：自选统一存 `WatchStock`（`sector` 字段存分组标签，资产类别写入 enrich 返回的 `asset_class` 映射），「股指」Tab 的自选表只展示 equity/etf 或全部并在分组标题清晰标注资产类别；优先方案为**按当前 Tab 资产类别过滤自选 + 提供「全部资产自选」开关**，逻辑清晰不串味。股票代码展示一律大写（`symbol.uppercased()` 或规范代码），多选标的用胶囊（复用已有 `StockCapsulePicker`/胶囊样式）。
- 视觉与交互遵循现有 DESIGN tokens（4px 间距、8px 控件圆角、Linear/Vercel 克制风、`FWDataTable` 统一表格、点击整行/按钮热区可点、骨架加载、错误横幅带重试、缺失显示 `—` 与「未提供」区分）。主内容不使用卡片套卡片，优先用自然分组、分隔线、统一表格。

### 6.2 「股指」Tab（市场观测台核心重构）

1. **基准指数紧凑条**：一行 6 个指数紧凑单元格（指数名、最新点位、涨跌幅 `up/down` 色、日内位置条、来源/旧数据标记），去掉占半屏的 6 张高卡片。
2. **环境 vs 自选对照双栏**（自然分组面板而非嵌套卡片）：
   - 左「全市场宽度（沪深京 A 股 N 只）」：上涨/平盘/下跌大数字与红绿比例条、5 档涨跌分布条（≥5%、0~5%、平盘、-5~0%、≤-5%）、涨停/跌停家数、全市场成交额、涨跌中位数、数据时间与 stale/partial 标记。
   - 右「我的自选相对表现」：自选只数、自选均涨幅（对比市场涨跌中位数高/低多少个百分点）、自选上涨/下跌家数、领涨自选与领跌自选（点击直接下钻个股）。自选未补全行情时明确显示「补全中/缺失 X 只」。
3. **自选按板块分组表格**（用户点名要求）：
   - 工具行：分组切换 `按行业板块` / `按研究分组`、名称/代码过滤框、刷新按钮、行业或分组计数。
   - 每组：可折叠组头（组名、只数、组内平均涨跌幅、组内涨/跌家数；「按行业板块」时并列显示该行业板块整体涨幅作为对照），下方 `FWDataTable` 表格。列：证券（名称 + 大写代码副行）、最新价、涨跌幅、换手率、成交额、市盈率或量比、操作（`移除自选` 按钮，行点击下钻详情，行尾辅助提示可点）。
4. **板块强弱与资金排行 + 成分下钻**：
   - 板块类别切换 `一级行业` / `概念热点`；`FWDataTable`（限高内滚，表头固定）列：板块名、今日涨跌幅、5日涨跌、上涨家数/总数、成交额、主力净流入、领涨股（名称+涨幅）。支持三态表头排序（默认今日涨跌幅降序）。
   - **点击板块行 → 下钻到下方/右侧「板块成分」面板**（默认自动选中涨幅第一行业，开箱即有下钻内容）：成分股 `FWDataTable`（证券、最新价、涨跌幅、换手率、成交额、量比、市盈率、总市值），行点击 `model.detailSymbol = symbol` 下钻个股详情；选中板块存 `MarketStore` 保证从个股详情返回后仍停留在刚才下钻的板块。
5. **个股详情补全「数据源已提供但未展示」字段**：在现有 `StockDetailView` 行情摘要/图表区补入：五档买卖盘口表（`bid/ask` 五档价格与量）、涨跌停价、今开/昨收、振幅、换手率、量比、总市值/流通市值、数据时间与来源（这些字段在 `model.quotes` / 实时 quote 中已具备，直接读取渲染，缺失显示 `—`）。

### 6.3 「ETF」Tab

- 分类筛选胶囊/下拉：`全部`、`宽基指数`、`行业主题`、`跨境海外`、`商品与黄金`、`债券固收`、`货币理财`；搜索框（代码/名称）；刷新按钮。
- 统一表格 `FWDataTable`：证券（名称 + 大写代码）、最新价、涨跌幅、成交额、换手率、振幅、主力净流入、操作（`加自选`/`已自选` 切换）。支持表头三态排序与分页（上一页/下一页）。
- 点击 ETF 行 → 下钻 **ETF 详情页**：K 线图表（复用 `StockDetailView` 的 K 线渲染组件或抽取共享图表组件）、基本信息（类别、币种、来源、跟踪/分类说明）、完整行情扩展字段（开高低昨收、振幅、换手、量比、五档盘口若有）、相关板块与同主题 ETF 列表（点击可切换标的）。不显示股票专属的「财报/股东户数/现金流」标签。

### 6.4 「期货」Tab

- 子类别切换：`国内主力连续`（默认）/ `全部合约` / `国际期货`。
- 统一表格列：品种/合约（名称 + 大写代码与合约代码）、最新价、涨跌幅（表头注明「较昨结算」）、成交量（手）、持仓量、昨结算、今开、最高、最低、成交额、操作（加自选/下钻）。
- 点击期货行 → 下钻 **期货详情页**：K 线图表（日线及可支持的分钟周期）、合约信息面板（交易所、合约代码、报价单位、币种、昨结算、结算口径说明、持仓量、成交量、交易时间、数据来源）、**关联标的联动**（如 IF→沪深300指数、AU→黄金基准 `CMDTY:GOLD` 与黄金 ETF `sh518880`、CU→铜基准与国内铜价联动，同品种其它月份合约列表点击切换）。期货只观测与模拟参考，不展示真实下单入口。

### 6.5 「加密货币」Tab

- 主流币表格 + 顶部自定义币种查询（如输入 SOL 查询并临时加入列表）。
- 表格列：币种（名称 + `BTC` 代码）、最新价、24h 涨跌幅、24h 最高、24h 最低、24h 成交量、24h 成交额、计价币（USD/USDT）、操作（加自选）。
- 点击 → 下钻 **加密货币详情页**：多周期 K 线（`15m/1h/4h/1d` 切换）、24h 统计面板、**多源报价对照表**（Binance、Yahoo、CoinGecko 各自最新价、计价币、更新时间、相对价差%与各自可用状态——哪一家挂了哪一行就显示不可用，另两家正常显示，直接体现 Adapter 容错价值）、同板块热门币列表切换。

### 6.6 「大宗商品」Tab

- 上方：国际商品基准 `FWDataTable`（基准名称、跟踪合约、最新价、涨跌幅、开、高、低、昨收、报价单位、来源与时间）。点击选中基准并下钻下方联动区。
- 下方：**内外盘三市场联动对照表**（选中商品或同时展示全部核心商品的三列对照）：
  - 国际基准（美元/盎司、美元/桶、美分/磅等原币单位标注）
  - 国内对应期货主力（元/克、元/吨、元/桶标注）
  - 相关商品/主题 ETF（人民币价格与涨跌幅）
  - 涨跌幅同口径对比「国内主力涨跌% − 国际基准涨跌%」的联动强弱差（百分点），绝对价格绝不跨币种跨单位裸减（避免误导）。
- 点击任一联动标的（国内期货或 ETF）继续下钻其对应详情页。历史 K 线走势图展示选中基准走势。

### 6.7 Web 端对齐（Wave 4）

- Web 端市场观测台接入同一组 `/api/market/observatory/*` 与 `/api/market/assets/*` 接口：
  - 顶部增加相同的资产类别切换（区域市场切换移入股指类别内）；股指页替换静态板块标签为真实全市场宽度 + 行业/概念排行与成分下钻表 + 自选按板块分组表格（Web 已有 `table-sort.js` 表格与板块筛选基础）。
  - ETF/期货/加密/大宗 Tab 使用 Web 统一表格样式展示对应字段与详情抽屉/个股详情跳转；缺失/加载/错误重试/深色浅色一致。

## 7. 实施波次与验收门禁

每个 Wave 用独立 `feature/*` 分支，遵守表所有权、依赖守卫、docstring、`response_model` 与限流规则；合并走 PR（临时放宽保护 `contexts: []` 合并后立即恢复含 `app_id:15368` 的 `gate` 与 `enforce_admins:true` 并核验）；CI 额度耗尽期间全部以本地 `scripts/local_gate.sh` 退出码 0 为准。

- **Wave 1（分支 `feature/provider-adapters-core` → PR 到 `develop`）**：
  - 本规划文档落盘；已写好的观测台后端接口/目录查询方法先纳入（后续 Wave 2 把其上游调用切到门面）。
  - 实现 `firewatch_assets.py`（AssetRef 解析、正则、`normalize` 扩展、`market_for`/时间币种映射扩展的兼容保护）与 `firewatch_adapters/`（`ports.py`、`runtime.py`、`registry.py`、`facade.py`）。
  - 实现首批核心 Adapter：Tencent（quotes/rank/board members）、Sina（quotes）、Eastmoney（quotes/board_rank clist/limit pool）、Yahoo（quotes/bars 透传）、Binance（quotes/klines）、CoinGecko（quotes 增量/simple price + 现有 klines）、SinaFutures（国内 `nf_` 与国际 `hf_` quotes）、LocalCatalog/LocalComputed（本地名录、板块成分、本地计算排行与宽度兜底）。
  - `call()` 与 `firewatch_data.call` 改为 host 级熔断跳过 + provider 聚合健康计数保留；`fetch_quotes_chain` 加分批保护（对外签名与 monkeypatch 接缝不变）。
  - 单元测试覆盖纯函数（符号转换、limit 价、期货昨结算涨跌、盘口解析、合并补缺逻辑）与 runtime（host 熔断隔离、超时隔离、降级链切换、部分源失败仍返回合并数据）。
- **Wave 2（后端业务接口全面接入门面与多资产数据补齐）**：
  - 新 `/api/market/assets/list|bars|detail` 路由（ETF、期货、加密、大宗）；改造 `/api/market/observatory/*` 三个接口与 `/api/market/pool/{kind}` 走门面链；股票池 `/api/catalog/securities` 支持行情补全（或独立补全参数，让股票池不再满屏 `—`）；`/api/market/providers` 增量附 scope/adapter 健康。
  - 离线 `MockTransport` 契约测试（模拟主源超时/熔断/字段漂移时备源接管、跨源合并补缺、字段缺失不置 0、期货较昨结算口径、多源 crypto 对照）+ 本机隔离临时 DB 真实上游冒烟（验证各接口真实返回非空与延迟）。
  - 跑全量 `local_gate.sh`（后端全量 unittest + Web + 原生三腿全 PASS），PR 合入 `develop` 并清理分支。
- **Wave 3（macOS 原生多资产观测台 + 详情下钻 + 已提供字段补齐）**：
  - 按第 6 节实现 5 大资产类别 Tab、股指页全市场宽度 vs 自选对照、自选按行业/研究分组分组表格与折叠/组均对照、行业概念排行与成分下钻、ETF/期货/加密/大宗专属表格与详情页（K 线、多源报价对照、内外盘联动）、个股详情补五档盘口/涨跌停/换手量比/市值振幅等字段、股票池行情补全接入。
  - 新增 Swift 纯逻辑测试（分组计算、期货/资产格式化、多源价差计算）并全量 `local_gate.sh` 通过；打包自包含 Release App 冒烟通过后替换 `/Applications/Firewatcher.app`，实机截图逐 Tab 与下钻验收。
- **Wave 4（Web 端多资产对齐、文档与最终清理）**：
  - Web 观测台接入相同多资产与观测接口与分组自选表格；同步 `docs/architecture.md`、`AGENTS.md`（Adapter 边界与目录结构说明）与 `DESIGN.md` 如涉及 token 变更（默认不改 token 值，只复用）。
  - 全量门禁、PR 合入、恢复保护、本地与远端仅保留 `main`/`develop`、工作区干净、App 正常运行。

## 8. 验收硬指标

1. **故障隔离可证**：测试模拟某源全部超时/HTTP 500/连接 RST 时，其它源仍能独立完成请求（host 熔断不株连同 provider 其它域名）；模拟首选源整体宕机时，板块排行、涨停池、ETF/期货/加密/商品列表与自选行情仍由备源/本地计算返回非空数据（`partial`/`degraded` 如实标注），缺失字段为 `None` 而非 0。
2. **资产类别齐全**：股指、ETF、期货、加密货币、大宗商品五类在 macOS 原生界面各有真实非空表格、排序/筛选与下钻详情；自选按板块分组并以表格展示；所有股票代码大写展示。
3. **数据可溯源**：期货涨跌较昨结算且标注；商品/加密明确报价单位与币种；每条行情带 `source`、`as_of`、（K 线）`adjustment/basis` 与合约 `instrument`。
4. **工程门禁全绿**：全量后端 unittest（含新测试）、ruff、dependency_guard、表所有权测试、Web 测试/构建/CSS lint/DESIGN lint、原生 swift test 与 Release xcodebuild 全部退出码 0；自包含 App 打包冒烟与签名校验通过。

## 9. 追加规划：对标腾讯财经的个股详情页与资讯/实时走势补齐（用户追加需求）

### 根因实证（基于运行中的内嵌后端与代码审查）
- 后端实测贵州茅台已能返回：新闻 12 条、资金流 120 期、股东户数 10 期、主要财务 15 期、分时点 242 个（全部 HTTP 200）；但原生 `MarketStore.loadStockDetail` 把 8 个请求包在同一个 `try` 里一次性 `await`，**任一子接口失败即整组不赋值**，导致新闻/财务/资金/股东全部空白；同时新闻、资金流、股东、财务全部堆在「公司资料」Tab 深处，需要滚动数屏才能看到。
- 公告实测茅台 `sh600519` 返回 `items=0`、宁德/深股 `sz002815` 返回 10 条：根因为巨潮 `topSearch` 返回茅台 `orgId="gssh0600519"`（含字母），被 `firewatch_market.py` 中 `re.fullmatch(r"\d+", orgId)` 纯数字过滤丢弃。修复为安全字符串白名单 `[A-Za-z0-9_-]{1,40}`，并补非数字 orgId 单测。巨潮接口同时返回了 `financials`（定期财报公告列表）但原生 `DisclosuresDTO` 未解析展示。
- 分时接口 `period="line"` 后端早已返回 242 个点且第 4 列为累计成交额（元），但 `intraday_values` 未计算均价线；个股详情 `period` 仅日/周/月 K，无分时与五日分时。

### 腾讯财经个股页对标的数据与功能清单（本软件落地）
参考腾讯财经（`gu.qq.com` / 自选股）个股页结构，结合本项目投研定位重构个股详情：
1. **顶部行情头条（常驻）**：股票名称 + 大写代码 + 行业/概念标签（点击可下钻对应板块）+ 加自选/移除自选按钮；最新价大字、涨跌额、涨跌幅、币种、来源与 `as_of`（旧数据标记）；关键指标两行紧凑网格：今开、昨收、最高、最低、成交量、成交额、换手率、振幅、量比、均价、总市值、流通市值、市盈率、市净率、涨停价、跌停价。
2. **走势（默认 Tab）**：左侧图表 + 右侧五档盘口同屏（对标腾讯「左图右盘」布局）。
   - 周期切换：`分时`（默认，分时价格线 + `avg_price` 均价线 + 昨收虚线 `RuleMark` + 下方分时成交量柱、对称昨收 Y 轴、09:30/11:30/13:00/15:00 时间刻度）/ `五日`（后端新增 `period="line5"` 走腾讯 `day/query` 五日分时）/ `日K` / `周K` / `月K`（保留原 K 线指标与复权切换）。
   - 实时性：处于 `分时` 周期时每 15 秒自动轮询刷新分时数据（`.task` 循环随切 Tab/周期/页面销毁自动取消），顶部报价结合实时 quote；非交易时段照常展示当日收盘分时并注明数据时间，绝不伪造盘中跳动。
   - 五档盘口使用补全后的实时 quote（`model.quotes[symbol] ?? stockDetailQuotes[symbol]`，无盘口标的明确提示未提供），保留图表标注入口（原 `annotations` 功能不删除，放入「走势」下子入口或独立「标注」小按钮/Tab）。
3. **资金**：独立「资金流向」Tab 直接展示已有 `FlowSection`（超大/大/中/小单净额、30 日柱状图、明细表）。
4. **资讯**（补齐「个股相关资讯没有」问题）：子切换 `新闻` / `公告`（含「最新公告」与巨潮 `financials`「定期财报」两组，标题可点击打开原文/PDF）/ `研报`（新后端 `/api/market/company-intel/reports`：标题、机构简称、评级、分析师、发布日期、今年/明年预测 EPS、目标价区间、可点击正文链接）。每个子视图各自显示加载骨架、真实错误+局部重试、真实空态，不用统一 `暂无` 掩盖接口失败。
5. **财务与分红**（或 Tab `财务`）：已有 `FinancialsSection`（10 指标 + 各报告期表格）+ 新增分红送配表（`/company-intel/dividends`：报告期、分红方案文案、股权登记日、除权除息日、进度）。
6. **股东与资料**：保留 `股东` 独立 Tab（`HoldersSection`：股东户数及变动、机构历史、十大股东/流通股东/高管变动）与 `资料` Tab（公司概况、**主营构成** `/company-intel/business`：报告期切换、产品/行业/地区分类、主营收入、收入占比%、毛利率% 表格）。

最终 Tab 排布建议：`走势`（默认）、`资金`、`资讯`、`财务`、`股东`、`资料`（图表标注作为 `走势` 内的「标注」开关或次级子 Tab 保留，不丢失已有标注数据与能力）。数据溯源与「模拟交易只读、绝不下真实订单」边界不变。

### 后端新增/修改接口与规则
- 修复 `announcements` `orgId` 正则限制。
- `intraday_values` 与 `parse_five_day_line` 返回每行 `avg_price`（累计成交额/累计成交量股数，无累计额时 None）；`PERIODS` 增加 `line5` 并在 `MarketResearch.series` 接入 `line5_series`（腾讯 `day/query`，失败回退单日分时）。
- 新增 `GET /api/market/company-intel/{block}?symbol=&report_date=`（`block ∈ reports/dividends/business`，均带 `response_model`）：全部经 `ProviderRuntime` host 级熔断与东财 RateGate，180s 缓存 + 上游失败返回旧快照（`stale: true`），单块独立请求互不影响；非法 block 422、非 A 股标的 422（港美股继续用原新闻/EDGAR/HKEX 公告接口）。
