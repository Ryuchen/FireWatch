# FireWatch 架构

FireWatch 是 macOS 14+ 的 SwiftUI 和 AppKit 应用。主程序、模拟任务和数据存储都在应用进程中。关闭应用会结束后台任务。

## 数据流

- [AppModel](../apps/macos/FireWatch/AppModel.swift) 启动时准备工作区，加载交易日历，启动跟踪、简报、模拟队列和历史回填。访客使用原有的本机标识，账户登录后使用用户和证券账户共同限定读写范围。
- [APIClient](../apps/macos/FireWatch/APIClient.swift) 将界面请求分派给本机模块。`/api/…` 是内部操作标识。登录会话只保存在内存，退出或重新登录时核对会话归属。
- [NativeFeed](../apps/macos/FireWatch/NativeFeed.swift) 直接访问公开行情源。过期报价会标记，不能作为实时模拟成交依据。目录缺项与价格为零分开处理。
- [NativeWorkspace](../apps/macos/FireWatch/NativeWorkspace.swift) 负责本地操作。[WorkspaceDatabase](../apps/macos/FireWatch/WorkspaceDatabase.swift) 检查数据库结构和版本，在支持的历史库升级前建立备份。资金按整数分保存，同一请求重放不得重复记账。
- [NativeResearch](../apps/macos/FireWatch/NativeResearch.swift) 组织本地材料。启用外部模型时，所选服务会收到本次请求的内容。模型配置与会话隔离，研报索引仅保存元数据。
- [DecisionStore](../apps/macos/FireWatch/DecisionStore.swift) 按当前账户读取草稿、发布版本、关联、复盘、提醒及实验。[NativeDecision](../apps/macos/FireWatch/NativeDecision.swift) 在跟踪库事务内核对修订号、请求回执、证据归属和版本。模拟成交和决策关联同时成功或同时回滚。已有成交只增删关联，解除时保留时间和理由。
- [DecisionScan](../apps/macos/FireWatch/DecisionScan.swift) 按版本认领检查，取数在事务外执行。写回要求租约仍有效且档案仍在跟踪同一版。[DecisionCheck](../apps/macos/FireWatch/DecisionCheck.swift) 使用上海交易日历、收盘后同步的不复权日线和同币种模拟账。交易日历缺口、缺数与条件未触发分开处理。
- [DecisionComparison](../apps/macos/FireWatch/DecisionLinks.swift) 逐账核对数量、价格、费用及发生时点。复盘保存前用原策略引擎复跑关联回测，事务内再核对关联集合。复盘留存当时的结果，后续匹配更正只影响当前明细和新复盘。
- [DecisionChallenge](../apps/macos/FireWatch/DecisionChallenge.swift) 根据已发布版本和用户勾选项构造本轮材料。模型回复只能作为推断引用。[DecisionExperiment](../apps/macos/FireWatch/DecisionExperiment.swift) 在复验前固定输入摘要、参数、候选版本和样本区间，独立性按标的与日期重叠核对。
- [EvolutionJob](../apps/macos/FireWatch/EvolutionJob.swift) 按代提交模拟实验，门控由本机计算。Kronos 从本机缓存加载校验过的模型文件。

## 构建和恢复

从根目录运行 `./scripts/local_gate.sh`。正式应用标识为 `com.ryuchen.FireWatch.native`。启动前退出旧版，详见[数据保留和验收范围](swift-migration.md)。
