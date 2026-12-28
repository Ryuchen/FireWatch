# FireWatch 原生版升级说明

当前源码只构建 macOS 原生应用。开发与发布共用同一套 Swift 实现。旧服务、浏览器工作台和兼容包已从项目移除。本次按用户决定提前切换，部分旧工作流尚未得到等价验证。

## 升级前

1. 退出旧应用，避免两个版本同时写入数据库或执行模拟计划。
2. 备份整个 `~/Library/Application Support/FireWatch/data/` 目录。保留行情、跟踪、模型设置、技能、缓存及 SQLite 日志文件。备份必须存放在仓库外。
3. 在项目根目录执行 `./dev.sh package-native`。打开 `apps/macos/build/native/Build/Products/Release/FireWatch.app`，使用原本机账户或访客工作区。升级后可能需要重新登录。
4. 检查账户、持仓、账本、历史回测与研究记录。此前独立验收版使用的 `FireWatch Native Preview/data` 保持隔离，不会自动并入正式数据。

## 存储与恢复

- [数据库初始化](../apps/macos/FireWatch/WorkspaceDatabase.swift) 在创建空库前检查遗留事务日志，拒绝较新版本和无法识别的结构。已知旧版跟踪库升级前保留备份。操作失败时先检查提示，勿直接删除旧库。
- 决策档案使用跟踪库版本 2，行情库仍为版本 0。首次启动会校验支持的版本 0 或 1，在升级前生成 `BeforeUpgrade-` 开头的备份目录。旧的自选、文档、成交流水和压缩回测保留原义，原记录需要用户主动关联。旧应用不能直接打开已升级的跟踪库。
- [会话修复脚本](../scripts/repair_firewatch_sessions.swift) 只支持跟踪库版本 1。版本 2 或其他版本会在写入前停止。不要手工修改版本号来运行脚本。
- 恢复时先退出应用并另存当前完整目录，再从同一时间点的备份恢复整个目录。不要混用不同快照的数据库与日志。
- 客户端仅读取已有的 Kronos mini、small、base 及对应分词器权重。默认从 `~/.cache/huggingface/hub` 读取，支持 `HF_HOME` 和 `HF_HUB_CACHE`。缺失时显示错误，不会自动下载。

## 验证

```sh
./scripts/local_gate.sh
FIREWATCH_VERIFY_LOCAL_COPY=1 ./dev.sh test --filter WorkspaceCopyTests.testReadOnlyLocalCopy
FIREWATCH_KRONOS_LOCAL=1 FIREWATCH_KRONOS_ALL=1 ./dev.sh test --filter NativeKronosTests
```

- [正式库副本检查](../apps/macos/FireWatchTests/WorkspaceCopyTests.swift) 使用仅当前用户可访问的临时目录。有 WAL 和共享内存文件时，通过 SQLite 只读连接在线备份。缺少其中之一时，先复制主文件和现有 WAL，逐文件比对内容，在副本上打开 SQLite。发现回滚日志或复制时文件变化会中止检查。不要自行删除正式库日志。
- 完整性检查、升级和结构核对都在临时副本中执行，结束后清理。默认测试使用隔离库和固定样本。显式启用[行情、模型及副本联验](decision-loop-verification.md)时，仅用副本内新建的测试账户执行模拟交易。
- [行情联网检查](market-data.md) 需单独启用。东方财富和新浪的目录分别检查。旧版 BaoStock 通道不再提供。
- 本机模型完成过两代进化，两个候选均被反方否决。真实模型晋级后的多日模拟、部分分钟指标和更长区间回填仍需验证。自定义模型执行研究工具时需要支持 `response_format` 的 `json_object` 模式。旧工作台独有的页面和操作不再可用。旧版未完成的半代进化记录保留，无法自动续跑时请保留原记录并新建计划。

## 第三方许可

[Kronos](../apps/macos/FireWatch/Resources/Kronos-LICENSE.txt) 原始推理逻辑采用 MIT 许可，版权归 ShiYu。

[Yams 6.4.1](../apps/macos/FireWatch/Resources/Yams-LICENSE.txt) 用于读取社区技能的 YAML 头部。

[CryptoSwift 1.10.0](../apps/macos/FireWatch/Resources/CryptoSwift-LICENSE.txt) 用于兼容历史 scrypt 密码记录。

This product includes software developed by the "Marcin Krzyzanowski" (http://krzyzanowskim.com/).
