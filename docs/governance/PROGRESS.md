# Governance Progress Log

## Mission (user m04147, 2026-12-07)

Systematic architecture entropy reduction, normalization, decoupling, and complexity governance of FireWatch — converging, through safe / incremental / verifiable refactoring, toward an ideal highly-regular, easy-to-understand, easy-to-maintain engineering system suited to massive parallel agent development.

Seven properties: ① Single Source of Truth ② Canonical Implementation ③ Deep Modules (Ousterhout) ④ High cohesion, low coupling ⑤ Locality of Change ⑥ Deletion over Accumulation ⑦ Enforceable Architecture.

Loop (every batch closes it fully): scan → find entropy/deviation → analyze real callers & dependencies → propose options → pick lowest total complexity → behavior baseline → migrate → delete replaced implementations → independent review → verify → regression guard → record.

Constraints: isolated git worktree + `feature/` branch + MR → develop + gate; independent commit per effective batch; subagent parallelism ≤2; **no** over-abstraction, pointless directory moves, readability-for-LOC trades, or formal unification of semantically distinct concepts; product decisions / major changes / breaking migrations → Pending Confirmation (TASKS.md) while other tasks continue; no per-round check-ins.

## Phase Log

- **2026-12-07** — Repo restructure (PR #11–#13): apps/ monorepo, governance files, ruff baseline, CI gate. develop `172466a`.
- **2026-12-08** — Branch cleanup: `master` + `codex/*` ×7 deleted (all fully merged, 0 unique commits).
- **2026-12-08** — Phase 0: six maps + task pool (this doc set) @ `172466a`; batch 000+001.
- **2026-12-08** — Batch 002: config SSOT + http factory + dependency guard; 2 lazy-import cycles broken; suite 437→470.
- **2026-12-08** — Batch 003: web state-boundary tests + paper-family audit/migration (PR #16); suite 470→473, web 81→88.
- **2026-12-08** — Batch 004: canonical retry policy (`firewatch_retry`); 5 ad-hoc loops migrated; suite 473→486.
- **2026-12-08** — Batch 005: `dom.js` DOM-primitive leaf + `$` canonicalization (G006 stage 1 / D-dom); main.js 2176→2142; web 88→92.
- **2026-12-08** — Batch 006: `format.js` numeric-display leaf + `money`/`clamp` canonicalization (D-format); D-api (`request` ×7) inventoried, left unmerged; web 92→96.
- **2026-12-08** — Batch 007: `quote-format.js` leaf — 4 pure quote-formatters extracted from main.js + market-catalog DI slice removed (G006 stage 2); main.js 2141→2121; web 96→101.
- **2026-12-08** — Batch 008: vestigial `el`/`button`/`option` DI removed from 14 workspace modules (G006 stage 3); coupling/locality win, main.js LOC unchanged (2121); web 101/101.
- **2026-12-08** — Batch 009: `workspace-boundary.test.js` pins the 16 top-level workspace factories' export surface + DI contracts + the no-el/button/option rule (G006 stage 3+); G011 closed (big-module audit: no split justified); G006 stage 4 assessed deferred (Q4); web 101→104.
- **2026-12-08** — Batch 010: workspace-module behavior tests (G012); `market-workspace.js` predicates exported; `workspace-pure.test.js` ×5 + `account-reference.test.js` ×4; web 104→113.
- **2026-12-08** — Batch 011: `brief-signal.js` `conditionSignal` branch tests (G013); `brief-signal.test.js` ×15; web 113→128.

## Batch Log

### Batch 000+001 — `feature/gov-000-baseline` (this MR)

- **Scan**: AST dependency graph (80 modules, zero cycles), LOC inventory (prod 12,961 / tests 8,627), env surface (11 static + 1 dynamic), httpx/sqlite/retry probes (D-httpx ×7 sites, D-retry ×7 modules), route surface (101 routes / 12 routers), web structure (78 src files, ~13.8K JS+CSS LOC, main.js 2176), flutter structure (lib 4.9K LOC, main.dart 1978).
- **Commit 1 (G000)**: `docs/governance/{MAPS,TASKS,PROGRESS}.md`.
- **Commit 2 (G001+G002)**: docstrings for `firewatch_chat.py` + `server.py`; `firewatch_research_index.py` router prefix moved to `APIRouter(prefix=...)` with identical route URLs.
- **Verify**: ruff clean, backend suite (437), route URL identity, actionlint.

### Batch 002 — `feature/gov-002-foundation` (this MR)

- **Scan**: env-read surface (11 static + 1 dynamic, all call-time patchable in tests), httpx construction sites (6 prod), local-origin/host pattern copies (5), lazy imports (chat, models), `body_for` ownership (tracking-hosted, borrowed by 6 modules).
- **Commit 1 (G005)**: `firewatch_config.py` SSOT — 12 call-time readers + defaults + docstrings; server/breaker/models/chat/data migrated; `test_firewatch_config.py` (17 tests). Suite 437→454.
- **Commit 2 (G003)**: `firewatch_http.py` canonical factory (`http_client` / `research_client`); 6 construction sites migrated; research-index bundle converged onto `research_client()` (trust_env True→False + env proxy — CHANGELOG records it); test patch targets moved to the factory module; `test_firewatch_http.py` (7 tests). Suite →461.
- **Commit 3 (G009 + cycle break)**: `scripts/dependency_guard.py` (AST, function-level imports) + `test_dependency_guard.py` (9 tests); guard found 2 lazy-import cycles → broke the `accounts→tracking` edge by moving `body_for` / `LOCAL_ORIGIN` / `LOCAL_HOST` into `firewatch_http` (origin pattern 5 copies → 2 constants; `body_for` feature label now required — fixes mislabeled 跟踪设置 errors on accounts/paper endpoints); chat/models lazy imports promoted to module level; CI step + gate summary updated. Suite →470.
- **Verify**: guard clean (46 production modules), ruff clean, 470 tests OK, actionlint.

### Batch 003 — `feature/gov-003-web-state-boundary` (this MR)

- **Scan**: paper-family audit (subagent, 8 modules / 2,393 LOC): ownership matrix per concept, 2 real duplicates (buy-sizing loop ×2 with drifted fee sources/messages; execution-expiry predicate ×2), 4 formally-similar-but-semantically-distinct pairs left unmerged (trade_fee vs fee; transfer vs wallet_transfer; opening_evidence vs trade_fields; ledger_sort vs order_page), no parallel state, no web-layer leaks; web state-module survey (5 modules, import directions, main.js 32-import contract).
- **Commit 1 (G010)**: `apps/web/test/state-boundary.test.js` ×7 — export surfaces, import directions, cross-workspace leak guards, cycle-free DFS, main.js import contract, frozen constant tables, bare-node purity. Suite 81→88.
- **Commit 2 (G008)**: `strategy_risk.budget_fit_lots` canonical sizing helper (fee callback) — portfolio + paper_strategy buy-sizing loops migrated (block messages and fee semantics stay per-call-site); `paper_strategy.expired` delegates to `journal.deadline`; `BudgetFitTests` ×3. Suite →473.
- **Verify**: ruff clean, dependency guard clean (46 modules), backend 473 OK, web 88/88 + build.

### Batch 004 — `feature/g004-retry-canon` (this MR)

- **Scan**: retry-surface audit (subagent, 125-line report): 7 modules with ad-hoc attempt loops; helper design constrained by tier-0 purity (only allowed internal import: `firewatch_breaker`); 5 migratable sites + a not-retry list (job-schedule DB-lease loops, warehouse round-deferral, rate gates, pagination, worker cadence) that stay ad-hoc by design.
- **Commit 1 (G004)**: `firewatch_retry.py` — `with_retry` / `with_retry_sync` (attempts, fixed/linear/exponential backoff, tuple-or-predicate `retry_on`, breaker integration that records on exhaustion/return but never calls `is_open`, injectable sleep, bare re-raise preserves exception identity). Migrated 5 sites: `data.request_with_retry`, `catalog.refresh` inner retry (linear, HTTPError+ValueError), `chat._get` (deleted the `_get_with_retry` duplicate), `chat.regional_data` (custom RequestError/5xx predicate), `baostock._fetch_records` (sync twin under lock). `test_firewatch_retry.py` (14 tests) + 2 `regional_data` site pins (4xx surfaces without retry; RequestError retries once). Guard TIER0 += `firewatch_retry`. Suite 473→486.
- **Verify**: ruff clean, guard clean (47 production modules, tier 0 = breaker/config/http/retry/sources), backend 486 OK, web 88/88.

### Batch 005 — `feature/gov-005-dom-canon` (this MR)

- **Scan**: main.js structure (2176 LOC, 94 top-level functions, 31 imports, single export `openLinkedView`); D-dom finding — 24 modules each re-defined the identical one-line `const $ = id => document.getElementById(id)`; two semantically-distinct variants documented and left unmerged (paper-account-controls.js prefixed `$`; paper-orders.js nested `button(label, fn, className)`); main-only helpers (uuid/wsUrl/openPanel/quote formatters) identified for later G006 stages.
- **Commit 1 (G006 stage 1)**: `apps/web/src/dom.js` — leaf DOM-primitive module exporting `$`/el/icon/button/option/empty; main.js imports them, local copies deleted (2176→2142 LOC). Web 88/88, build 340ms.
- **Commit 2 (D-dom)**: 23 satellite modules import the canonical `$` from dom.js instead of re-defining it; `dom-boundary.test.js` ×4 pins the export surface, leaf purity (no src/ imports), bare-node evaluation, and the no-silent-duplicate rule (documented-variant allowlist). Web →92/92, build 231ms.
- **Verify**: ruff clean, web 92/92 + build, CSS usage lint OK, DESIGN.md lint 0 errors; residual grep confirms `const $ = ` only in dom.js (export) + paper-account-controls.js (documented variant).

### Batch 006 — `feature/gov-006-format-canon` (this MR)

- **Scan**: cross-module duplicate-def survey of `apps/web/src` (grep for repeated `const <name> =` definitions). Byte-identical, mergeable: `money` (CNY `Intl.NumberFormat`) ×3 (order-risk / paper-strategy / portfolio-backtest), `clamp` ×2 (chart-annotations / chart-window). Semantically-distinct, left unmerged: `money` variants (paper.js plain-decimal; station-brief.js cents→string via `number()`), `clamp` variant (mind-camera.js single-arg against module scale constants), plus `percent` / `signedMoney` / `yuan` / `number` variants. New finding **D-api**: 7 per-module `request()` fetch helpers share a ~5-line core (fetch + `cache:'no-store'` + json + `!ok`→detail) but differ per site (prefix / timeout / headers / query / 204+`error.field` / aborted-rethrow / empty-payload) — bespoke parts dominate, so no shared core yet.
- **Commit 1 (D-format)**: `apps/web/src/format.js` — leaf numeric-display module exporting `money`/`clamp`; the 5 duplicate-defining modules now import it (order-risk, paper-strategy, portfolio-backtest, chart-annotations, chart-window). `format-boundary.test.js` ×4 pins the export surface, leaf purity, bare-node evaluation, and the no-redefinition rule (documented-variant allowlist with markers). Web 92→96, build 257ms.
- **Verify**: web 96/96 + build, CSS usage lint OK, DESIGN.md lint 0 errors (1 pre-existing warning/info); residual grep confirms `const money = ` / `const clamp = ` only in the 3 documented variants (paper.js / station-brief.js / mind-camera.js).

### Batch 007 — `feature/gov-007-quote-format` (this MR)

- **Scan**: G006 stage-2 candidate survey of `main.js`. The four pure quote→display transforms (`priceText`/`changeText`/`changeSign`/`quoteTime`, main.js :139–158) were defined only in the orchestrator and handed to workspace modules as DI parameters; `preferredName` is stateful (reads quotes/catalog/account) and stays. `market-catalog.js` was the only module receiving the three pure formatters via DI (plus `quotes`, still used at :184). No test constructs the workspace modules, so the extraction is pinned by a new behavior baseline rather than existing coverage.
- **Commit 1 (G006 stage 2)**: `apps/web/src/quote-format.js` — leaf module exporting the four pure transforms; main.js imports them, drops the local definitions and the `createMarketCatalog` DI args; market-catalog.js imports the three formatters directly and drops them from its parameter list. New `quote-format.test.js` pins leaf purity + the behavior of all four transforms. main.js 2141→2121 LOC; web 96→101, build 286ms.
- **Verify**: web 101/101 + build, CSS usage lint OK, DESIGN.md lint 0 errors (1 pre-existing warning/info); residual grep confirms no local `function priceText/changeText/changeSign/quoteTime` remains in main.js.

### Batch 008 — `feature/gov-008-di-canon` (this MR)

- **Scan**: G006 stage-3 survey of the `main.js`→workspace DI layer. `main.js` forwarded the `dom.js` primitives (`el`/`button`/`option`) into 14 `create*()` signatures (plus `createModelSettings`'s positional `option`), even though every receiving module already depends on the same leaf; per-module call counts matched the forwarded params exactly (e.g. paper el=71/button=14, station-brief el=79/button=3/option=3), and `empty`/`icon` are main.js-only. Stateful/callback deps (`preferredName`, `account`, `quotes`, `persist`, `renderIcons`, `openStock`) are intentional DI and stay. No test constructs the workspace modules, so the change is pinned by build + the existing 101-test suite.
- **Commit 1 (G006 stage 3)**: 14 workspace modules (account-reference, tracking, paper, mind-map, agent-workbench, portfolio-backtest, paper-strategy, data-sources, station-brief, candidate-screen, market-workspace [createMarketOverview + createStockDetail], market-catalog, research-space, model-settings) import `el`/`button`/`option` from `dom.js` directly and drop them from their `create*()` signatures; `main.js` removes the forwarded arguments from all 15 call sites. `model-settings.js`'s positional `option` first parameter becomes an import. Deletion Test: the forwarding layer is a shallow module — deleting it removes indirection without spreading complexity, because each module already depends on the same leaf. main.js LOC unchanged (2121 — signature shrink vs import growth is a wash); web 101/101, build 235ms.
- **Verify**: web 101/101 + build, CSS usage lint OK, DESIGN.md lint 0 errors; no `create*()` signature retains `el`/`button`/`option`; main.js still imports the primitives because the orchestrator calls them directly.

### Batch 009 — `feature/gov-009-contracts` (this MR)

- **Scan**: G006 stage-4 feasibility + G011 closure. The workspace-wiring extraction (create* block main.js:1679–1913) was assessed: the block has interspersed orchestrator functions (`openConversation`, `setRuntimeRoute`/`currentResearchRuntime`/`refreshResearchRuntime`), the ~30 shared deps would need a ctx object, and a handle-usage grep shows the workspace handles are referenced across the file (though inflated by `'paper'`-style view-name string literals), so main.js would only shrink ~230 LOC (2121→~1920, a wash) while coupling stays. The ≤600 target would also require extracting the shared orchestration state — a bigger restructure. G011: the batch-003 audit already concluded portfolio/paper_strategy/catalog are cohesive-layered (portfolio is a legitimate hub; catalog splits Store/Sync) with no split justified.
- **Commit 1 (G006 stage 3+)**: `apps/web/test/workspace-boundary.test.js` ×3 — pins the create* export surface of the 16 top-level workspace modules, their dep-injection contract (dep-name snapshot; `model-settings` positional / `data-sources` empty documented), and the stage-3 rule that none re-accept `el`/`button`/`option`. Sub-modules (built by the top-level modules) keep their own DOM-primitive deps and are out of scope. Web 101→104, build 239ms.
- **Commit 2 (governance docs)**: TASKS.md — G011 → Done (audit conclusion), G006 stage 3+ noted, Q4 carries the stage-4 deferral assessment. PROGRESS.md — batch 009 log + acceptance update. CHANGELOG.md — workspace-boundary contract test.
- **Verify**: web 104/104 + build, CSS usage lint OK; the contract test fails on any rename / dropped dep / re-accumulated DOM primitive.

### Batch 010 — `feature/gov-010-workspace-tests` (this MR)

- **Scan**: workspace-module behavior-test gap (G012). The 16 top-level workspace modules are DOM-heavy — e.g. paper.js has 98 DOM-operation lines vs 14 fetch/async lines — and their "pure logic" is mostly column definitions + Intl formatters, not business logic; the business logic lives in the backend (paper.py / paper_strategy.py). The untested pure functions are tracking.js `trackingStatus` (a statusLabels lookup) and market-workspace.js's three internal predicates (mainland / regional / regionName); the smallest factory is account-reference.js (47 LOC). No test constructs a workspace module except wire.test.js (2 modules) and workspace-boundary.test.js (export surface only).
- **Commit 1 (G012)**: market-workspace.js exports its three internal predicates; new `workspace-pure.test.js` ×5 (trackingStatus label mapping + passthrough; mainland / regional / regionName market classification) and `account-reference.test.js` ×4 (createAccountReference against happy-dom fixture DOM — render, hidden-panel, error+retry, owner-change skip). Web 104→113, build 300ms.
- **Verify**: web 113/113 + build, CSS usage lint OK, DESIGN.md lint 0 errors (1 pre-existing warning/info). The pure-function tests need no DOM (both modules import cleanly under bare node); the factory test reuses the wire.test.js happy-dom pattern.

### Batch 011 — `feature/gov-011-condition-signal` (this MR)

- **Scan**: web pure-function test gap (G013). Among the ~38 untested web modules, `brief-signal.js`'s `conditionSignal(condition, session, quote, now)` is the highest-value candidate — it is the market-condition signal engine with six sequential branches (session match → same-day quote → data sufficiency → staleness window → hit computation → outcome label), all pure, no state dependency, and clear input/output. The other candidates (`market-scope.js` inMarket/marketRows, `identity.js` researchViewer/researchHeaders) depend on mutable module state and would need state setup; `markdown-view.js` renderMarkdown is DOM-bound.
- **Commit 1 (G013)**: `apps/web/test/brief-signal.test.js` ×15 — pins all six branches: missing/mismatched session (非计划交易日), quote from another day / unparseable as_of (等待当日报价), missing actual / threshold (数据不足), stale / >15s old / >10s future (延时快照 with actual), and the hit matrix (volume ≥, upper strict >, lower/default strict <) with the three outcome labels (量能达标 / 盘中触达 / 跟踪中). The tests replicate the module's per-market `Intl.DateTimeFormat('sv-SE', {timeZone, dateStyle:'short'})` clock so the `session` string matches what `brief-signal.js` computes internally from `state.js` `markets`. Web 113→128, build 233ms.
- **Verify**: web 128/128 + build, CSS usage lint OK. No production code changed — pure test addition over an existing pure function.

### Batch 012 — `feature/gov-012-catalog-rename` (this MR)

- **Scan**: Q1 product decision confirmed — execute the `/api/universe` → `/api/catalog` rename. Two distinct modules confirmed non-confusable: `firewatch_catalog.py` (security master, owns the routes) vs `firewatch_universe.py` (small transparent research universes, a pure library with no router). The naming mismatch is that the catalog module's router prefix is `/api/universe`. Also found: the server's separate research-directory route already occupied `/api/catalog`, and the catalog view's DOM ids used a `universe-*` prefix while its CSS classes were already `catalog-*`.
- **Commit 1 (API canon)**: `firewatch_catalog.py` router prefix `/api/universe` → `/api/catalog` + 8 handlers `universe_*` → `catalog_*`; `server.py` router alias `universe_router` → `catalog_router` and the research-directory route `/api/catalog` → `/api/research-catalog` (freeing the prefix for the catalog module); 4 web fetch sites + 3 test files migrated. First backend run surfaced 4 errors — 6 `client.get("/api/catalog")` calls in the agent/skills/accounts tests were hitting the research-directory route (KeyError 'skills'); fixed by pointing them at `/api/research-catalog`. Verified: ruff clean, dependency guard clean (47 modules), backend suite green.
- **Commit 2 (UI canon)**: catalog-view DOM ids `universe-*` → `catalog-*` across index.html (20 ids), market-catalog.js (all `$('universe-*')` lookups), market-catalog.css + market-apple.css (`#universe-*` id selectors). The research-universe concept (research.test.js `universe` variable, the `firewatch_universe` module) is a distinct semantic and is intentionally untouched. No id-namespace collisions: index.html had no `id="catalog-*"` (only classes), and same-name id/class pairs land on different elements. Verified: web 128/128, vite build, CSS usage lint OK, DESIGN.md lint 0 errors.
- **Commit 3 (governance docs)**: MAPS.md — module table + V7 → resolved. TASKS.md — Q1 → Done. PROGRESS.md — batch 012 log. CHANGELOG.md — the rename entry.
- **Verify**: backend suite green, web 128/128 + build, CSS usage lint OK, DESIGN.md lint 0 errors. No `universe-` token remains in the catalog view's API, DOM ids, or CSS.

### Batch 013 — `feature/gov-013-desk-decomposition` (this MR)

- **Scan**: Q2/Q4 product decisions recorded first (commit 3eedda3): Flutter = desktop/macOS companion to the web workbench, so G007 is MODERATE (extract only the `_Desk` parts that most affect maintainability); `main.js` stops at G006 stages 1–3. Structure survey (subagent): `_Desk` = main.dart:246-1944 (~1700 LOC, 24 state fields); three delegation patterns already in use — part-file extensions on `_Desk` (account_workspace `_Workspace`, money_workspace `_LedgerContent`), self-contained widgets (ReportLibrary/dialogs), and the `moneyHttp` DI seam. Candidates: C1 research ~520 / C2 money ~380 / C3 accounts ~220 / C4 ticks-WS ~85 / C5 screening-WS ~50. Plan **C2→C1→C3**; defer C4/C5 (the WS protocol has zero tests and `WebSocketChannel` is hard-wired — an injectable channel must come first).
- **Commit C2**: the 11 money-chain methods (restoreChain … moneyPage) → `money_workspace.dart` `_MoneyContent` extension. First analyze run: 14 `invalid_use_of_protected_member` — `setState` is `@protected` on `State` and extensions are not subclasses. Fixed with a thin `updateState(VoidCallback)` mutator on `_Desk` (explicit, reusable for C3, keeps the analyzer checking instead of suppressing via ignore). main.dart 1979→1585.
- **Commit C1**: research transport (`ask`/`_stopResearch`/`openReports`) + the 7-method research UI block → new `research_workspace.dart` `_ResearchContent`; 5 setState → updateState. main.dart 1585→1059. The research-drawer and stock-trigger/draft tests pass throughout.
- **Commit C3**: account/stock CRUD (`loadAccounts` … `remove`, 14 methods) → `account_workspace.dart` `_AccountContent`, joining the `_Workspace` UI extension and the account/stock dialogs already in that file; `notice()` stays on `_Desk` (generic snackbar helper, also used by money_workspace). 7 setState → updateState. main.dart 1059→806.
- **Commit (ratchet)**: `decomposition_test.dart` ×3 — main.dart under the 900-LOC orchestrator budget, the three workspace part-files exist and are wired via `part` directives. flutter 18→21.
- **Verify**: flutter analyze 0 issues at every step; flutter test 21/21; money_chain_test + research drawer tests green throughout. G007 total: **main.dart 1978→806 (−59%)**, survey predicted ~860.

### Batch 014 — `feature/gov-014-docs-refresh` (this MR)

- **Scan**: with the task pool empty (Q1/Q2/Q4 all decided, G000–G013 done), surveyed what remains for the "agent-parallel development" goal. Two findings: ① 17 backend production modules have no dedicated test file (several indirectly covered — the paper family via `PaperStrategyTests`, per the G008 audit); ② **the orientation docs are stale** — `docs/architecture.md` and `README.md` were last touched at batch 000 (pre-governance) and mention none of the canon: no tier-0 foundation modules, no config/http/retry, no dependency guard, no web-leaf structure, no Flutter part-file decomposition. An agent or new contributor orienting from these docs would get a pre-governance map.
- **Decision**: docs refresh first (orientation layer, objectively stale, low risk), then reassess backend test-coverage gaps.
- **Commit**: `docs/architecture.md` — new "Foundation modules (tier-0)" section (the five guarded modules + what the guard enforces), "Web workbench structure" section (state layer / leaf primitives / 16 workspace factories + main.js orchestrator / tests), "Flutter client structure" section (part-file decomposition + 900-LOC ratchet), dependency guard + develop-targeting dependabot in the CI section, "Governance maps" pointer. `README.md` — `dependency_guard.py` in the tools line, governance row in the docs table, guard in the gate description. Every structural claim verified against the tree (59 web src modules, 21 web test files, 47 api production modules, 8 flutter lib files, TIER0 membership, extension names, ratchet budget).
- **Verify**: docs-only batch — no code, no suite impact; CI gate still runs the full matrix.

### Batch 015 — `feature/gov-015-evidence-tests` (this MR)

- **Scan**: with the pool empty, surveyed the remaining backend coverage gaps — 17 production modules have no dedicated test file. An indirect-coverage grep split them: the paper family (controls/liquidity/orders/strategy_performance) is exercised through `PaperStrategyTests` (G008 audit), and sources/server/chat/screening have test importers — but **`firewatch_workbench_context` (50 LOC) and `firewatch_fundamentals` (199 LOC) have zero test imports**, and both are pure-logic contract gates: the page-snapshot validator behind every research request, and the point-in-time evidence parsers behind screening's evidence spine.
- **Commit**: `test_firewatch_workbench_context.py` ×21 — page_context's full ValueError matrix (None passthrough, exact key sets, ranked rows key, kind/title/text/symbols bounds, scope match + dedup, empty-symbols report/mind rule, ranked row shape + date canonicalization, symbol bounds 6/10) plus the normalize canonicalization rule (CN codes → lowercase exchange-prefixed). `test_firewatch_fundamentals.py` ×34 — `_text` whitespace-collapse/limit, `_amount` bool/string/nonfinite/nonnegative rules, `_source` https/credential/tz-offset rules, `parse_financials` (cutoff drop, period-end bound, unknown/deduped flags, market-cap source-after-close/cutoff/positive/valuation-gap), `parse_contracts` (non-list, cutoff skip, unknown stage, descending sort, negative amount), `fundamental_records` (channels/contexts, 10-cap), `_money` units, `fundamental_report` (empty defaults, PE rendering, peer median, fallback line, 25-cap).
- **Verify**: ruff clean, dependency guard clean (47 modules), backend suite **544 OK (skipped=1)** (489→544). First run surfaced 4 expectation bugs in the tests themselves (normalize lowercases CN codes; "cash" is not a FLAGS key; 12,345 formats as 万元) — module behavior was correct throughout; test expectations fixed.

### Batch 016 — `feature/gov-016-paper-engine-tests` (this MR)

- **Scan**: after G015 closed the two zero-coverage evidence modules, the remaining indirect-coverage family was the paper engine's pure computation core — `apply_sale`/`closing_value` (strategy_performance), `sold_basis`/`cents` (paper), `opposite_level`/`crosses_limit`/`matching_mode` (paper_liquidity), `deadline` (paper_orders). The G008 audit noted these are exercised only through `PaperStrategyTests` ×44; a regression in the P&L identity or the expiry boundary would surface as a confusing strategy-test failure rather than a direct pin.
- **Commit**: `test_firewatch_paper_engine.py` ×39 — five test classes: MoneyMath (weighted-average floor + half-up rounding, incl. negative away-from-zero), ApplySale (full/partial/close transitions, realized accumulation, all five guard branches with no-mutation assertions), ClosingValue (all four guard reasons + the ≥0.011 drift boundary + adjustment window + half-up valuation), BookParsing (level selection, the price/size validation matrix incl. bool/NaN/Inf/fractional, side-aware inclusive crossing, mode validation), Deadline (the G008 canon: 09:45 CN, input-time ignored, inclusive boundary, tz-aware).
- **Verify**: ruff clean, dependency guard clean (47 modules), backend suite **583 OK (skipped=1)** (544→583). First run: 4 expectation bugs in the tests themselves (`closing_value` returns cents of the yuan amount — 11.00×100 = 110000, not 1100; and a series-override that replaced the whole dict) — module behavior correct; expectations fixed.

## Acceptance Tracking

| Criterion | Status |
|---|---|
| Every core business concept has an authoritative implementation | ✓ — G003/G004/G005/G008 done (httpx/config/retry/sizing/expiry canonical); D-dom resolved (`dom.js`, batch 005); D-format resolved (`format.js`, batch 006); quote-formatters canonical (`quote-format.js`, batch 007); G011 closed (big modules cohesive, no split justified, batch 009); D-api/D-fund documented-not-merged (semantic ≠ formal) |
| Every core module has clear responsibilities + public interface | ✓ — G002 done; `dom.js` + `format.js` + `quote-format.js` leaves extracted with pinned surfaces (batches 005–007); workspace-module DI layer de-shallowed (batch 008) and its 16 top-level factories' contracts pinned (batch 009); G006 stage 4 deferred per Q4; **G007 done** (batch 013: `_Desk` 1978→806 via C1–C3, budget ratchet pinned) |
| No unexplained parallel implementations | inventoried — MAPS §4 |
| No unapproved cycles between core modules | ✓ CI-guarded (G009); 2 lazy-import cycles found + broken (batch 002) |
| Business logic decoupled from UI / storage / framework / external services | ✓ foundation modules are stdlib/httpx-only |
| New features land inside clear module boundaries | ✓ 12 routers + domain modules |
| Key architecture specs have automated regression checks | ✓ ruff / drift tests / lints / gate / dependency guard (G009) |
| Existing functionality, data compatibility, external contracts preserved | every batch runs the full suites; as of batch 016: 583 backend + 128 web + 21 flutter |
