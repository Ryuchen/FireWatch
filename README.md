<div align="center">

<p>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/firewatch-dark.svg">
    <img src="docs/brand/firewatch-light.svg" alt="FireWatch · 吹哨人" width="228">
  </picture>
</p>

<h1>从盘前计划到盘后复盘的证券研究工作台</h1>

<p>为什么把一只股票加入自选？当时看了哪份研报？收盘后，哪些判断还成立？<br>
吹哨人把六个市场的行情、研究资料和模拟成交放在一起，方便你回看每次判断的依据。</p>

<p>
  <a href="https://github.com/Ryuchen/FireWatch/actions/workflows/ci.yml?query=branch%3Adevelop"><img src="https://img.shields.io/github/actions/workflow/status/Ryuchen/FireWatch/ci.yml?branch=develop&amp;style=for-the-badge&amp;label=CI" alt="develop 分支 CI 状态"></a>
  <a href="#运行入口"><img src="https://img.shields.io/badge/Platforms-macOS-122E5C?style=for-the-badge" alt="macOS"></a>
  <a href="#研究流程"><img src="https://img.shields.io/badge/Markets-6-0062c7?style=for-the-badge" alt="六个市场"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-Apache%202.0-122E5C?style=for-the-badge" alt="Apache 2.0"></a>
  <a href="https://github.com/Ryuchen/FireWatch/stargazers"><img src="https://img.shields.io/github/stars/Ryuchen/FireWatch?label=Stars&amp;color=e3b341&amp;style=for-the-badge" alt="GitHub Stars"></a>
  <a href="https://github.com/Ryuchen/ImageBed/blob/sponsor/SPONSOR.md"><img src="https://img.shields.io/badge/Sponsor-%E2%99%A5-d45c80?style=for-the-badge" alt="赞助 Ryuchen"></a>
</p>

<p><strong>
  <a href="README.en.md">English</a> ·
  <a href="#快速开始">快速开始</a> ·
  <a href="#研究流程">研究流程</a> ·
  <a href="#运行入口">开发</a> ·
  <a href="CONTRIBUTING.md">贡献指南</a>
</strong></p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/workbench-dark.png">
  <img src="docs/images/workbench-light.png" alt="吹哨人市场观测台，展示示例行情、市场宽度和自选表现" width="920">
</picture>

<sub>市场观测台 · 所有报价和标的均为演示数据</sub>

</div>

## 界面与外观

海蓝哨子标识 FireWatch，研究标签和分时价格沿用海蓝色。市场涨跌用红绿与正负号区分，行情缺失显示「—」。在「设置 → 外观」切换浅色、深色或跟随系统。

[图标与配色](DESIGN.md) · [应用图标](docs/brand/firewatch-mark.svg)

## 快速开始

运行环境为 macOS 14 及以上。开发需要带 Swift 6.2 或更高版本的 Xcode。首次构建会解析 Package.resolved 中锁定的依赖。

```sh
./dev.sh native
```

在应用中选择本机工作区，或登录本机账户。模型服务按需在设置中配置。升级前退出旧版，避免两个版本同时执行模拟任务。

### 找到并引用第一份研报

1. 打开「研究助手」，点「检索与引用研报」，输入 `AQR` 后按回车。也可以在对话中直接发送 `/研报 AQR`。检索索引无需模型密钥。
2. 选一条结果，核对机构、标题和日期。标有「收录」的日期表示进入索引的时间，引用时请到原文确认发布日期。
3. 打开原始链接阅读正文。选「保存书目信息」可把出处存进决策草稿，选「引用」会把标题和引用标记放入助手输入框。使用命令检索时，可在标题下选择「打开原文」或「存为待核实材料」。

[研究索引](research-index/)保存书目信息和原始链接。正文的访问权限与使用条款由出版机构决定。

## 研究流程

工作台覆盖 A 股、美股、港股、日本、韩国和新加坡市场。跨市场比较前，先确认当地交易日、时区和行情更新时间。

第一次使用可以从「决策 → 记录机会」开始。填入代码后即可保存草稿。写下假设、依据、反证或缺口，选择观望并设定复核日期，确认发布。到期后从「今日」打开原版，记录结果。没有成交也可以复盘。下次在「复盘」按代码或标签查找，用「引用到新草稿」带入经验。以上步骤均可离线完成，无需模型。

| 你想核对什么 | 从哪里开始 | 操作 |
| --- | --- | --- |
| 今天需要处理哪些事？ | 今日 | 查看到期计划、条件触发与数据缺口。应用关闭期间不监测，重新打开后补查可核验的日线。 |
| 哪些标的值得跟踪？ | 市场 → 股票池 | 在候选行建档。从研究助手的 A 股选股结果创建跟踪，回到「今日 → 跟踪任务」核对历次结果。 |
| 当初为什么选它？ | 研究、决策 | 从个股、研报、选股脑图或助手回答保存材料。用版本和时间线回看当时的依据。 |
| 收盘后，盘前判断还成立吗？ | 今日 → 计划与复盘 | 引用具体条件，对照盘前简报和收盘日线。A 股个人条件按不复权日线核验，缺数据时显示无法核验。 |
| 执行与计划差在哪？ | 组合、复盘 | 在录入模拟成交时选择决策版本，或手动匹配已有流水。模拟盘与券商台账分别计算。 |
| 换一套规则会怎样？ | 实验室 → 策略回测 | 比较放量突破、EMA、RSI 或 BOLL 策略。关联已保存的回测后，在决策档案登记复验，或在进化实验室核对候选与前向模拟。 |

详见[重构方案](docs/decision-loop-refactor.md)、[闭环操作与验收记录](docs/decision-loop-verification.md)、[台账导入约定](docs/ledger-eod.md)和[原生版升级说明](docs/swift-migration.md)。

每个账户都有独立的跟踪记录和模拟账本。**吹哨人不会向券商发送真实订单。** 模拟成交受数据和撮合假设影响，无法保证实盘成交价格或收益。

## 运行入口

| 命令 | 用途 |
| --- | --- |
| `./dev.sh native` | 构建并打开调试版 |
| `./dev.sh test` | 运行 Swift 测试 |
| `./dev.sh package-native` | 构建 Release、临时签名并用隔离库自检 |
| `./scripts/local_gate.sh` | 测试、研报采集自检和打包 |

当前版本为 **v0.5.0(a)**。打包产物在 `apps/macos/build/native/Build/Products/Release/FireWatch.app`，压缩包在 `apps/macos/build/native/FireWatch-v0.5.0(a)-macOS.zip`。首次升级前退出旧版本，完整备份 `~/Library/Application Support/FireWatch/data/`。跟踪库升级到版本 2 后，回退需要恢复配套备份。保管好模型配置和账户文件。

默认测试使用隔离样本。`FIREWATCH_TENCENT_LIVE`、`FIREWATCH_BACKFILL_LIVE`、`FIREWATCH_FOREIGN_LIVE`、`FIREWATCH_ASSETS_LIVE` 和 `FIREWATCH_INTEL_LIVE` 设为 `1` 时访问相应公开数据源。`FIREWATCH_KRONOS_LOCAL` 和 `FIREWATCH_KRONOS_ALL` 使用已安装权重，`FIREWATCH_VERIFY_LOCAL_COPY` 只在正式数据库副本上验证。用 `FIREWATCH_DECISION_LIVE` 联验决策闭环时，还需指定本机服务的 `FIREWATCH_MODEL_PORT` 和 `FIREWATCH_MODEL_NAME`。见[完整命令及验收记录](docs/decision-loop-verification.md#复跑方式)。

[架构与数据](docs/architecture.md) · [迁移说明](docs/swift-migration.md) · [行情来源](docs/market-data.md) · [指标和策略](docs/indicators-factors-strategies.md) · [贡献指南](CONTRIBUTING.md) · [安全报告](SECURITY.md)

## 开发与支持

我在 **Nexus-OPC** 工作流中以 **Orca** 为基础，借助 **Codex、Antigravity 和 DeepSeek** 开发和维护 FireWatch。

如果吹哨人帮你把盘前计划和盘后复盘连起来，欢迎[通过微信或支付宝赞助](https://github.com/Ryuchen/ImageBed/blob/sponsor/SPONSOR.md)，也欢迎在 [Issues](https://github.com/Ryuchen/FireWatch/issues) 分享使用反馈。

<table align="center">
<tr>
<td align="center"><a href="https://github.com/Ryuchen/ImageBed/blob/sponsor/SPONSOR.md"><img src="https://raw.githubusercontent.com/Ryuchen/ImageBed/c3381ac748cacf0b5601e001a5f2dc1e94762ce4/wechat.jpg" width="160" alt="微信支付"></a><br>微信支付</td>
<td align="center"><a href="https://github.com/Ryuchen/ImageBed/blob/sponsor/SPONSOR.md"><img src="https://raw.githubusercontent.com/Ryuchen/ImageBed/c3381ac748cacf0b5601e001a5f2dc1e94762ce4/alipay.jpg" width="160" alt="支付宝"></a><br>支付宝</td>
</tr>
</table>

[Apache License 2.0](LICENSE) · © 2026 Ryuchen
