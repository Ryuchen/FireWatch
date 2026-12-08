# Architecture

FireWatch is a research desk, not a trading floor: three apps share one repo, one design system, and one CI gate.

## Topology

| Piece | What it is | Talks to |
| --- | --- | --- |
| `apps/api` | FastAPI backend (Python 3.13, uvicorn) — market data, research index, tracking & warehouse stores, agent/skills library, model settings | provider endpoints; SQLite stores; research-index bundle |
| `apps/web` | Vite workbench (vanilla ES modules) — the desktop research UI | `/api/*` and `/health` proxied to apps/api (dev) or served straight by apps/api (prod build) |
| `apps/flutter` | classic Flutter client — desktop web + macOS | the API via the `FIREWATCH_URL` dart-define |
| `research-index/` | `reports.json` — bibliographic metadata of institutional publications (AQR, Oaktree, Amundi, GIC, HKMA, BIS, …); never report bodies | refreshed by `scripts/sync_research_index.py` on a cron workflow |
| `scripts/` | repo tools: CSS usage lint, Dart usage scan, research-index collector — all `__file__`-relative | repo tree |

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

## Provider resilience

- **Chains**: capability/market → ordered provider chains; `FIREWATCH_PRIORITY_<PROVIDER>` reorders a chain at runtime (ascending — lower values are tried first, default 0).
- **Breakers**: per-host circuit breaker (`apps/api/firewatch_breaker.py`) — threshold and cooldown via env; an open circuit skips the host without polluting the ledger.
- **Rate gates**: per-provider token buckets plus cooldowns after throttling.
- **baostock**: zero-dependency TCP channel (`public-api.baostock.com:10030`) for CN bars — 21-byte header, crc32, zlib, anonymous login.
- **WAF workarounds**: browser-like user agents where plain HTTP clients get 429/RST (yahoo), `web.ifzq.gtimg.cn` for daily candles, qfq→raw degradation, empty-window negative caching.

## Storage

| Path | Contents | Tracking |
| --- | --- | --- |
| `data/tracking.sqlite3` | accounts, watchlists, simulated fills | gitignored; `FIREWATCH_TRACKING_DB` (`:memory:` for tests) |
| `data/market.sqlite3` | warehouse bars | gitignored; `FIREWATCH_MARKET_DB` |
| `data/model-settings.json` | LLM settings | gitignored; `FIREWATCH_MODEL_CONFIG` |
| `research-index/reports.json` | publication metadata bundle | committed; cron-refreshed |

## CI & release pipeline

- `ci.yml` — Backend (ruff, unittest, compileall), Web (CSS lint, DESIGN.md lint, npm test, build), Flutter (pub get, gen-l10n, analyze, dart scan, test, build web + macos), aggregated by `gate`.
- Triggers: every pull request, every push to `develop`/`main`, manual dispatch.
- Branch protection on `develop` + `main`: `gate` required, MRs only, 0 approving reviews, `enforce_admins` on.
- `research-index.yml` — cron collector (02:17 / 14:17 UTC).
- `codeql.yml` — weekly static analysis (python, javascript-typescript).
- Dependabot — weekly Actions / pip / npm update PRs.

Flow: `feature/*` → MR (gate) → `develop` → integration + packaging tests → MR (gate) → `main`. See [adr/0001](adr/0001-branch-workflow-and-release-gates.md) and [adr/0003](adr/0003-ci-gate-single-required-check.md).
