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

## Batch Log

### Batch 000+001 — `feature/gov-000-baseline` (this MR)

- **Scan**: AST dependency graph (80 modules, zero cycles), LOC inventory (prod 12,961 / tests 8,627), env surface (11 static + 1 dynamic), httpx/sqlite/retry probes (D-httpx ×7 sites, D-retry ×7 modules), route surface (101 routes / 12 routers), web structure (78 src files, ~13.8K JS+CSS LOC, main.js 2176), flutter structure (lib 4.9K LOC, main.dart 1978).
- **Commit 1 (G000)**: `docs/governance/{MAPS,TASKS,PROGRESS}.md`.
- **Commit 2 (G001+G002)**: docstrings for `firewatch_chat.py` + `server.py`; `firewatch_research_index.py` router prefix moved to `APIRouter(prefix=...)` with identical route URLs.
- **Verify**: ruff clean, backend suite (437), route URL identity, actionlint.

## Acceptance Tracking

| Criterion | Status |
|---|---|
| Every core business concept has an authoritative implementation | in progress — G003/G004/G005/G008 |
| Every core module has clear responsibilities + public interface | in progress — G002/G006/G007/G011 |
| No unexplained parallel implementations | inventoried — MAPS §4 |
| No unapproved cycles between core modules | ✓ verified 2026-12-08; G009 CI guard pending |
| Business logic decoupled from UI / storage / framework / external services | ✓ foundation modules are stdlib/httpx-only |
| New features land inside clear module boundaries | ✓ 12 routers + domain modules |
| Key architecture specs have automated regression checks | partial — ruff / drift tests / lints / gate ✓; G009 pending |
| Existing functionality, data compatibility, external contracts preserved | every batch runs 437 + 81 + 18 suites |
