# Changelog

All notable changes to this project are documented here.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [v0.5.0(a)] - 2026-12-28

### Added

- Record a versioned investment decision, check closing conditions and budgets, reconcile simulated fills and imported transactions, then carry reviewed evidence into the next draft.
- Register a forward test with frozen strategy inputs and replay the result offline. Keep retrospective experiments separate.
- Package the native macOS app and a versioned ZIP with a signed, isolated workspace check.

### Changed

- Run the workbench in SwiftUI and AppKit with local SQLite workspaces. The native build replaces the embedded service and separate web and Flutter clients.
- Back up the whole workspace before first launch. The tracking database upgrades to schema 2. See [upgrade and recovery](docs/swift-migration.md).

### Fixed

- Reject incomplete model responses, schedule forecasts on trading days, and protect closing bars against stale quotes, cached requests and late backfills.

## Earlier development after 0.2.0

The following entries record intermediate work. See the release notes above for the current platform and migration path.

### Removed

- Retired the classic client, its standalone builds and preview route. FireWatch now ships the native macOS and Web workbenches backed by the same API.

### Added

- `apps/` monorepo layout: `apps/api` (FastAPI backend), `apps/web` (Vite workbench), `apps/flutter` (classic client).
- Enterprise governance: README, CONTRIBUTING, CODEOWNERS, SECURITY.md, issue/PR templates, dependabot, CodeQL, `.editorconfig`, `.gitattributes`, `.env.example`.
- Ruff lint baseline (`E`, `F`, `W` at line-length 140) wired into the backend CI job and `requirements-dev.txt`.
- `docs/architecture.md` and four ADRs (branch workflow, design tokens, CI gate, repo layout).
- `firewatch_config` — single source of truth for environment reads: typed call-time readers, defaults, and docs for every `FIREWATCH_*` / `OPENAI_*` variable.
- `firewatch_http` — canonical outbound HTTP client factory (`http_client` / `research_client`), shared local-origin/host patterns (`LOCAL_ORIGIN` / `LOCAL_HOST`), and a bounded JSON body reader (`body_for`) with per-endpoint labels.
- Dependency guard (`scripts/dependency_guard.py`): AST checks for import cycles (including function-level imports), tier-0 foundation purity, module docstrings, and no test imports in production — wired into the backend CI job.
- `firewatch_strategy_risk.budget_fit_lots` — canonical largest-affordable-lot loop (budget with a fee callback); the portfolio backtest and paper-strategy execution buy-sizing loops now share one implementation.
- `firewatch_retry` — canonical retry policy (`with_retry` / `with_retry_sync`): attempts, fixed/linear/exponential backoff, tuple-or-predicate `retry_on`, breaker integration, injectable sleep; the five ad-hoc attempt loops now share one implementation.
- `apps/web/src/dom.js` — canonical DOM-primitive module (`$`, `el`, `icon`, `button`, `option`, `empty`): the single authority for element creation and lookup in the workbench; `dom-boundary.test.js` pins its export surface, leaf purity, and the no-duplicate rule.
- `apps/web/src/format.js` — canonical numeric-display module (`money` CNY formatter, `clamp`): the single authority for currency formatting and numeric clamping in the workbench; `format-boundary.test.js` pins its export surface, leaf purity, and the no-redefinition rule.
- `apps/web/src/quote-format.js` — canonical pure quote→display module (`priceText`, `changeText`, `changeSign`, `quoteTime`): the single authority for quote rendering, extracted from the `main.js` orchestrator (G006 stage 2); `quote-format.test.js` pins its leaf purity and behavior.
- `apps/web/test/workspace-boundary.test.js` — pins the export surface and dep-injection contract of the 16 top-level workspace-module factories `main.js` instantiates, and enforces that none of them re-accept the `dom.js` primitives (`el`/`button`/`option`) as deps (G006 stage 3+).
- `apps/web/test/workspace-pure.test.js` + `apps/web/test/account-reference.test.js` — behavior tests for the workspace modules' only business-logic-adjacent pure functions (trackingStatus, market classification) and the smallest factory (createAccountReference), driven against happy-dom fixture DOM (G012).
- `apps/web/test/brief-signal.test.js` — behavior tests for the market-condition signal engine `conditionSignal`: all six branches (session match, same-day quote, data sufficiency, staleness window, hit computation, outcome label) pinned across the volume/upper/lower condition codes (G013).
- `apps/flutter/test/decomposition_test.dart` — ratchet for the G007 `_Desk` decomposition: `main.dart` stays under the 900-LOC orchestrator budget and the three workspace part-files (research / money / account) stay wired; re-growing the god-widget trips the test (G007).
- `apps/api/test_firewatch_workbench_context.py` + `apps/api/test_firewatch_fundamentals.py` — contract tests for the research-request page-snapshot validator and the point-in-time fundamentals/contracts evidence parsers: 55 tests pinning every ValueError branch, cutoff gate, and report-formatting rule of the two previously zero-coverage evidence modules (G015).
- `apps/api/test_firewatch_paper_engine.py` — branch-level contract pins for the simulated-trading engine's pure computation core: weighted-average cost basis, the realized-P&L identity guard, valuation guards, IOC book parsing, and the execution-expiry canon (39 tests; previously only indirectly covered) (G016).
- `firewatch_performance` + `portfolio-performance.js` — deterministic period, benchmark and closed-trade analytics for full and walk-forward backtests; metric cards, native SVG equity/drawdown charts, monthly returns, drawdown episodes, and self-contained offline HTML export. Derived responses preserve archived BLOBs and replay hashes; `docs/quant-open-source-research.md` records the 16-project ecosystem review, metric formulas, and the P1–P3 roadmap (G017).
- `firewatch_factors` — shared stdlib technical indicators and 27-factor snapshots across trend, momentum, volatility and volume; declarative EMA cross, RSI reversion and BOLL reversion templates join the existing breakout strategy. Versioned parameters feed backtests, walk-forward, sensitivity, offline reports and paper planning; default breakout outputs and replay hashes remain unchanged. Strategy-editor parameters, result factor tables and `docs/indicators-factors-strategies.md` complete the workflow (G021).
- Apple Liquid Glass design system — Apple Blue, translucent navigation/panels/floating chrome, clear inset data surfaces, soft shadows, 4px spacing through 48px and unified control/error/empty states. `liquid-glass.css` applies Gestalt hierarchy across business components; `startup.css` + critical inline startup CSS render a responsive skeleton before the bundle, async MiSans, structured startup errors and retry. Flutter mirrors the primary color and 8px control radius; DESIGN.md and drift tests stay synchronized (G022).

### Changed

- Restructured `backend/`, `workbench/`, `frontend/` into `apps/api`, `apps/web`, `apps/flutter`; `research-index/` and `scripts/` stay at the repo root. Git rename detection preserves file history.
- Path constants updated in one pass (server, research index, drift test, lint scripts, CI working directories, dev.sh); `.gitignore` generalized (`node_modules/`, `.hypothesis/`, `.ruff_cache/`).
- `dev.sh`: the web workbench target is `web`; the ambiguous `frontend` alias is gone (`classic`/`classic-web` run the Flutter client).
- All environment reads go through `firewatch_config` (server, breaker, models, chat, data provider priorities); no module reads `os.getenv` directly anymore.
- All production HTTP clients are built through `firewatch_http`; direct `httpx.AsyncClient(...)` construction is gone. The report-index bundle client now honors `FIREWATCH_RESEARCH_PROXY` and no longer reads system proxy env vars (converged with the other research-side clients).
- Local-origin/host regex patterns consolidated from 5 copies to 2 constants; `body_for` requires an explicit feature label, so 415/413/422 errors on account and paper endpoints now name the right operation instead of 跟踪设置.
- Execution-expiry unified: `paper_strategy.expired` now delegates to `paper_orders.deadline` — one rule, one owner; strategy simulation and account controls agree by construction.
- Retry loops unified: the five ad-hoc attempt/retry sites (data provider requests, catalog refresh, chat `_get` + `regional_data`, baostock fetch) now go through `firewatch_retry`; the `chat._get_with_retry` duplicate is deleted. Job-schedule and warehouse loops stay ad-hoc by design (DB lease, round deferral).
- Workbench DOM primitives canonicalized: 24 modules that each re-defined the one-line `$ = id => document.getElementById(id)` now import from `dom.js` (main.js 2176→2142 LOC). Two semantically-distinct variants are kept and documented (`paper-account-controls.js` prefixed lookup; `paper-orders.js` nested button factory).
- Workbench numeric-display primitives canonicalized: the CNY `money` formatter (re-defined verbatim in 3 trading modules) and the `clamp` helper (re-defined in 2 chart modules) now import from `format.js`. Three semantically-distinct variants are kept and documented (`paper.js` plain-decimal money; `station-brief.js` cents→string money; `mind-camera.js` single-arg clamp). The 7 per-module `request()` fetch helpers are inventoried (D-api) and left unmerged — their bespoke parts dominate a thin shared core.
- Workbench quote rendering canonicalized (G006 stage 2): the four pure quote→display transforms (`priceText`/`changeText`/`changeSign`/`quoteTime`) move from `main.js`-only definitions to the `quote-format.js` leaf; `market-catalog.js` imports them directly instead of receiving them as `main.js` DI parameters (main.js 2141→2121 LOC).
- Workbench DI layer de-shallowed (G006 stage 3): 14 workspace modules now import the `dom.js` primitives (`el`/`button`/`option`) directly instead of receiving them from the `main.js` orchestrator; the forwarding layer in `main.js`'s `create*()` signatures is removed. main.js LOC is unchanged — this is a coupling/locality win, not a reduction.
- `market-workspace.js` exports its three internal predicates (mainland / regional / regionName) so the workbench's market-classification logic is directly testable (G012).
- Catalog API renamed `/api/universe` → `/api/catalog` (Q1, V7): the security-catalog module's router prefix now matches its name, and its 8 route handlers are renamed `universe_*` → `catalog_*`. The server's separate research-directory route moves to `/api/research-catalog` to free the prefix. All web fetch sites and tests are migrated in the same coordinated MR (monorepo — no external consumers, so no alias window). The catalog view's DOM ids `universe-*` → `catalog-*` complete the normalization at the UI layer; the distinct research-universe concept (`firewatch_universe`) is untouched.
- Flutter `_Desk` god-widget decomposed (G007, Q2-moderate): main.dart 1978→806 (−59%). The 11 money-chain methods move to `money_workspace.dart` (`_MoneyContent`), the research-chat transport + 7-method research UI block to the new `research_workspace.dart` (`_ResearchContent`), and the 14-method account/stock CRUD cluster to `account_workspace.dart` (`_AccountContent`). A thin `updateState` mutator on `_Desk` lets part-file extensions mutate state without tripping `invalid_use_of_protected_member` on `@protected setState`. The WebSocket ticks/screening transport (C4/C5) is deferred until an injectable channel exists.
- Orientation docs refreshed for the post-governance repo: `docs/architecture.md` gains a foundation-modules (tier-0) section, web-workbench and Flutter-client structure sections, the dependency guard in the CI description, and a governance-maps pointer; `README.md` picks up `dependency_guard.py`, the governance docs row, and the guard in the gate description.

### Fixed

- Two lazy-import cycles (`accounts → tracking → chat → accounts` and `models → accounts`) broken; `research_preferences` imports promoted to module level.

## [0.2.0] - 2026-12-07

Baseline of the tracked repository (workbench `firewatcher-workbench@0.2.0`):

- Research workbench: quotes, completed candles, concept boards, screening, simulated fills, research index, agent assistant (BROKE template) with skills library.
- Provider chains for A-share/US/HK/JP/KR/SG markets with per-host circuit breakers, rate gates, and WAF workarounds (tencent / yahoo / sina / csindex / nasdaq / hkex); zero-dependency baostock TCP channel for CN bars.
- Tracking & warehouse stores (SQLite), model settings, local research agent.
- Design system: DESIGN.md tokens (google design.md format) mirrored in theme.css + main.dart with a drift-guard test.
- CI pipeline: Backend/Web/Flutter jobs + `gate` aggregation on every PR and push; branch protection on develop/main; research-index cron collector.
- Test suites: 437 backend (unittest + hypothesis), 81 web (node --test + happy-dom + fast-check), 18 Flutter.
