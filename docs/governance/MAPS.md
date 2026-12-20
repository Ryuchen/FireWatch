# Governance Maps — Phase 0 Baseline

Baseline: `172466a` (develop, 2026-12-08). Method: AST import graph (Tarjan SCC over 80 modules), regex probes (httpx / sqlite / retry / env), route-surface scan, LOC inventory, structure walks. Re-run the probes after each batch; deviations and findings get dated.

## 1. Architecture Map

44 production modules, 12,961 LOC (+ 36 test files, 8,627 LOC). Domains:

### A. Wiring

| Module | LOC | Purpose |
|---|---|---|
| server.py | 371 | FastAPI app: mounts 12 domain routers; wires stores, env config, workbench dist; `/health`, `/` |

### B. Market Data — Providers & Contracts (foundation)

| Module | LOC | Purpose |
|---|---|---|
| firewatch_sources.py | 256 | Shared Tencent Finance market-data contract — **fan-in 44, most-imported module, zero deps** |
| firewatch_data.py | 707 | Multi-provider adapters: capability registry, rate gates, fallback chains (`FIREWATCH_PRIORITY_*` ascending) |
| firewatch_breaker.py | 126 | Per-provider circuit breakers (threshold 3 / cooldown 300 s, env-tunable) |
| firewatch_baostock.py | — | Dependency-free CN bars client (raw TCP wire protocol, anonymous login) |
| firewatch_regional.py | 173 | JP/KR/SG reference directories + daily bars |
| firewatch_edgar.py | — | US disclosures straight from EDGAR |
| firewatch_hkex.py | — | HK disclosure feed (HKEXnews title search) |
| firewatch_feed.py | — | Tencent HK/NY live feed + cross-source sanity check |
| firewatch_indices.py | — | Index constituent lists |
| firewatch_catalog.py | 807 | Security master + board membership; sqlite + in-memory TTL candidate cache; owns the `/api/catalog` routes (V7 resolved, batch 012) |
| firewatch_company.py | 365 | Eastmoney company research data, market-specific field mappings |

### C. Market Read Models

| Module | LOC | Purpose |
|---|---|---|
| firewatch_market.py | 567 | Read-only quotes, chart series, issuer disclosures (fan-out 11) |
| firewatch_financial_series.py | — | CN quarterly numeric fundamentals |
| firewatch_fundamentals.py | — | Point-in-time financial/contract evidence from research datasets |
| firewatch_analytics.py | — | Deterministic read-only A-share indicators (stdlib only) |

### D. History & Warehouse

| Module | LOC | Purpose |
|---|---|---|
| firewatch_warehouse.py | 357 | Local bar warehouse: history that survives source outages + coverage/feed health (sqlite) |
| firewatch_station_history.py | 259 | SQLite history + exchange-calendar clock for market observation reports |

### E. Research Workflows

| Module | LOC | Purpose |
|---|---|---|
| firewatch_screening.py | 458 | Screening workflow + offline evidence adapter |
| firewatch_plan.py | 80 | Explicit screening options shared by live/imported/recurring research |
| firewatch_pool.py | — | Limit-up/limit-down pools (session candidate lists) |
| firewatch_universe.py | 134 | Small transparent research universes (pure library — no router) |
| firewatch_research_index.py | — | Read-only report discovery (`/api/research-index*`) |
| firewatch_skills.py | — | Reusable research workflows on deterministic evidence |
| firewatch_skill_library.py | — | Instruction-only public Agent Skills library |
| firewatch_agent.py | — | Product Agent instructions + structured config (BROKE template `backend/Agent.md` → now `apps/api/Agent.md`) |
| firewatch_chat.py | 666 | Research chat engine: WebSocket session orchestration (fan-out 15) |
| firewatch_models.py | — | Local model preferences + streaming provider adapters |
| firewatch_chan_context.py | — | Browser-generated Chan structure validation/summarization |
| firewatch_workbench_context.py | — | Bounded page snapshots attached to research requests |

### F. Paper Trading & Portfolio

| Module | LOC | Purpose |
|---|---|---|
| firewatch_paper.py | 586 | Account-scoped cash + fills ledger |
| firewatch_paper_controls.py | — | Account-wide strategy controls alongside order journal |
| firewatch_paper_liquidity.py | — | IOC matching against one observed Tencent top-of-book quote |
| firewatch_paper_orders.py | — | Account-scoped strategy order history |
| firewatch_paper_strategy.py | 983 | Forward simulation from frozen portfolio strategies |
| firewatch_strategy_definitions.py | — | Published, immutable strategy versions |
| firewatch_strategy_performance.py | — | Execution-receipts reconciliation + position marking |
| firewatch_strategy_risk.py | — | Opening-buy sizing vs cash budget + CNY exposure |
| firewatch_portfolio.py | 1081 | Deterministic account-scoped A-share portfolio comparisons (**largest module**) |
| firewatch_backtest.py | — | Condition checks against the local warehouse |
| firewatch_factors.py | — | Shared technical indicators, 27-factor snapshots and declarative EMA/RSI/BOLL strategy templates; default breakout output stays compatible |
| firewatch_performance.py | — | Stdlib-only derived period, benchmark and closed-trade analytics; API-only decoration preserves archived results and replay hashes |
| firewatch_sensitivity.py | — | Single-factor experiments on frozen replays |
| firewatch_tracking.py | 387 | Persistent account-scoped follow-up runs of saved pools |
| firewatch_station.py | 417 | Dated market briefs with paper valuation + navigable evidence |

### G. Identity

| Module | LOC | Purpose |
|---|---|---|
| firewatch_accounts.py | 331 | Local users, revocable browser sessions, user-owned brokerage accounts |

## 2. Dependency Graph

- **Zero import cycles** — CI-enforced by `scripts/dependency_guard.py` (G009, batch 002). The guard walks function-level imports too; the earlier top-level-only Tarjan view missed lazy imports. It found two real cycles — `accounts → tracking → chat → accounts` and `models → accounts` — broken by moving `body_for` / `LOCAL_ORIGIN` / `LOCAL_HOST` into `firewatch_http` and promoting chat/models' lazy `research_preferences` imports to module level.
- Fan-in hubs (foundation): sources 44 · data 16 · breaker 13 · server 13 (tests) · tracking 12 · station_history 11 · accounts 9 · chat 9 · paper 9 · universe 8 · plan 8 · market 8 · warehouse 8 · regional 7 · portfolio 7.
- Fan-out hubs (orchestrators): server 24 · chat 15 · market 11 · paper_strategy 10 · portfolio 9.
- Direction: wiring (server) → domains → foundation. **Tier-0 foundation** (guard-enforced purity): `firewatch_sources`, `firewatch_breaker`, `firewatch_config`, `firewatch_http`, `firewatch_retry` — internal imports stay inside the tier (`firewatch_retry` → `firewatch_breaker`). Foundation stays low fan-out (sources 0 deps, breaker 0, data 4). Tests import domains + server; hermetic via MockTransport / `_silent_baostock` stubs.
- Frontend orchestration: web `main.js` imports 32 modules; flutter `main.dart` (806) orchestrates three workspace part-files (research / money / account) after the G007 `_Desk` decomposition.

## 3. State Ownership Map

Backend persistence:

| Store | Owner | Location |
|---|---|---|
| tracking sqlite | firewatch_tracking | `FIREWATCH_TRACKING_DB` → `data/tracking.sqlite3` (`:memory:` in tests) |
| warehouse sqlite | firewatch_warehouse | `FIREWATCH_MARKET_DB` → `data/market.sqlite3` |
| station history sqlite | firewatch_station_history | own DB + exchange-calendar clock |
| catalog sqlite + TTL cache | firewatch_catalog | own DB; in-memory `candidate_cache` (monotonic TTL) |
| model settings JSON | firewatch_models | `FIREWATCH_MODEL_CONFIG` → `data/model-settings.json` |
| breaker states / rate gates | firewatch_breaker / firewatch_data | process memory |
| research bundle | research-index (root) | `reports.json` — cron-synced metadata only, read-only at runtime, raw-URL remote fallback |
| external authorities | Tencent / Eastmoney / baostock / EDGAR / HKEX / sina | network; LLM providers OpenAI-compatible |

Web (`apps/web/src`): `dom.js` (leaf DOM primitives — `$`/el/icon/button/option/empty; G006 stage 1); `format.js` (leaf numeric-display primitives — `money`/`clamp`; D-format); `quote-format.js` (leaf pure quote→display transforms — `priceText`/`changeText`/`changeSign`/`quoteTime`; G006 stage 2); `portfolio-performance.js` (derived-report rendering + offline HTML, G017); `state.js` (173) shared domain helpers; `market-state.js` (64), `research-state.js` (146), `paper-state.js` (159), `mind-state.js` (188) per-workspace; `main.js` (2121) orchestrator.

Flutter (`apps/flutter/lib`): `main.dart` (806) orchestrator + `updateState` mutator; workspace part-files `account_workspace` (1239: `_Workspace` UI + `_AccountContent` CRUD + dialogs), `money_workspace` (1210: `_LedgerContent` + `_MoneyContent`), `research_workspace` (531: `_ResearchContent`), plus `accounts` (447), `report_library` (292), `classic_controls` (218), `table_sort` (206). G007 moved ~1170 LOC of `_Desk` god-widget behavior into the three workspaces; `decomposition_test.dart` pins the 900-LOC budget. Config via `FIREWATCH_URL` dart-define (default loopback).

Native macOS (`apps/macos/FireWatch`): `APIClient` is the single HTTP boundary; `AppModel` owns account/market state, native WebSockets and account-scoped local research history; feature files separate market, research, paper, backtest and settings views. `DesignTokens.swift` maps shared semantic tokens to SwiftUI. No WKWebView or duplicate financial engine.

## 4. Duplication Inventory

| ID | Finding | Evidence | Disposition |
|---|---|---|---|
| D-httpx | ~~7 production `httpx.AsyncClient(...)` construction sites~~ → **0**: canonical factory `firewatch_http.http_client()` / `research_client()`; server market+research, chat, skill_library, models, research-index all migrated | G003 — done (batch 002) |
| D-retry | ~~Ad-hoc attempt/retry loops in 7 modules coexisting with the breaker~~ → **5 sites migrated**: canonical `firewatch_retry.with_retry` / `with_retry_sync` + breaker integration | data.request_with_retry, catalog.refresh, chat._get (+ deleted the `_get_with_retry` duplicate), chat.regional_data, baostock._fetch_records | G004 — done (batch 004); job-schedule / warehouse loops stay ad-hoc by design (DB lease, round deferral) — not retry-policy sites |
| D-godfile | Orchestrator concentration vs deep-module goal | main.js ~~2176~~ **2121** LOC (dom.js + quote-format.js extracted, G006 stages 1–2; stage 3 de-shallowed the `el`/`button`/`option` DI layer — coupling win, not LOC; stage 4 deferred per Q4) · main.dart ~~1978~~ **806** LOC (G007 C1–C3: research/money/account workspaces extracted, budget ratchet pinned) | G006/G007 — closed |
| D-paper | ~~fill/order/position/strategy concepts span 8 modules~~ → **audited**: single owner per concept, no parallel state, no web-layer leaks; 2 real duplicates migrated | G008 audit (batch 003): 6 clean + performance borrow-only; sizing loop → `budget_fit_lots`; expiry → `journal.deadline` delegation. Pure computation core (apply_sale/closing_value/sold_basis/cents/opposite_level/crosses_limit/matching_mode/deadline) pinned directly in batch 016 (G016) |
| D-fund | `financial_series` vs `fundamentals` vs market `/fundamentals/{symbol}` vs `company` — **different semantics** (CN quarterly numbers vs point-in-time evidence vs route surface) | docstrings | Documented; do NOT merge (semantic ≠ formal) |
| D-state | 5 web state modules | sizes above | **done** — ownership in §3; boundary tests G010 (batch 003: `state-boundary.test.js` ×7) |
| D-dom | ~~24 modules each re-defined the plain `const $ = id => document.getElementById(id)`~~ → **1 authority**: `dom.js` (leaf) exports `$`/el/icon/button/option/empty; 24 modules import it | G006 stage 1 + D-dom (batch 005); `dom-boundary.test.js` ×4 pins the export surface, leaf purity, and the no-silent-duplicate rule; `paper-account-controls.js` keeps a documented prefixed variant. G006 stage 3 (batch 008): 14 workspace modules now import `el`/`button`/`option` from `dom.js` directly instead of receiving them via `main.js` DI — the forwarding layer is gone |
| D-format | ~~`money` (CNY `Intl.NumberFormat`) re-defined verbatim ×3, `clamp` ×2~~ → **1 authority**: `format.js` (leaf) exports `money`/`clamp`; 5 modules import it | D-format (batch 006); `format-boundary.test.js` ×4 pins the export surface, leaf purity, and the no-redefinition rule; 3 semantically-distinct variants kept + documented (`paper.js` plain-decimal money, `station-brief.js` cents→string money, `mind-camera.js` single-arg clamp) |
| D-api | 7 per-module `request()` fetch helpers (agent-workbench / market-catalog / model-settings / data-sources / paper-strategy / paper / portfolio-backtest) | formally similar (shared core ~5 lines: fetch + `cache:'no-store'` + json + `!ok`→detail) but semantically distinct — per-site prefix / timeout / headers / query / 204+`error.field` / aborted-rethrow / empty-payload; the bespoke parts dominate | Documented; do NOT merge yet (semantic ≠ formal); revisit only if a stable shared core emerges |

## 5. Tech-Solution Inventory

- **Backend**: FastAPI + uvicorn; httpx (async) for all HTTP; sqlite3 stdlib for persistence; raw TCP (baostock wire protocol); canonical retry policy (`firewatch_retry` — `with_retry` / `with_retry_sync`, breaker-integrated); hypothesis ×14 property tests; unittest + MockTransport hermetic pattern; `_silent_baostock` stubs.
- **Web**: Vite + vanilla JS (no framework); `node --test`; happy-dom wire tests; fast-check ×6 property tests; `css_usage_lint.py`; Apple Liquid Glass tokens/materials + critical inline startup skeleton and async MiSans; DESIGN.md tokens (google design.md format) + drift tests ×9 (`test_design_tokens.py`).
- **Flutter**: classic Flutter; gen-l10n (en/zh arb); `dart_usage_scan.py`; 18 tests.
- **Tooling**: ruff E,F,W @140 (`apps/api/pyproject.toml`); actionlint; CI `gate` job (single required check); dependabot; CodeQL.
- **Root scripts**: `sync_research_index.py` (cron), `css_usage_lint.py`, `dart_usage_scan.py`.

## 6. Spec-Deviation List

| ID | Deviation | Disposition |
|---|---|---|
| V1 | `firewatch_chat.py` + `server.py` lack module docstrings (42/44 have them) | Fix — G001 (batch 001) |
| V2 | `firewatch_research_index.py:22` bare `APIRouter()`; prefixes declared per-route inline instead of on the router | Fix — G002 (batch 001, identical URLs) |
| V3 | Ad-hoc retries coexist with breaker; no canonical retry policy | **done** — batch 004: `firewatch_retry` canonical policy (G004) |
| V4 | Scattered httpx client construction | **done** — batch 002: `firewatch_http` factory (G003) |
| V5 | God files main.js / main.dart | **done** — G006 stages 1–3 (main.js 2176→2121, stage 4 deferred per Q4); G007 C1–C3 (main.dart 1978→806, batch 013, `decomposition_test.dart` ratchet) |
| V6 | Env reads scattered (server 7, breaker 2, models 2, chat 1) + dynamic `FIREWATCH_PRIORITY_*` | **done** — batch 002: `firewatch_config` SSOT with call-time readers (G005); `FIREWATCH_PORT`/`FIREWATCH_URL` stay dev.sh/flutter-side by design |
| V7 | catalog module owns `/api/universe` routes (module↔prefix naming mismatch) | **done** — batch 012 (Q1): prefix → `/api/catalog`, handlers `universe_*` → `catalog_*`, web fetches + tests migrated; the server's research-directory route moved to `/api/research-catalog` to free the prefix; catalog-view DOM ids `universe-*` → `catalog-*` |
| ✓ | Zero cycles (CI-guarded) · 46/46 docstrings (CI-guarded) · SHA-pinned actions · hermetic tests · token drift guard · ruff clean · dependency guard in CI | G009 done (batch 002) |
