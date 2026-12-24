# Architecture

FireWatch is a research desk, not a trading floor: one FastAPI backend, a primary native macOS app, a browser workbench, and a classic client on demand — one repo, one design system, one CI gate.

## Topology

| Piece | What it is | Talks to |
| --- | --- | --- |
| `apps/api` | FastAPI backend (Python 3.13, uvicorn) — market data, research index, tracking & warehouse stores, agent/skills library, model settings | provider endpoints; SQLite stores; research-index bundle |
| `apps/web` | Vite workbench (vanilla ES modules) — the browser research UI | `/api/*` and `/health` proxied to apps/api (dev) or served straight by apps/api (prod build) |
| `apps/flutter` | classic Flutter client (on-demand, manual CI) — web, macOS, Windows, Linux | the API via the `FIREWATCH_URL` dart-define |
| `apps/macos` | primary native SwiftUI macOS 14+ app — market, research, notes, paper, backtest, evolution and settings workspaces; no WebView; self-contained Release bundle embeds Python + backend | `/api/*` and native URLSession WebSockets; loopback API via `FIREWATCH_URL` or its embedded `BackendLauncher` |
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

Five backend modules form the dependency-guarded foundation. `scripts/dependency_guard.py` runs in CI and enforces: no import cycles (including function-level), tier-0 purity (a tier-0 module may import only stdlib, httpx, and the other tier-0 modules), a module docstring everywhere, and no test imports in production. Discovery is recursive (`rglob`) so future subpackages are checked using dotted module names and package-relative imports; `vendor/`, `.venv`, caches, hidden directories and `test_*.py` are excluded.

| Module | Role |
| --- | --- |
| `firewatch_sources` | provider endpoint/URL construction — the fan-in hub (44 importers) |
| `firewatch_breaker` | per-host circuit breaker; threshold/cooldown read through `firewatch_config` |
| `firewatch_config` | single source of truth for environment reads — typed call-time readers for every `FIREWATCH_*` / `OPENAI_*` variable |
| `firewatch_http` | canonical outbound client factory (`http_client` / `research_client`), shared local-origin patterns, bounded JSON body reader |
| `firewatch_retry` | canonical retry policy (`with_retry` / `with_retry_sync`): attempts, backoff modes, `retry_on` tuple-or-predicate, breaker integration |

Pure JSON HTTP routes declare Pydantic `response_model` contracts: core typed models in `firewatch_schemas.py` inherit `FireWatchResponseModel` (`extra="allow"`, polymorphic fields `Any`), workspace-docs use `WorkspaceDocsListResponse`/`WorkspaceDocResponse`, and remaining dict-returning routes declare `dict[str, Any]` pass-through so keys and JSON value types are never stripped or coerced. Only non-JSON/static/websocket routes plus `/health` (and the conditional `/classic` Flutter `Mount`) stay unannotated, pinned by `test_response_model_coverage.py` and `test_api_contract.py`. SQLite access off the event loop uses `SharedConnection` (`firewatch_sqlite.py`) on `TrackingStore.db` and threadpool-unloaded route handlers (see Storage section). Account ownership context resolves through `account_context(request, account, feature)` returning an immutable `AccountContext` that delegates to `local_client` (legacy `tracker`/`service`/`account_runs` remain as deprecated shims). Table-level SQL ownership is pinned by `apps/api/test_table_ownership.py`: every table's DDL has one owner module, cross-module DML/DDL and non-allowlisted cross-table SELECTs are forbidden (callers use owner-module SQL helpers, e.g. `firewatch_paper_plans` for `paper_strategies`/`paper_strategy_plans`), with a small SHA-256-pinned allowlist for legacy multi-table read JOINs. `./scripts/local_gate.sh` runs the CI `gate` legs locally when GitHub Actions quota is unavailable.

Everything above tier-0 imports down, never up; the domain modules (data, catalog, chat, paper family, …) compose the foundation. `firewatch_performance` is a stdlib-only derived read model: it decorates portfolio API responses with period, benchmark and closed-trade analytics without changing archived results, replay hashes or database schemas. `firewatch_factors` owns shared technical indicators, 27-factor snapshots and declarative strategy templates (breakout, EMA cross, RSI reversion, BOLL reversion); portfolio replay and paper planning use the same definitions, while the default breakout result shape stays byte-compatible.

## Provider adapter architecture & multi-asset observatory

Market data sources sit behind a uniform adapter layer in `apps/api/firewatch_adapters/`:

- **Ports** (`ports.py`): `MarketDataAdapter` declares `asset_classes` and `capabilities` (`quotes`, `bars`, `board_rank`, `asset_list`, `limit_pool`). Adapters map private provider symbols (`nf_IF0`, `secid`, `BTCUSDT`, `GC=F`) to canonical `AssetRef.symbol` and return normalized dicts; unmapped symbols are omitted so remaining items fall through to the next adapter.
- **Runtime governance** (`runtime.py`): every adapter HTTP call goes through `ProviderRuntime`, which enforces **host-scoped circuit breakers** (`breaker_key_for_url` — a broken host never skips healthy sibling hosts), dual provider + host `RateGate` token buckets with cooldown penalties on `blocked`/429 responses, bounded `asyncio.timeout` windows and protocol retries. Aggregate per-provider breakers still record failure/success counts for health display without blocking other hosts.
- **Facade** (`facade.py` `MarketDataFacade`): per-asset-class chains (e.g. stock quotes `tencent → sina → eastmoney → yahoo`, crypto `binance → coingecko → yahoo`, commodity `tencent → sina_futures → yahoo`, boards `tencent → eastmoney → local_compute`, pools `eastmoney → local_compute`) merge partial quote results **per symbol** in batches of ≤50, skip slow/failing adapters, and cache board/pool snapshots briefly with stale fallback. It returns `DatasetEnvelope` (`source`, `sources`, `partial` (true only when requested items are still missing), `stale`, `degraded`, `missing`, `as_of`). `local_compute` fallback computes board equal-weight moves and exact exchange limit-up/down prices from live fallback quotes and a seed ETF list, so board and pool datasets remain non-empty even when an upstream pool endpoint returns `rc:102`.
- **Eastmoney mirrors**: `clist` calls carry `ut` and fail over across `push2` / `31.push2` / `push2delay` numbered mirror hosts (each with its own host breaker) when WAF RST blocks one host.

Multi-asset canonical namespaces (`firewatch_assets.py`): stocks and A-share ETFs keep existing symbols (`sh600519`, `sh510300`); domestic futures `FUT:IF0` / `FUT:AU2702` (price change vs **previous settlement** `prev_settle`), international futures `FUT:HF_GC`, crypto `CRYPTO:BTC` (`quote_currency` `USDT` or `USD` per source) and commodity benchmarks `CMDTY:GOLD` (`unit_label` explicit price unit; linkage legs distinguish direct commodity-linked ETFs from sector-theme ETFs). Non-stock assets are observatory-only (no real orders).

Routes (all `response_model` covered):
- `GET /api/market/observatory/overview?market=CN` (true full A-share breadth with limit-up/down counts, 5 buckets, median pct, turnover and all 31 industries + top concepts via facade chain; non-CN markets return `breadth: null` with explicit `warnings`).
- `POST /api/market/observatory/watchlist-enrich` (multi-asset quote enrichment + stock industry membership + `asset_classes` map).
- `GET /api/market/observatory/board-members?board=` (board constituent drill-down quotes via facade).
- `GET /api/market/assets/quotes` (`POST`), `GET /api/market/assets/list`, `GET /api/market/assets/bars`, `GET /api/market/assets/detail` (ETF categories, futures main/contracts/international, crypto with Binance/Yahoo/CoinGecko `sources_comparison`, commodities with three-market `linkage` international benchmark vs domestic main futures vs related ETF).
- `GET /api/market/company-intel/{block}?symbol=` (`reports` research reports with ratings/EPS/target prices and safe links, `dividends` plans/record/ex-dates/progress, `business` business composition with `report_dates` switch and `income_ratio_pct`/`gross_margin_pct` in percent units). Blocks are independently requested, cached (180s) and cached-fallback (`stale`) so one failing block never blocks the others.
- `GET /api/market/series` supports `period=line5` (5-day minute lines via Tencent `day/query` with daily volume reset); both `line` and `line5` rows carry `avg_price` computed from cumulative turnover/volume. CNInfo `orgId` validation accepts alphanumeric ids (e.g. `gssh0600519`), fixing previously empty announcement/financial-report lists for many issuers.

## Provider resilience

- **Chains**: capability/market → ordered provider chains; `FIREWATCH_PRIORITY_<PROVIDER>` reorders a chain at runtime (ascending — lower values are tried first, default 0).
- **Breakers**: per-host circuit breaker (`apps/api/firewatch_breaker.py`) — threshold and cooldown via env; an open circuit skips the host without polluting the ledger.
- **Retries**: protocol-level retries go through `firewatch_retry`; job-schedule and warehouse loops stay ad-hoc by design (DB lease, round deferral).
- **Rate gates**: per-provider token buckets plus cooldowns after throttling.
- **baostock**: zero-dependency TCP channel (`public-api.baostock.com:10030`) for CN bars — 21-byte header, crc32, zlib, anonymous login.
- **WAF workarounds**: browser-like user agents where plain HTTP clients get 429/RST (yahoo), `web.ifzq.gtimg.cn` for daily candles, qfq→raw degradation, empty-window negative caching.

## Web workbench structure

`apps/web` — vanilla ES modules, no framework (`src` has ~98 `.js` files):

- **Shell & templates**: `index.html` is a ~203-line shell (~17KB built, ~4.5KB gzip) holding startup skeleton/inline boot styles, sidebar frame, an empty `<main id="main">` with `.workspace-toolbar` + `#storage-alert`, and the entry script. `template-mount.js` synchronously mounts per-workspace HTML strings from `src/template-*.js` into `#main` and global dialogs into `#workspace-shell` before bootstrap runs; global dialogs are also idempotently available to `entry.js` before its bindings so the login gate never touches missing nodes.
- **Entry & composition**: `entry.js` handles session/identity login and guest entry, then dynamic-imports `main.js` (3-line shell delegating to `bootstrap.js`). `bootstrap.js` creates the domain workspace factories via `workspace-registry.js` and binds navigation, shell events and lazy loaders; `navigation.js` plus focused modules (`research-conversation.js`, `research-run.js`, `research-scope.js`, `market-feed.js`, `pool-view.js`, `shell-events.js`, `account-management.js`, `workspace-state.js`) replace the former ~2280-line `main.js`.
- **Lazy workspaces**: `mind`, `portfolio` (backtest), `portfolio-optimization`, `evolution` and `data-sources` factories load via dynamic `import()` on first navigation. `ensureLazyView` caches in-flight and resolved promises (never rejected ones), so concurrent calls deduplicate and a failure shows a Chinese retry banner whose retry reloads cleanly; `three` (`scene.js`) stays lazily mounted via `scene`/`sceneLoad` setters. `providerLabel` static imports point directly to `data-sources-view-model.js` so `data-sources` splits cleanly.
- **State & boundary layer**: `state.js` plus `market-state.js` / `research-state.js` / `paper-state.js` / `mind-state.js`, pinned by `state-boundary.test.js`; `dom.js` and `format.js` remain leaf primitives (`dom-boundary.test.js` / `format-boundary.test.js`); DI contracts pinned by `workspace-boundary.test.js` and boot/lazy contracts by `boot.test.js` / `lazy-workspaces.test.js` / `entry-boot.test.js`.
- **Tests**: 35 files under `apps/web/test` (node --test + happy-dom wire tests + fast-check property tests).
- **Presentation**: `page-frame.css` and `select.css` unify the Linear/Vercel-style restrained shell and enhanced native `<select>` (`base-select`) triggers/pickers; `liquid-glass.css` and `startup.css` plus critical inline startup CSS provide materials and pre-bundle skeletons. MiSans loads asynchronously, and startup failures retain structure with a retry action.
- **Workspace sync**: `workspace-sync.js` syncs the workbench snapshot (`web-workbench`, `account=default`) and chart annotations (`web-annot-<utf8 hex>`) to `/api/workspace-docs`; `localStorage` is an instant local cache, startup pulls the backend document once (applying it when no local edits are unpushed, or migrating non-empty local state up once when the backend document is missing), and local `persist()` schedules debounced (400ms) serial pushes guarded by a `syncEpoch` token. Network failures are silent and never clear local state.

## Flutter client structure

The Flutter clients share `apps/flutter/lib` across Web, macOS, Windows and Linux.

- `market/symbols.dart` normalizes provider symbols. `market/feed.dart` decodes tick frames and keeps per-desk quote history. The socket owner takes a subscription snapshot before applying a frame. If the frame also changes the sector catalog, the next subscription uses the updated catalog.
- `market/charts.dart` paints incoming data without interpolation between samples. Hover and tap state stays in `market_snapshot.dart`.
- `design/glass_surface.dart` bounds blur to navigation surfaces. High contrast uses a solid fill.

- `main.dart` — orchestrator + `updateState` mutator; `decomposition_test.dart` pins a 900-LOC budget ratchet so the god-widget cannot silently re-grow.
- Workspace part-files: `research_workspace.dart` (`_ResearchContent`), `money_workspace.dart` (`_LedgerContent` + `_MoneyContent`), `account_workspace.dart` (`_Workspace` + `_AccountContent` + dialogs).
- `accounts.dart` (book model), `report_library.dart`, `classic_controls.dart`, `table_sort.dart`.

## Native macOS structure

`apps/macos` contains both a Swift Package (`swift test`) and an Xcode app project. `AppModel` coordinates session/identity, selected market/account, quote and research WebSockets, backend bootstrap and account-scoped local research history; it owns seven domain stores (`MarketStore`, `PaperStore`, `BacktestStore`, `ResearchDataStore`, `SettingsStore`, `TrackingStore`, `EvolutionStore`) injected via `.environmentObject` in `FireWatchApp`. Store and session methods perform networking through `APIClient` (`requestCodable` decodes typed `Codable` DTOs in `DTOs.swift` with flexible numeric helpers) — SwiftUI view files make **zero direct `api.request` calls** and focus on layout, binding and pure display formatting. Each store takes an `apiProvider` closure reading `AppModel`'s current `APIClient`, so replacing `api` after embedded-backend switch or client-id change automatically reroutes store requests.

`DesignTokens.swift` maps the shared 4px, radius and semantic color vocabulary to native views, `FWIcon` renders Lucide vectors, and `FWDropdown` (`FWDropdown.swift`) reproduces the Web `base-select` trigger and picker panel. Larger card/detail surfaces are factored into subview files such as `StockDetailPanels.swift`, `EvolutionPanels.swift` and `PaperStrategyPanels.swift`.

Backend bootstrap (`AppModel.bootstrapBackend`) prefers an explicit `FIREWATCH_URL`, then probes a healthy API on `127.0.0.1:8765` **only in Debug builds** (`AppModel.shouldProbeLoopbackDevBackend`), and otherwise launches the bundled `BackendLauncher` (embedded `PythonRuntime` + `backend` from `Contents/Resources`) on a free loopback port. Self-contained Release packages therefore always start their own embedded backend against `~/Library/Application Support/FireWatch/data/` instead of randomly borrowing a dev database on 8765.

`FWDataTable.swift` provides the shared native data table matching the Web table system (1px border + 8px radius panel surface, inset 12px semibold header with 0.24 tracking and double-triangle three-state sort, 13px data rows with 8×12 padding and 1px dividers, full-cell-width frames, row hover, horizontal scrolling when minimum widths exceed container, empty and skeleton states). Data tables across market pool, data sources, portfolio optimization, stock detail, paper trading, strategy, backtest and tracking views use it; card/KPI grids remain cards. `AccountSettingsView` manages multiple brokerage accounts per user: list and switch accounts, create new brokerage accounts, edit name/broker and independent `buy_bps`/`sell_bps` and integer-cent `minimum` fees through `/api/identity/accounts` endpoints with real error feedback, and sidebar account labels show `broker · name`.

Guest native client IDs are lowercase UUID v4 strings (`X-FireWatch-Client`) and become `user:<id>` after login (normalized lowercase on every `updateClientID` call including logout). `WorkspaceSyncCoordinator` (`WorkspaceSync.swift`) syncs guest local `watchlist` (`account=default`), `native-research-history`, `native-mind-notes` and `native-annot-<hex>` chart annotations with `/api/workspace-docs` (`UserDefaults` remains the immediate local cache; revision 0 uploads non-empty local values once, uploads are debounced with token guards and one retry). Registered brokerage-account watchlists still use the identity watch API. All order-related controls are explicitly simulated and cannot place real broker orders.

## Storage, schema migrations & lifecycle

Default data root is `FIREWATCH_DATA_DIR` (call-time reader in `firewatch_config.py`), falling back to `<repo>/data`. Explicit per-file env overrides take precedence; `:memory:` keeps ephemeral test mode.

| Path | Contents | Tracking |
| --- | --- | --- |
| `data/tracking.sqlite3` | accounts, watchlists, simulated fills, evolution, identity | gitignored; `FIREWATCH_TRACKING_DB` (`:memory:` for tests) |
| `data/market.sqlite3` | warehouse bars (own independent schema) | gitignored; `FIREWATCH_MARKET_DB`, default next to tracking DB |
| `data/model-settings.json` | LLM settings | gitignored; `FIREWATCH_MODEL_CONFIG` |
| `research-index/reports.json` | publication metadata bundle | committed; cron-refreshed |

- **Migrations**: `firewatch_migrations.py` applies ordered `Migration(version, name, apply)` steps inside `BEGIN IMMEDIATE` transactions with rollback on failure. It records `schema_migrations` and syncs `PRAGMA user_version`. Stores still create the baseline schema idempotently (`CREATE TABLE IF NOT EXISTS`); `server.py` lifespan records that baseline as version 1 after store construction and applies any newer versions. Self-contained `BackendLauncher` passes explicit DB/config paths under `~/Library/Application Support/FireWatch/data`.
- **Shared connection & non-blocking routes**: all stores share `TrackingStore.db`, a `SharedConnection` (`firewatch_sqlite.py`) over one physical `sqlite3` connection (`check_same_thread=False`, 30s busy timeout) guarded by a single `threading.RLock` with strictly symmetric acquire/release pairs — each statement acquires/releases per call and materializes rows into a `_BufferedCursor`, and `with db:` blocks hold the reentrant lock across the lexical block (`__exit__` releases in `finally` after commit/rollback). Locks are never held based on `in_transaction` state across calls, and production `with db:` blocks contain no `await`, so locks cannot leak into thread-pool workers. Pure sync HTTP handlers run as threadpool `def` routes (except internally awaited or coroutine-contract handlers, which keep `async def` and delegate their body to `run_in_threadpool`), and routes starting with `await body_for(...)` run their remaining DB tail via `run_in_threadpool` (`nonlocal` bindings preserved for reassigned parameters). `/health` stays `async def` so it never queues behind worker threads; `test_sqlite_nonblocking.py` pins event-loop isolation, transaction stress and migration lock non-leakage.
- **Workspace document sync API**: `firewatch_workspace_docs.py` is the sole owner of table `workspace_documents(owner, account, doc_key, value, revision, updated_at, PK(owner, account, doc_key))` and serves `GET /api/workspace-docs`, `GET/PUT/DELETE /api/workspace-docs/{doc_key}` (`value` required on PUT, JSON `null` allowed, 1.5 MB UTF-8 cap → 413, key regex `^[A-Za-z0-9_.:-]{1,160}$` → 422, upsert increments `revision` atomically inside `with db:`, missing GET returns `value=None, revision=0`). Logged-in callers resolve to owner `"user:<id>"` (if `X-FireWatch-Client` is present and differs from `user:<id>` it returns 409; registered brokerage `account` checked via `identity.owned`). Guests require a local Origin and send `X-FireWatch-Client: local-workspace` or a UUID v4 (normalized to lowercase), resolving to `"guest:<client>"`; requests targeting a registered `account` without login return 401.
- **Supervisor & health**: `firewatch_supervisor.py` runs 8 background `daemon` loops (`market`, `tracking-worker`, `station`, `paper-strategies`, `catalog-sync`, `market-regional`, `feed-bus`, `warehouse-sync`) and optional `report-index` as a `oneshot`. Unexpected daemon exits restart with exponential backoff (0.5s→30s); the consecutive-failure counter resets after 60s of stable running and trips `failed` after 5 retries. Cancellation always propagates and `stop()` runs before `warehouse.close()`/`store.close()`. `/health` always returns HTTP 200 with legacy fields (`subscribers`, `provider_errors`, `interval_seconds`), `ok` set to supervisor daemon health, and a `background` task-status array. On shutdown `app.state.identity` is cleared so stale callers never touch a closed SQLite connection.

## CI & release pipeline

- `ci.yml` — Backend (ruff, dependency guard, unittest, compileall), Web (CSS lint, DESIGN.md lint, npm test, build), Native macOS (`swift test`, Release self-contained packaging via `scripts/package_macos_embedded.sh`, embedded backend smoke test via `scripts/smoke_macos_embedded.sh`), aggregated by `gate`.
- `ci.yml` triggers: every pull request, every push to `develop`/`main`, manual dispatch.
- Branch protection on `develop` + `main`: `gate` required, MRs only, 0 approving reviews, `enforce_admins` on.
- `flutter-ci.yml` — classic Flutter (pub get, gen-l10n, analyze, dart scan, test, build web + macOS) and Windows/Linux release archives; **manual `workflow_dispatch` only**, outside `gate`. Locally `./dev.sh test` still exercises Flutter tests.
- `research-index.yml` — cron collector (02:17 / 14:17 UTC).
- `codeql.yml` — weekly static analysis (python, javascript-typescript).
- Dependabot — weekly Actions / pip / npm update PRs, targeting `develop`.

Local packaging: `./dev.sh package-native` builds `apps/macos/build/embedded/Build/Products/Release/FireWatch.app` (override with `FIREWATCH_BUILD_CONFIGURATION=Debug`), ad-hoc signed with App Sandbox disabled so the bundled Python can spawn. `scripts/smoke_macos_embedded.sh` verifies its signature and boots its embedded backend against a temporary data dir. Developer ID signing and notarization are separate future steps for public distribution.

Flow: `feature/*` → MR (gate) → `develop` → integration + packaging tests → MR (gate) → `main`. See [adr/0001](adr/0001-branch-workflow-and-release-gates.md), [adr/0003](adr/0003-ci-gate-single-required-check.md) and [adr/0005](adr/0005-native-desktop-and-embedded-release.md).

## Governance maps

`docs/governance/` holds the living maps of the codebase: [MAPS.md](governance/MAPS.md) (architecture, dependency graph, state ownership, duplication inventory, tech-solution inventory, spec deviations), [TASKS.md](governance/TASKS.md) (the scored task pool), [PROGRESS.md](governance/PROGRESS.md) (batch log + acceptance tracking).
