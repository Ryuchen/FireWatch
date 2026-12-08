# Governance Task Pool

Scoring: **V** = value (1–5), **R** = risk (1–5, lower is safer), **E** = effort (1–5). Sort: high V, low R first. Every closed batch updates the Done section here and the batch log in PROGRESS.md. A task is only "done" when its loop closed: scan → migrate → delete replaced code → review → verify → regression guard.

## Ready

| ID | Task | V R E | Batch |
|---|---|---|---|
| G006 | `main.js` decomposition: extract workspace wiring out of the orchestrator; target ≤600 LOC. **Stage 1 done (batch 005): `dom.js` leaf + `$` canonicalized (2176→2141). Stage 2 done (batch 007): `quote-format.js` leaf — 4 pure quote-formatters extracted + market-catalog DI slice removed (2141→2121). Stage 3 done (batch 008): vestigial `el`/`button`/`option` DI removed from 14 workspace modules (coupling win). Stage 3+ done (batch 009): `workspace-boundary.test.js` pins the 16 top-level factories' export surface + DI contracts + the no-el/button/option rule. **Stage 4 (workspace-wiring extraction) assessed deferred — see Q4** | 4 3 4 | 005+ |
| G007 | `main.dart` decomposition (same pattern as G006, after Q2) | 3 3 4 | 006+ |

## Pending Confirmation

| ID | Item | Why blocked |
|---|---|---|
| Q1 | `/api/universe` → `/api/catalog` rename (catalog module owns those routes; V7) | Breaking API change for web clients — needs an alias window or a coordinated web+api MR |
| Q2 | Flutter client's product role vs the web workbench | Decides how much to invest in G007 |
| Q4 | main.js / main.dart decomposition depth | Confirm granularity after the first extraction (G006/G007). **G006 stage-4 assessment (batch 009): the workspace-wiring extraction is messy + marginal — the create* block (main.js:1679-1913) has interspersed orchestrator functions (`openConversation`, `setRuntimeRoute`), the ~30 shared deps would need a ctx object, and the handles are referenced across the file, so main.js only shrinks ~230 LOC (2121→~1920, a wash) while coupling stays. The ≤600 target would also require extracting the shared orchestration state — a bigger restructure. Recommend deferring stage 4 until the product confirms whether main.js LOC matters vs. readability (mission: no LOC-for-readability trade).** |

## Done

- **G000** Phase 0 maps + governance docs (batch 000, PR #14).
- **G001** chat/server docstrings; **G002** research_index router prefix (batch 001, PR #14, separate commits).
- **G005** config SSOT `firewatch_config.py`: 12 call-time readers + defaults + docs; server/breaker/models/chat/data migrated; `test_firewatch_config.py` (batch 002).
- **G003** canonical httpx factory `firewatch_http.py` (`http_client` / `research_client`): all 6 production construction sites migrated; research-index bundle converged onto `research_client()`; `test_firewatch_http.py` (batch 002).
- **G009** dependency guard `scripts/dependency_guard.py` + CI step: AST cycles incl. function-level, tier-0 purity, docstrings, no test imports; found + broke 2 lazy-import cycles (`body_for` / `LOCAL_ORIGIN` / `LOCAL_HOST` → `firewatch_http`); `test_dependency_guard.py` (batch 002).
- **G010** web state-module boundary tests (batch 003, PR #16): export surfaces ×5, import directions, cross-workspace leak guards, cycle-free DFS, main.js import contract, frozen constant tables, bare-node evaluation purity — suite 81→88.
- **G008** paper-family SSOT audit + migration (batch 003, PR #16): 8-module ownership audit → 6 clean + performance borrow-only + paper_strategy needs-migration; 2 real duplicates migrated — buy-sizing loop → `strategy_risk.budget_fit_lots` (fee callback; portfolio + paper call sites), execution-expiry predicate → `paper_strategy.expired` delegates to `journal.deadline`; `BudgetFitTests` ×3. Q3 closed: no ledger-schema/data-compatibility risk materialized.
- **G004** retry-policy canon `firewatch_retry.py` (`with_retry` / `with_retry_sync`, tier-0): attempts, fixed/linear/exponential backoff, tuple-or-predicate `retry_on`, breaker integration (record on exhaustion/return, never `is_open` — probe-ownership hazard), injectable sleep, bare re-raise preserves exception identity; 5 ad-hoc loops migrated (data / catalog / chat ×2 / baostock), the `chat._get_with_retry` duplicate deleted; `test_firewatch_retry.py` (14 tests) + 2 `regional_data` site pins; guard TIER0 += `firewatch_retry` (batch 004).
- **G011** Big-module governance (batch 003 audit + migration, PR #16): portfolio (1078) / paper_strategy (980) / catalog (806) audited — all three already cohesive-layered. portfolio is a legitimate **hub**: its signal/bar/fee engine (`build_signals`/`entry_signal`/`exit_reason`/`fee`/`checked_bars`/`fill_warehouse_gaps`) is reused by paper_strategy, which legitimately builds on top of it; catalog already splits `CatalogStore`/`CatalogSync`. **No split justified** — the extraction cost (portfolio's engine is coupled to its internal constants + screening deps) outweighs the value, and the mission forbids moves for their own sake. The 2 real duplicates the audit found were migrated in batch 003 (buy-sizing → `budget_fit_lots`; expiry → `journal.deadline`). Loop closed.
- **G012** workspace-module behavior tests (batch 010): the 16 top-level workspace modules are DOM-heavy (rendering + event wiring) with the business logic in the backend, so behavior testing targets the only business-logic-adjacent pure functions and the smallest factory. `market-workspace.js` now exports its three internal predicates (mainland/regional/regionName); `workspace-pure.test.js` ×5 (trackingStatus label mapping + passthrough, market classification) and `account-reference.test.js` ×4 (createAccountReference against happy-dom fixture DOM: render, hidden-panel, error+retry, owner-change skip). Suite 104→113. Loop closed.
