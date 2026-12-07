# Governance Task Pool

Scoring: **V** = value (1–5), **R** = risk (1–5, lower is safer), **E** = effort (1–5). Sort: high V, low R first. Every closed batch updates the Done section here and the batch log in PROGRESS.md. A task is only "done" when its loop closed: scan → migrate → delete replaced code → review → verify → regression guard.

## Ready

| ID | Task | V R E | Batch |
|---|---|---|---|
| G001 | Module docstrings: `firewatch_chat.py`, `server.py` (V1) | 2 1 1 | 001 |
| G002 | `research_index` router: move inline prefixes to `APIRouter(prefix="/api/research-index")` — identical URLs (V2) | 2 2 1 | 001 |
| G010 | Web state-ownership boundary tests: the 5 state modules + main.js contracts (D-state) | 2 2 2 | 003 |
| G008 | Paper-family SSOT audit: fill/order/position ownership matrix across the 8 modules → contract tests; only real duplicates get migrated (D-paper) | 4 2 3 | 003 |
| G004 | Retry-policy canon: one helper + breaker integration; migrate the 7 ad-hoc loops (D-retry/V3) | 4 3 3 | 004 |
| G011 | Big-module governance: portfolio 1081 / paper_strategy 983 / catalog 807 — split only where a cohesive sub-responsibility exists; no moves for their own sake | 3 3 4 | 005+ |
| G006 | `main.js` decomposition: extract workspace wiring out of the orchestrator; target ≤600 LOC | 4 3 4 | 005+ |
| G007 | `main.dart` decomposition (same pattern as G006, after Q2) | 3 3 4 | 006+ |

## Pending Confirmation

| ID | Item | Why blocked |
|---|---|---|
| Q1 | `/api/universe` → `/api/catalog` rename (catalog module owns those routes; V7) | Breaking API change for web clients — needs an alias window or a coordinated web+api MR |
| Q2 | Flutter client's product role vs the web workbench | Decides how much to invest in G007 |
| Q3 | Paper-family real-duplicate migration (if the G008 audit finds any) | Ledger schema / data-compatibility risk |
| Q4 | main.js / main.dart decomposition depth | Confirm granularity after the first extraction (G006/G007) |

## Done

- **G000** Phase 0 maps + governance docs (batch 000, PR #14).
- **G001** chat/server docstrings; **G002** research_index router prefix (batch 001, PR #14, separate commits).
- **G005** config SSOT `firewatch_config.py`: 12 call-time readers + defaults + docs; server/breaker/models/chat/data migrated; `test_firewatch_config.py` (batch 002).
- **G003** canonical httpx factory `firewatch_http.py` (`http_client` / `research_client`): all 6 production construction sites migrated; research-index bundle converged onto `research_client()`; `test_firewatch_http.py` (batch 002).
- **G009** dependency guard `scripts/dependency_guard.py` + CI step: AST cycles incl. function-level, tier-0 purity, docstrings, no test imports; found + broke 2 lazy-import cycles (`body_for` / `LOCAL_ORIGIN` / `LOCAL_HOST` → `firewatch_http`); `test_dependency_guard.py` (batch 002).
