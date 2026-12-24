# Contributing

Thanks for helping with FireWatch. This document covers the branch flow, local setup, code style, and what the CI gates expect. [AGENTS.md](AGENTS.md) carries the same rules in short form for agent sessions.

## Branch workflow

- `develop` is the integration branch; `main` is the release branch.
- New work branches use the `feature/` prefix: `feature/<topic>`, cut from `develop` and merged back into `develop` via merge request. `feature/*` never merges straight into `main`.
- `develop` merges into `main` only after integration and packaging tests pass, via merge request.
- No direct commits to `main` or `develop` — both are branch-protected and require the `gate` check.

Rationale: [docs/adr/0001](docs/adr/0001-branch-workflow-and-release-gates.md).

## Local setup

Prerequisites: Python 3.13, Node.js 22, Flutter 3.50 (stable).

```bash
./dev.sh backend   # creates apps/api/.venv, installs requirements, runs the API on 127.0.0.1:8765
./dev.sh web       # installs apps/web deps, runs the Vite dev server (proxies /api, /health)
./dev.sh test      # runs local backend, web and Flutter checks
```

Environment variables are plain shell env — no dotenv loader anywhere. Copy knobs from [`.env.example`](.env.example); document any new variable there and in the README.

## Code style

### Python — `apps/api`

- Ruff baseline: `E`, `F`, `W` at `line-length = 140` (see `apps/api/pyproject.toml`). Run from `apps/api`: `ruff check .`
- Staged adoption (documented follow-ups, not yet enforced): `I` (isort), `B` (bugbear), `UP` (pyupgrade), a tighter line length.
- Tests: `unittest` (`python -m unittest discover` from `apps/api` with `FIREWATCH_TRACKING_DB=:memory:`); property tests via hypothesis where invariants exist.

### JavaScript — `apps/web`

- Vanilla ES modules, no framework. Tests: `node --test` (`npm test` from `apps/web`).
- Wire tests use happy-dom; property tests use fast-check.
- CSS: every selector must have a runtime usage signal — `python3 scripts/css_usage_lint.py` fails on dead ones.

### Dart — `apps/flutter`

- `flutter analyze` must be clean; `python3 scripts/dart_usage_scan.py` flags unreferenced top-level declarations.
- Localizations: edit `lib/l10n/*.arb`, regenerate with `flutter gen-l10n` (generated files are gitignored).

### Design tokens

`DESIGN.md` is the normative source (google-labs-code/design.md format). Token values mirror `apps/web/src/theme.css` and `apps/flutter/lib/main.dart`. When they disagree, **the code wins and DESIGN.md gets updated**. `apps/api/test_design_tokens.py` is the drift guard; CI also lints DESIGN.md itself.

## What the gates run

| Gate | Checks |
| --- | --- |
| Backend | ruff, dependency guard, `unittest discover`, `compileall` |
| Web | CSS usage lint, DESIGN.md lint, `npm test`, `npm run build` |
| Native macOS | `swift test`, Release self-contained packaging (`scripts/package_macos_embedded.sh`), embedded backend smoke test |
| gate | Aggregates Backend, Web and Native macOS. Required on protected branches. |

Classic Flutter (`pub get`, `gen-l10n`, `analyze`, dart scan, tests, web/macOS/Windows/Linux builds) runs in `flutter-ci.yml`, which is manual (`workflow_dispatch`) only and not part of `gate`. Run it manually from the GitHub Actions tab before touching `apps/flutter`.

For a local pre-merge check that mirrors the `gate` job, run `./scripts/local_gate.sh` from the repo root. It runs the Backend, Web and Native macOS checks locally and prints a summary table. Options: `--fast` (skip the full `unittest discover` suite for a quick pre-check), `--embedded` (also run the self-contained packaging and smoke test scripts), `--skip-design-lint` (skip the DESIGN.md lint), `--strict-ruff` (fail the Backend leg if ruff is missing locally), `--with-flutter` (also run the Flutter checks). If ruff is not installed locally, the script warns and skips it by default and marks it as skipped in the summary; use `--strict-ruff` or install `requirements-dev.txt` when you need strict parity with CI.

## Pull requests

- Fill in the PR template; keep PRs scoped to one concern.
- Commit messages: imperative mood, explain *why* — the repo history is the audit trail.
- The `gate` check must be green before review; a red gate means "do not merge".
- Update docs (README / docs/architecture.md / ADRs / DESIGN.md) when layout, flows, or tokens change.

## Questions?

Open an issue, or read [docs/architecture.md](docs/architecture.md) first.
