# 4. apps/ monorepo layout

Date: 2026-12-07
Status: superseded by the [Swift-only app](../swift-migration.md).

## Context

The repo grew three apps at the root (`backend/`, `workbench/`, `frontend/`) mixed with root-level tooling and data. Root-level app directories made the tree read as "one app plus leftovers", and path assumptions (`parents[N]`) were spread across server, tests, lint scripts, CI, and dev.sh.

## Decision

- Move the apps under `apps/`: `apps/api` (backend), `apps/web` (workbench), `apps/macos` (SwiftUI client). Git rename detection preserves history.
- Keep `research-index/` and `scripts/` at the root:
  - the backend fetches `research-index/reports.json` from its raw.githubusercontent URL (stable path),
  - the cron workflow and its collector resolve paths from the repo root,
  - `scripts/*.py` are `__file__`-relative tools run from the root.
- `docs/` holds architecture and ADRs; `DESIGN.md`, `AGENTS.md`, `dev.sh` stay at the root.
- Path constants were updated in one pass (server WORKBENCH / repo root, research-index ROOT, drift test, lint scripts, ci.yml working directories and caches, dev.sh); `.gitignore` moved to generic `node_modules/` plus `.hypothesis/` and `.ruff_cache/`.
- `dev.sh web` starts the browser workbench and `dev.sh native` starts the macOS app.

## Consequences

- The root reads as a monorepo: shared tooling and design system across the app targets.
- Amendment (2026-12-17): `apps/macos` adds a native SwiftUI macOS 14+ target alongside the API and Web workbench. It keeps the root scripts and research index stable, has both Swift Package tests and an Xcode app project, and joins the same CI gate.
- Moving directories again is cheap; the `parents[N]` assumptions are now documented here and in the code.
- The raw research-index URL and the cron workflow needed no changes.
