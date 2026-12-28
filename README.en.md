<div align="center">

<p>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/firewatch-dark.svg">
    <img src="docs/brand/firewatch-light.svg" alt="FireWatch · 吹哨人" width="228">
  </picture>
</p>

<h1>Track a stock from the first report to the closing review</h1>

<p>Follow six markets, keep the evidence behind each decision and review simulated trades.</p>

<p>
  <a href="https://github.com/Ryuchen/FireWatch/actions/workflows/ci.yml?query=branch%3Adevelop"><img src="https://img.shields.io/github/actions/workflow/status/Ryuchen/FireWatch/ci.yml?branch=develop&amp;style=for-the-badge&amp;label=CI" alt="CI"></a>
  <a href="#platforms"><img src="https://img.shields.io/badge/Platforms-macOS-122E5C?style=for-the-badge" alt="macOS"></a>
  <a href="#platforms"><img src="https://img.shields.io/badge/Markets-6-0062c7?style=for-the-badge" alt="Six markets"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-Apache%202.0-122E5C?style=for-the-badge" alt="License"></a>
  <a href="https://github.com/Ryuchen/FireWatch/stargazers"><img src="https://img.shields.io/github/stars/Ryuchen/FireWatch?label=Stars&amp;color=e3b341&amp;style=for-the-badge" alt="Stars"></a>
  <a href="https://github.com/Ryuchen/ImageBed/blob/sponsor/SPONSOR.md"><img src="https://img.shields.io/badge/Sponsor-%E2%99%A5-d45c80?style=for-the-badge" alt="Sponsor"></a>
</p>

<strong><a href="README.md">简体中文</a> · <a href="#quick-start">Quick start</a> · <a href="#platforms">Platforms</a> · <a href="#architecture">Architecture</a> · <a href="#verification">Verification</a></strong>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/workbench-dark.png">
  <img src="docs/images/workbench-light.png" alt="FireWatch market breadth and watchlist with illustrative quotes" width="920">
</picture>

<sub>Market dashboard · Sample instruments and prices</sub>

</div>

## Appearance

The blue whistle identifies FireWatch. Research labels and intraday prices use blue, leaving red and green for signed market changes. Missing data appears as an em dash. Choose light, dark or system appearance in Settings. See the [design guide](DESIGN.md) and [app icon](docs/brand/firewatch-mark.svg).

## Quick start

Use macOS 14 or later and Xcode with Swift 6.2 or later. Run `./dev.sh native` from the repository root to build and launch the app. Open the local workspace or sign in to a local account.

Run `./dev.sh package-native` to build **v0.5.0(a)** and create `apps/macos/build/native/FireWatch-v0.5.0(a)-macOS.zip`. Before upgrading, quit the previous app and back up the entire `~/Library/Application Support/FireWatch/data/` directory. Restoring an older app after the tracking database upgrades to schema 2 requires the matching backup. See [upgrade instructions](docs/swift-migration.md) and [live test settings](docs/decision-loop-verification.md#复跑方式).

### Follow the evidence

1. Open the research assistant and send `/研报 AQR` to search the institutional report index. No model key is required.
2. Check the original publication date and source. The [research index](research-index/) contains metadata and links. Its collection date can differ from publication.
3. Select a source in the reply and save it to a decision draft. Record your hypothesis, counterevidence or gaps, and a date for review. You can publish a decision to wait without placing a simulated trade.
4. Open **Today** to check due dates, A-share closing conditions and data gaps. A change of view creates a new version. You can associate simulated fills and imported statement entries with that version. They stay in separate ledgers.
5. In **Review**, compare the recorded plan and outcomes, then cite the lesson in a new draft. For a quantitative test, link a saved backtest and register a later evaluation window. See the [workflow and verification notes](docs/decision-loop-verification.md).

Trading is simulated. Check the timestamp, market, currency and adjustment basis before comparing prices. A stale quote can still appear in the snapshot without extending the price trace.

## Platforms

FireWatch runs on macOS. Close the previous version before opening a new build.

## Architecture

The [native app](apps/macos/) uses SwiftUI, AppKit and SQLite. Back up the complete `~/Library/Application Support/FireWatch/data/` directory with the app closed. Keep this folder private. Opening a supported older workspace creates a tracking database backup before upgrading it to version 2. Earlier builds cannot open the upgraded database.

## Verification

Run `./dev.sh test` for Swift tests or `./scripts/local_gate.sh` for tests, report collector checks and a signed Release build. See [architecture](docs/architecture.md), [contributing](CONTRIBUTING.md) and [security](SECURITY.md).

## Development and support

I develop FireWatch with **Orca** in my **Nexus-OPC** workflow, with help from **Codex**, **Antigravity** and **DeepSeek**. [Report an issue](https://github.com/Ryuchen/FireWatch/issues) or [support development](https://github.com/Ryuchen/ImageBed/blob/sponsor/SPONSOR.md).

<table align="center">
<tr>
<td align="center"><a href="https://github.com/Ryuchen/ImageBed/blob/sponsor/SPONSOR.md"><img src="https://raw.githubusercontent.com/Ryuchen/ImageBed/c3381ac748cacf0b5601e001a5f2dc1e94762ce4/wechat.jpg" width="160" alt="WeChat Pay"></a><br>WeChat Pay</td>
<td align="center"><a href="https://github.com/Ryuchen/ImageBed/blob/sponsor/SPONSOR.md"><img src="https://raw.githubusercontent.com/Ryuchen/ImageBed/c3381ac748cacf0b5601e001a5f2dc1e94762ce4/alipay.jpg" width="160" alt="Alipay"></a><br>Alipay</td>
</tr>
</table>

[Apache License 2.0](LICENSE) · © 2026 Ryuchen
