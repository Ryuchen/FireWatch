# FireWatch 吹哨人

**A securities research workbench organized by account** — a desktop research desk with a classic Flutter client and a FastAPI backend, covering A-share, US, HK, JP, KR and SG markets. Quotes, completed candles, concept boards, screening and simulated fills all carry their source, trading day and adjustment convention; a curated research index of institutional publications (metadata only, never report bodies) backs the research workflow. Simulated positions and fills form a virtual ledger — the app never places real trades.

[![CI](https://github.com/Ryuchen/FireWatch/actions/workflows/ci.yml/badge.svg)](https://github.com/Ryuchen/FireWatch/actions/workflows/ci.yml)
[![License: Apache-2.0](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

The built-in assistant follows the BROKE template (background, role, objective, key results) — a whistle-blower style research assistant, not a trading floor.

## Repository layout

```
.
├── apps/
│   ├── api/          FastAPI backend (Python 3.13) — provider chains, research index,
│   │                 tracking & warehouse stores, agent & skills library
│   ├── web/          Vite workbench (vanilla JS) — node --test, happy-dom wire tests,
│   │                 fast-check property tests
│   └── flutter/      classic Flutter client — desktop web + macOS
├── research-index/   reports.json — bibliographic metadata bundle (committed; cron-refreshed)
├── scripts/          repo tools — css_usage_lint.py, dart_usage_scan.py, dependency_guard.py,
│                     sync_research_index.py
├── docs/             architecture.md + adr/ (decision records) + governance/ (living maps)
├── DESIGN.md         normative design tokens (google-labs-code/design.md format)
├── AGENTS.md         workflow rules for agents and humans
└── dev.sh            one-shot dev runner
```

`research-index/` and `scripts/` stay at the root on purpose: the backend fetches the bundle from its raw GitHub URL, the cron workflow refreshes it from there, and the lint tools resolve paths from the repo root — see [docs/adr/0004](docs/adr/0004-apps-monorepo-layout.md).

## Quickstart

Prerequisites: Python 3.13, Node.js 22, Flutter 3.50 (stable). `dev.sh` picks up `.firewatch-tools/flutter` automatically when present.

```bash
./dev.sh backend    # API on 127.0.0.1:8765 (venv at apps/api/.venv)
./dev.sh web        # workbench dev server; proxies /api and /health to the API
./dev.sh build      # production build of the workbench (served by the API)
./dev.sh classic    # run the Flutter client (classic-web for Chrome)
./dev.sh test       # local mirror of the CI gates
```

Configuration is plain shell environment — nothing loads `.env` automatically. See [`.env.example`](.env.example) for every knob: ports, database paths, provider priorities, circuit-breaker thresholds, LLM keys.

## Architecture & docs

| Document | Contents |
| --- | --- |
| [docs/architecture.md](docs/architecture.md) | topology, request flow, foundation modules, provider resilience, web/Flutter structure, storage, CI pipeline |
| [docs/adr/](docs/adr/) | decision records: branch workflow, design tokens, CI gate, repo layout |
| [docs/governance/](docs/governance/) | living maps: architecture/dependency/state ownership, task pool, batch progress |
| [CONTRIBUTING.md](CONTRIBUTING.md) | branch flow, setup, code style by app, gate expectations |
| [DESIGN.md](DESIGN.md) | design tokens and visual identity (mirrors `apps/web/src/theme.css` + `apps/flutter/lib/main.dart`) |
| [SECURITY.md](SECURITY.md) | vulnerability reporting and security scope notes |
| [CHANGELOG.md](CHANGELOG.md) | release history |

## Testing & CI

Every pull request and every push to `develop`/`main` runs [.github/workflows/ci.yml](.github/workflows/ci.yml): **Backend** (ruff, dependency guard, unittest, compileall), **Web** (CSS usage lint, DESIGN.md lint, npm test, npm run build), **Flutter** (pub get, gen-l10n, analyze, dart usage scan, test, build web + macos), aggregated by the **gate** check. `develop` and `main` are branch-protected: the `gate` check is required and changes land only through merge requests.

Flow: `feature/*` → MR (gate) → `develop` → integration + packaging tests → MR (gate) → `main`. Details in [AGENTS.md](AGENTS.md) and [docs/adr/0001](docs/adr/0001-branch-workflow-and-release-gates.md).

## License

Apache-2.0 — see [LICENSE](LICENSE). © 2026 Ryuchen.
