# Architecture

FireWatch is a research desk, not a trading floor: four apps share one repo, one design system, and one CI gate.

## Topology

| Piece | What it is | Talks to |
| --- | --- | --- |
| `apps/api` | FastAPI backend (Python 3.13, uvicorn) — market data, research index, tracking & warehouse stores, agent/skills library, model settings | provider endpoints; SQLite stores; research-index bundle |
| `apps/web` | Vite workbench (vanilla ES modules) — the desktop research UI | `/api/*` and `/health` proxied to apps/api (dev) or served straight by apps/api (prod build) |
| `apps/flutter` | classic Flutter client — desktop web + macOS | the API via the `FIREWATCH_URL` dart-define |
| `apps/macos` | native SwiftUI macOS 14+ app — market, research, notes, paper, backtest and settings workspaces; no WebView | `/api/*` and native URLSession WebSockets; loopback API via `FIREWATCH_URL` |
| `research-index/` | `reports.json` — bibliographic metadata of institutional publications (AQR, Oaktree, Amundi, GIC, HKMA, BIS, …); never report bodies | refreshed by `scripts/sync_research_index.py` on a cron workflow |
| `scripts/` | repo tools: CSS usage lint, Dart usage scan, dependency guard, research-index collector — all `__file__`-relative | repo tree |

## Request flow

```
Browser ──> Vite dev server (apps/web) ──proxy──> FastAPI (apps/api, 127.0.0.1:8765)
   │                                                    │
   └── prod: FastAPI serves apps/web/dist + /assets     ├── provider chains (tencent, yahoo, sina,
                                                         │     csindex, nasdaq, hkex, baostock)
                                                         ├── research index (local bundle + raw URL)
                                                         └── stores: data/tracking.sqlite3,
                                                              market warehouse, model settings
```

Every market number carries its symbol, market, trading day, timestamp, currency, adjustment convention, and source URL — the evidence model is the product's spine.

## Foundation modules (tier-0)

Five backend modules form the dependency-guarded foundation. `scripts/dependency_guard.py` runs in CI and enforces: no import cycles (including function-level), tier-0 purity (a tier-0 module may import only stdlib, httpx, and the other tier-0 modules), a module docstring everywhere, and no test imports in production.

| Module | Role |
| --- | --- |
| `firewatch_sources` | provider endpoint/URL construction — the fan-in hub (44 importers) |
| `firewatch_breaker` | per-host circuit breaker; threshold/cooldown read through `firewatch_config` |
| `firewatch_config` | single source of truth for environment reads — typed call-time readers for every `FIREWATCH_*` / `OPENAI_*` variable |
| `firewatch_http` | canonical outbound client factory (`http_client` / `research_client`), shared local-origin patterns, bounded JSON body reader |
| `firewatch_retry` | canonical retry policy (`with_retry` / `with_retry_sync`): attempts, backoff modes, `retry_on` tuple-or-predicate, breaker integration |

Everything above tier-0 imports down, never up; the domain modules (data, catalog, chat, paper family, …) compose the foundation. `firewatch_performance` is a stdlib-only derived read model: it decorates portfolio API responses with period, benchmark and closed-trade analytics without changing archived results, replay hashes or database schemas. `firewatch_factors` owns shared technical indicators, 27-factor snapshots and declarative strategy templates (breakout, EMA cross, RSI reversion, BOLL reversion); portfolio replay and paper planning use the same definitions, while the default breakout result shape stays byte-compatible.

## Provider resilience

- **Chains**: capability/market → ordered provider chains; `FIREWATCH_PRIORITY_<PROVIDER>` reorders a chain at runtime (ascending — lower values are tried first, default 0).
- **Breakers**: per-host circuit breaker (`apps/api/firewatch_breaker.py`) — threshold and cooldown via env; an open circuit skips the host without polluting the ledger.
- **Retries**: protocol-level retries go through `firewatch_retry`; job-schedule and warehouse loops stay ad-hoc by design (DB lease, round deferral).
- **Rate gates**: per-provider token buckets plus cooldowns after throttling.
- **baostock**: zero-dependency TCP channel (`public-api.baostock.com:10030`) for CN bars — 21-byte header, crc32, zlib, anonymous login.
- **WAF workarounds**: browser-like user agents where plain HTTP clients get 429/RST (yahoo), `web.ifzq.gtimg.cn` for daily candles, qfq→raw degradation, empty-window negative caching.

## Web workbench structure

`apps/web/src` — 60 ES modules, no framework:

- **State layer**: `state.js` (base constants + ticker/market helpers) plus the four workspace state modules `market-state.js` / `research-state.js` / `paper-state.js` / `mind-state.js`; import directions are pinned by `state-boundary.test.js`.
- **Leaf primitives**: `dom.js` (`$`/`el`/`icon`/`button`/`option`/`empty`), `format.js` (`money`/`clamp`), `quote-format.js` (pure quote→display transforms) — each pinned by a boundary test (export surface, leaf purity, no-redefinition rule).
- **Workspace modules**: 16 top-level factories (`market-workspace`, `paper`, `portfolio-backtest`, `paper-strategy`, `station-brief`, `research-space`, `market-catalog`, `agent-workbench`, `mind-map`, `candidate-screen`, `data-sources`, `tracking`, `model-settings`, `account-reference`, …) instantiated by the `main.js` orchestrator (~2121 LOC); their dependency-injection contracts are pinned by `workspace-boundary.test.js`.
- **Tests**: 24 files under `apps/web/test` (node --test + happy-dom wire tests + fast-check property tests).
- **Presentation**: `liquid-glass.css` unifies Apple-style translucent panels, inset data surfaces, floating chrome, controls, errors and empty states; `startup.css` plus critical inline startup CSS render the workspace skeleton before the full bundle. MiSans loads asynchronously, and startup failures retain structure with a retry action.

## Flutter client structure

The Flutter clients share `apps/flutter/lib` across Web, macOS, Windows and Linux.

- `market/symbols.dart` normalizes provider symbols. `market/feed.dart` decodes tick frames and keeps per-desk quote history. The socket owner takes a subscription snapshot before applying a frame. If the frame also changes the sector catalog, the next subscription uses the updated catalog.
- `market/charts.dart` paints incoming data without interpolation between samples. Hover and tap state stays in `market_snapshot.dart`.
- `design/glass_surface.dart` bounds blur to navigation surfaces. High contrast uses a solid fill.

- `main.dart` — orchestrator + `updateState` mutator; `decomposition_test.dart` pins a 900-LOC budget ratchet so the god-widget cannot silently re-grow.
- Workspace part-files: `research_workspace.dart` (`_ResearchContent`), `money_workspace.dart` (`_LedgerContent` + `_MoneyContent`), `account_workspace.dart` (`_Workspace` + `_AccountContent` + dialogs).
- `accounts.dart` (book model), `report_library.dart`, `classic_controls.dart`, `table_sort.dart`.

## Native macOS structure

`apps/macos` contains both a Swift Package (`swift test`) and an Xcode app project. `AppModel` owns the selected market/account, native quote and research WebSockets, local watchlists and account-scoped research history; `APIClient` is the single HTTP boundary and normalizes actionable Chinese errors. SwiftUI views call the same FastAPI provider, research, paper, replay and risk contracts as the Web workbench rather than reimplementing financial rules. `DesignTokens.swift` maps the shared 4px, radius and semantic color vocabulary to native `.regularMaterial`, SF Symbols and `Charts`.

Native research history and mind notes are stored per account in `UserDefaults`; private local databases and model credentials stay in the backend's gitignored locations. Local watchlists persist across app restarts, while registered accounts use the identity API and a `user:<id>` client header. All order-related controls are explicitly simulated and cannot place real broker orders.

## Storage

| Path | Contents | Tracking |
| --- | --- | --- |
| `data/tracking.sqlite3` | accounts, watchlists, simulated fills | gitignored; `FIREWATCH_TRACKING_DB` (`:memory:` for tests) |
| `data/market.sqlite3` | warehouse bars | gitignored; `FIREWATCH_MARKET_DB` |
| `data/model-settings.json` | LLM settings | gitignored; `FIREWATCH_MODEL_CONFIG` |
| `research-index/reports.json` | publication metadata bundle | committed; cron-refreshed |

## CI & release pipeline

- `ci.yml` — Backend (ruff, dependency guard, unittest, compileall), Web (CSS lint, DESIGN.md lint, npm test, build), Flutter (pub get, gen-l10n, analyze, dart scan, test, build web + macos), Native macOS (`swift test`, `xcodebuild` without signing), aggregated by `gate`.
- Triggers: every pull request, every push to `develop`/`main`, manual dispatch.
- Branch protection on `develop` + `main`: `gate` required, MRs only, 0 approving reviews, `enforce_admins` on.
- `research-index.yml` — cron collector (02:17 / 14:17 UTC).
- `codeql.yml` — weekly static analysis (python, javascript-typescript).
- Dependabot — weekly Actions / pip / npm update PRs, targeting `develop`.

Flow: `feature/*` → MR (gate) → `develop` → integration + packaging tests → MR (gate) → `main`. See [adr/0001](adr/0001-branch-workflow-and-release-gates.md) and [adr/0003](adr/0003-ci-gate-single-required-check.md).

## Governance maps

`docs/governance/` holds the living maps of the codebase: [MAPS.md](governance/MAPS.md) (architecture, dependency graph, state ownership, duplication inventory, tech-solution inventory, spec deviations), [TASKS.md](governance/TASKS.md) (the scored task pool), [PROGRESS.md](governance/PROGRESS.md) (batch log + acceptance tracking).
