<div align="center">

<p>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/firewatch-dark.svg">
    <img src="docs/brand/firewatch-light.svg" alt="FireWatch · 吹哨人" width="360">
  </picture>
</p>

<h1>从盘前计划到盘后复盘的证券研究工作台</h1>

<p>为什么把一只股票加入自选？当时看了哪份研报？收盘后，哪些判断还成立？<br>
吹哨人把六个市场的行情、研究资料和模拟成交放在一起，方便你回看每次判断的依据。</p>

<p>
  <a href="https://github.com/Ryuchen/FireWatch/actions/workflows/ci.yml?query=branch%3Adevelop"><img src="https://img.shields.io/github/actions/workflow/status/Ryuchen/FireWatch/ci.yml?branch=develop&amp;style=for-the-badge&amp;label=CI" alt="develop 分支 CI 状态"></a>
  <a href="#运行入口"><img src="https://img.shields.io/badge/Flutter-Web%20%C2%B7%20macOS%20%C2%B7%20Windows%20%C2%B7%20Linux-153d64?style=for-the-badge" alt="Web、macOS、Windows 和 Linux"></a>
  <a href="#研究流程"><img src="https://img.shields.io/badge/Markets-6-0062c7?style=for-the-badge" alt="六个市场"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-Apache%202.0-153d64?style=for-the-badge" alt="Apache 2.0"></a>
  <a href="https://github.com/Ryuchen/FireWatch/stargazers"><img src="https://img.shields.io/github/stars/Ryuchen/FireWatch?label=Stars&amp;color=e3b341&amp;style=for-the-badge" alt="GitHub Stars"></a>
  <a href="https://github.com/Ryuchen/ImageBed/blob/sponsor/SPONSOR.md"><img src="https://img.shields.io/badge/Sponsor-%E2%99%A5-d45c80?style=for-the-badge" alt="赞助 Ryuchen"></a>
</p>

<p><strong>
  <a href="README.en.md">English</a> ·
  <a href="#跨平台客户端">跨平台客户端</a> ·
  <a href="#快速开始">快速开始</a> ·
  <a href="#研究流程">研究流程</a> ·
  <a href="#运行入口">开发</a> ·
  <a href="CONTRIBUTING.md">贡献指南</a>
</strong></p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/workbench-dark.png">
  <img src="docs/images/workbench-light.png" alt="吹哨人市场观测台，展示示例自选、行情快照和最近研究" width="920">
</picture>

<sub>市场观测台 · 示例自选与历史行情快照</sub>

</div>

## 快速开始

准备 Python 3.13、Node.js 22 和 Bash。在仓库根目录运行以下两条命令。脚本会安装依赖、构建 Web 工作台，再由本地 API 提供页面。

```bash
./dev.sh build
./dev.sh backend
```

打开 [127.0.0.1:8765](http://127.0.0.1:8765/)。首次体验可以选择「进入原本机工作区」。按 `Ctrl+C` 停止服务。

### 找到并引用第一份研报

1. 打开「研究空间」→「机构研报」，输入 `AQR` 后按回车。检索索引无需模型密钥。
2. 选一条结果，核对机构、标题和日期。标有「收录」的日期表示进入索引的时间，引用时请到原文确认发布日期。
3. 打开原始链接阅读正文，回到列表点「引用」。输入框里会出现研报标题和引用标记。试着记下一个待核对的问题，例如“这项研究覆盖了哪些市场和年份？”

[研究索引](research-index/)保存书目信息和原始链接。正文的访问权限与使用条款由出版机构决定。

## 研究流程

工作台覆盖 A 股、美股、港股、日本、韩国和新加坡市场。跨市场比较前，先确认当地交易日、时区和行情更新时间。

| 你想核对什么 | 从哪里开始 | 操作 |
| --- | --- | --- |
| 今天哪些标的值得跟踪？ | 市场观测台 → 股票池 | 查看自选与板块表现，按条件筛选候选标的。 |
| 当初为什么选它？ | 选股脑图、研究空间 | 整理筛选思路，引用研报，在研究助手中记录支持和反对这项判断的证据。 |
| 收盘后，盘前判断还成立吗？ | 计划与复盘 | 对照盘前观察计划和已收盘日线。比较历史价格时使用相同的复权口径。 |
| 换一套规则会怎样？ | 策略回测、模拟盘 | 选择放量突破、EMA 趋势交叉、RSI 或 BOLL 均值回归，比较 27 项指标因子与绩效，导出离线 HTML 报告，再核对模拟持仓与成交。 |

每个账户都有独立的跟踪记录和模拟账本。**吹哨人不会向券商发送真实订单。** 模拟成交受数据和撮合假设影响，无法保证实盘成交价格或收益。

## 运行入口

| 用途 | 在仓库根目录执行 | 说明 |
| --- | --- | --- |
| 启动 [API](apps/api/) | `./dev.sh backend` | 同时提供已构建的 Web 页面和[健康检查](http://127.0.0.1:8765/health)。 |
| 开发 [Web 工作台](apps/web/) | `./dev.sh web` | 保持 API 运行，在另一个终端启动 Vite。修改前端后页面自动更新。 |
| 运行[原生 macOS 工作台](apps/macos/) | `./dev.sh native` 或 `open apps/macos/FireWatch.xcodeproj` | 主力桌面端 SwiftUI 原生 App，需 macOS 14+ 与 Xcode；开发模式优先连接 `127.0.0.1:8765` 的 API。`./dev.sh test-native` 运行模型测试。 |
| 打包自包含原生 App | `./dev.sh package-native && ./scripts/smoke_macos_embedded.sh` | 默认构建 Release 包（内嵌 Python 3.13 运行时与后端），产物在 `apps/macos/build/embedded/Build/Products/Release/FireWatch.app`；双击即自动拉起内嵌后端，数据存于 `~/Library/Application Support/FireWatch/data/`。 |
| 运行[经典客户端](apps/flutter/) | `./dev.sh classic` 或 `./dev.sh classic-web` | 分别使用 macOS 和 Chrome，需启动 API 并准备 Flutter 3.50.1。 |
| 同源预览 Flutter | `./dev.sh build-classic-web` | 构建后启动或重启 API，访问 [Flutter 市场观察台](http://127.0.0.1:8765/classic/)。 |
| 本地验证 | `./dev.sh test` | 运行后端单元测试、Web 测试与构建、Flutter 本地分析与测试及原生 Swift 测试。默认 PR 门禁见 [CI](.github/workflows/ci.yml)。 |

### 配置与排障

- **A 股数据检查**。运行 `apps/api/.venv/bin/python scripts/check_cn_data.py` 检查行情、日线、财报及本地缓存。参阅[数据来源与授权接口](docs/market-data.md)。
- **页面能打开，行情为空**。先确认 `/health` 返回 `"ok": true`，再核对查询日期和数据源。若修改 `FIREWATCH_PORT`，启动 API 和 Vite 的两个终端需使用同一个值。
- **临时体验**。用 `FIREWATCH_TRACKING_DB=:memory: ./dev.sh backend` 启动，进程退出后临时跟踪记录随之清除。浏览器中保存的站点数据会保留。
- **本地数据**。默认跟踪库为 `data/tracking.sqlite3`，行情库为 `data/market.sqlite3`。配置项见[环境变量模板](.env.example)，需由启动进程传入，脚本不会自动读取 `.env`。请勿上传数据库、模型配置或密钥。

## 跨平台客户端

[Flutter 客户端](apps/flutter/)共用行情、研究和模拟账户页面。[Vite 工作台](apps/web/)单独构建。两者都连接 [FastAPI 服务](apps/api/)，客户端压缩包不包含后端。请先运行 `./dev.sh backend`，或在构建时用 `--dart-define=FIREWATCH_URL=https://your-server.example` 指向已有服务。

| 平台 | 在仓库根目录执行 | 运行条件 |
| --- | --- | --- |
| Web | `./dev.sh classic-web` | Chrome 与运行中的 API |
| macOS | `./dev.sh classic` | Xcode |
| Windows x64 | `cd apps/flutter` 后运行 `flutter run -d windows` | Visual Studio 的 C++ 桌面开发工具，启用开发者模式 |
| Linux x64 | `cd apps/flutter` 后运行 `flutter run -d linux` | Clang、CMake、Ninja、pkg-config、GTK 3 开发包 |

### 行情如何进入图表

[行情模块](apps/flutter/lib/market/)统一处理交易所代码、订阅范围和报价。过期数据仍可查看，但不会追加到价格曲线。每个标的最多保留 180 个有效价格点。在研究空间展开行情后，悬停或点击曲线即可查看对应的原始采样值。日 K 图最多显示最近 48 根，悬停或点击查看对应日期的开高低收。核对数据时请一起查看来源、时间和复权口径。

<p align="center">
  <img src="docs/images/flutter-market.png" width="920" alt="Flutter 市场观测台 · 点击右侧指数切换主图，悬停查看采样价格。图中为模拟数据。">
  <br><sub>Flutter 市场观测台 · 点击右侧指数切换主图，悬停查看采样价格。图中为模拟数据。</sub>
</p>

### 验证构建

[GitHub Actions](https://github.com/Ryuchen/FireWatch/actions/workflows/ci.yml) 为每个 PR 运行后端、Web 与原生 macOS（含 Release 自包含内嵌包与冒烟测试）并聚合为 `gate`。经典 Flutter 与 Windows/Linux 打包移到手动触发的 [flutter-ci.yml](.github/workflows/flutter-ci.yml)，在 Actions 页面手动运行后产物保留 7 天。下载并解开 Actions 外层压缩包，在包含 `SHA256SUMS` 的目录执行 `shasum -a 256 -c SHA256SUMS` 或 `sha256sum -c SHA256SUMS`。Windows 可在 Git Bash 执行后一条命令。桌面包请完整解压。本地自包含原生包使用 ad-hoc 临时签名（关闭 App Sandbox 以便运行内嵌 Python），未经 Apple 公证，适合本机使用。

## 开发与贡献

从 `develop` 建立 `feature/*` 分支，提交 PR 到 `develop`。通过集成和打包验证后，再由 `develop` 向 `main` 发起发布 PR。根目录下的 [scripts/](scripts/) 和研究索引供定时任务和后端按固定路径访问。

[架构说明](docs/architecture.md) · [量化开源生态调研](docs/quant-open-source-research.md) · [指标、因子与策略口径](docs/indicators-factors-strategies.md) · [仓库布局](docs/adr/0004-apps-monorepo-layout.md) · [分支与发布](docs/adr/0001-branch-workflow-and-release-gates.md) · [原生桌面与自包含打包](docs/adr/0005-native-desktop-and-embedded-release.md) · [研究助手](apps/api/Agent.md) · [安全报告](SECURITY.md)

[Apple Liquid Glass 设计规范](DESIGN.md) · [图标](docs/brand/firewatch-mark.svg) · [浅色背景字标](docs/brand/firewatch-light.svg) · [深色背景字标](docs/brand/firewatch-dark.svg) · [MiSans 字体许可](apps/web/public/assets/fonts/misans/MiSans-LICENSE.pdf)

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
