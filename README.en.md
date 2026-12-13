<div align="center">

<p>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/firewatch-dark.svg">
    <img src="docs/brand/firewatch-light.svg" alt="FireWatch · 吹哨人" width="360">
  </picture>
</p>

<h1>Track a stock from the first report to the closing review</h1>

<p>Follow six markets, keep the evidence behind each decision and review simulated trades.</p>

<p>
  <a href="https://github.com/Ryuchen/FireWatch/actions/workflows/ci.yml?query=branch%3Adevelop"><img src="https://img.shields.io/github/actions/workflow/status/Ryuchen/FireWatch/ci.yml?branch=develop&amp;style=for-the-badge&amp;label=CI" alt="CI"></a>
  <a href="#platforms"><img src="https://img.shields.io/badge/Flutter-Web%20%C2%B7%20macOS%20%C2%B7%20Windows%20%C2%B7%20Linux-153d64?style=for-the-badge" alt="Flutter platforms"></a>
  <a href="#platforms"><img src="https://img.shields.io/badge/Markets-6-0062c7?style=for-the-badge" alt="Six markets"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-Apache%202.0-153d64?style=for-the-badge" alt="License"></a>
  <a href="https://github.com/Ryuchen/FireWatch/stargazers"><img src="https://img.shields.io/github/stars/Ryuchen/FireWatch?label=Stars&amp;color=e3b341&amp;style=for-the-badge" alt="Stars"></a>
  <a href="https://github.com/Ryuchen/ImageBed/blob/sponsor/SPONSOR.md"><img src="https://img.shields.io/badge/Sponsor-%E2%99%A5-d45c80?style=for-the-badge" alt="Sponsor"></a>
</p>

<strong><a href="README.md">简体中文</a> · <a href="#quick-start">Quick start</a> · <a href="#platforms">Platforms</a> · <a href="#architecture">Architecture</a> · <a href="#verification">Verification</a></strong>

<img src="docs/images/workbench-light.png" width="920" alt="FireWatch market dashboard with a sample watchlist">

</div>

## Quick start

Install Python 3.13, Node.js 22 and Bash. From a checkout of `develop`, run these commands at the repository root.

```bash
./dev.sh build
./dev.sh backend
```

Open [the workbench](http://127.0.0.1:8765/) and choose the local workspace. Check [API health](http://127.0.0.1:8765/health) if the page does not load. Press Ctrl+C to stop the server.

### Follow the evidence

1. Open institutional reports in the research workspace and search for `AQR`. No model key is required.
2. Check the original publication date and source. The [research index](research-index/) contains metadata and links. Its collection date can differ from publication.
3. Cite the report in a research note. Write down what would change your view, then revisit the note alongside the closing price and simulated fills.

Trading is simulated. Check the timestamp, market, currency and adjustment basis before comparing prices. A stale quote can still appear in the snapshot without extending the price trace.

## Platforms

Start the API first. The Flutter client defaults to `http://127.0.0.1:8765`. For a separate server, pass `--dart-define=FIREWATCH_URL=https://your-server.example` to Flutter. Use Flutter 3.50.1.

| Target | Command | Environment |
| --- | --- | --- |
| Vite Web | `./dev.sh web` | Run from the repository root in another terminal |
| Flutter Web | `./dev.sh classic-web` | Chrome |
| macOS | `./dev.sh classic` | Xcode |
| Windows x64 | `flutter run -d windows` | From `apps/flutter` with Visual Studio Desktop development with C++ |
| Linux x64 | `flutter run -d linux` | From `apps/flutter` with Clang, CMake, Ninja, pkg-config and GTK 3 headers |

## Architecture

| Layer | Responsibility |
| --- | --- |
| [API](apps/api/) | Provider selection, research metadata, account isolation and SQLite storage |
| [Web](apps/web/) | Vite workbench and local development proxy |
| [Flutter](apps/flutter/lib/) | Desktop and browser views, connections and navigation |
| [Market](apps/flutter/lib/market/) | Exchange symbol normalization, tick decoding, subscription filtering and chart painters |

The trace retains up to 180 fresh observations per symbol. Expand the quote in the research drawer and hover or tap to inspect an actual sample. Hover over or tap one of the last 48 daily candles to inspect that day's OHLC values. The chart keeps source and adjustment labels next to the data.

Keep `data/tracking.sqlite3`, `data/market.sqlite3`, model settings and secrets private. Pass [configuration](.env.example) through the process environment. For temporary tracking data, start the API with `FIREWATCH_TRACKING_DB=:memory: ./dev.sh backend`. This leaves browser storage intact.

<p align="center">
  <img src="docs/images/flutter-market.png" width="920" alt="Select an index on the right, then hover over the main chart to inspect individual samples. The dashboard uses synthetic data.">
  <br><sub>Select an index on the right, then hover over the main chart to inspect individual samples. The dashboard uses synthetic data.</sub>
</p>

## Verification

Run `./dev.sh test` locally. In `apps/flutter`, run `flutter analyze` and `flutter test`. The [required gate](.github/workflows/ci.yml) checks the API, Web and Flutter jobs, including Windows and Linux builds. Open feature PRs against `develop`. See [architecture](docs/architecture.md), [contributing](CONTRIBUTING.md) and [security](SECURITY.md).

[Actions](https://github.com/Ryuchen/FireWatch/actions/workflows/ci.yml) retains review artifacts for seven days. Extract the outer archive and run `shasum -a 256 -c SHA256SUMS` or `sha256sum -c SHA256SUMS` in the extracted folder. Keep the desktop bundle together. macOS builds are ad-hoc signed and have no Apple notarization.

## Development and support

I develop FireWatch with **Orca** in my **Nexus-OPC** workflow, with help from **Codex**, **Antigravity** and **DeepSeek**. [Report an issue](https://github.com/Ryuchen/FireWatch/issues) or [support development](https://github.com/Ryuchen/ImageBed/blob/sponsor/SPONSOR.md).

<table align="center">
<tr>
<td align="center"><a href="https://github.com/Ryuchen/ImageBed/blob/sponsor/SPONSOR.md"><img src="https://raw.githubusercontent.com/Ryuchen/ImageBed/c3381ac748cacf0b5601e001a5f2dc1e94762ce4/wechat.jpg" width="160" alt="WeChat Pay"></a><br>WeChat Pay</td>
<td align="center"><a href="https://github.com/Ryuchen/ImageBed/blob/sponsor/SPONSOR.md"><img src="https://raw.githubusercontent.com/Ryuchen/ImageBed/c3381ac748cacf0b5601e001a5f2dc1e94762ce4/alipay.jpg" width="160" alt="Alipay"></a><br>Alipay</td>
</tr>
</table>

[Apache License 2.0](LICENSE) · © 2026 Ryuchen
