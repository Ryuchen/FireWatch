# 行情来源与排障

[NativeFeed](../apps/macos/FireWatch/NativeFeed.swift) 管理外部行情连接、请求间隔、熔断和缓存。公开源可能延迟、限流或缺少部分证券。先检查标的、市场、币种、复权口径、交易日期和来源。

- 腾讯提供部分证券报价、分时和历史行情。境外日线也可来自 Yahoo。日、周、月线按请求发起时所在市场的收盘时刻筛选。腾讯 A 股日线附带报价时间时，报价也必须到达收盘时刻才接受当天数据。收盘后重新取数，不复用收盘前的请求或缓存。已完成日线可在断网后从本地读取。
- ETF 目录先请求东方财富行情接口。如果接口不可用，盘前、盘后或休市时可用[场内基金收盘表](https://fund.eastmoney.com/cnjy_bzdm.html)。只接受最近一个已收盘交易日的「市价」列。没有市价时保留缺数，不用基金净值填补。这张表缺少市价涨跌幅和成交额，不覆盖货币理财分类。盘中、日期不符或选择货币理财时跳过该表，继续尝试新浪。
- 国内期货合约优先读取东方财富六个交易所的分市场目录。夜盘报价时间和合约交易日分开记录，涨跌以昨结算为基准。目录缺页或代码重复时尝试其他来源。新浪返回空响应或超时时仅重试一次。
- 列表的「完整」指该来源的目录载入完整，不保证每个字段有值，也不保证各来源的统计口径一致。翻页沿用同一快照，过期后回到首页刷新。所有目录不可用时可能显示过期快照、ETF 样本或主力连续合约，页面会标明降级原因。
- 行情库位于 `~/Library/Application Support/FireWatch/data/market.sqlite3`。同一标的、同一复权口径的旧请求晚到时只补缺失日期，保留较新的价格和同步时间。历史缓存与实时模拟核价分开。无有效行情时保留缺数状态。

## 可选联网测试

以下命令从仓库根目录运行。测试会访问公开数据源。指定来源的用例可能在备用源正常时仍然失败。

```sh
FIREWATCH_TENCENT_LIVE=1 ./dev.sh test --filter NativeServicesTests.testPublicTencentFeed
FIREWATCH_TENCENT_LIVE=1 FIREWATCH_BACKFILL_LIVE=1 ./dev.sh test --filter NativeObservatoryTests
FIREWATCH_INTEL_LIVE=1 FIREWATCH_FOREIGN_LIVE=1 FIREWATCH_ASSETS_LIVE=1 ./dev.sh test --filter NativeAssetTests
```

`testPublicAssetSources` 要求 ETF 和国内合约都来自东方财富。`testSinaDirectoryLive` 只允许访问新浪，逐页核对唯一代码数。正式库副本、真实模型和公开行情的联验步骤见[决策闭环验收记录](decision-loop-verification.md)。
