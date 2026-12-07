# Changelog

All notable changes to this project are documented here.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- `apps/` monorepo layout: `apps/api` (FastAPI backend), `apps/web` (Vite workbench), `apps/flutter` (classic client).
- Enterprise governance: README, CONTRIBUTING, CODEOWNERS, SECURITY.md, issue/PR templates, dependabot, CodeQL, `.editorconfig`, `.gitattributes`, `.env.example`.
- Ruff lint baseline (`E`, `F`, `W` at line-length 140) wired into the backend CI job and `requirements-dev.txt`.
- `docs/architecture.md` and four ADRs (branch workflow, design tokens, CI gate, repo layout).

### Changed

- Restructured `backend/`, `workbench/`, `frontend/` into `apps/api`, `apps/web`, `apps/flutter`; `research-index/` and `scripts/` stay at the repo root. Git rename detection preserves file history.
- Path constants updated in one pass (server, research index, drift test, lint scripts, CI working directories, dev.sh); `.gitignore` generalized (`node_modules/`, `.hypothesis/`, `.ruff_cache/`).
- `dev.sh`: the web workbench target is `web`; the ambiguous `frontend` alias is gone (`classic`/`classic-web` run the Flutter client).

## [0.2.0] - 2026-12-07

Baseline of the tracked repository (workbench `firewatcher-workbench@0.2.0`):

- Research workbench: quotes, completed candles, concept boards, screening, simulated fills, research index, agent assistant (BROKE template) with skills library.
- Provider chains for A-share/US/HK/JP/KR/SG markets with per-host circuit breakers, rate gates, and WAF workarounds (tencent / yahoo / sina / csindex / nasdaq / hkex); zero-dependency baostock TCP channel for CN bars.
- Tracking & warehouse stores (SQLite), model settings, local research agent.
- Design system: DESIGN.md tokens (google design.md format) mirrored in theme.css + main.dart with a drift-guard test.
- CI pipeline: Backend/Web/Flutter jobs + `gate` aggregation on every PR and push; branch protection on develop/main; research-index cron collector.
- Test suites: 437 backend (unittest + hypothesis), 81 web (node --test + happy-dom + fast-check), 18 Flutter.
