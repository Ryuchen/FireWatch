# AGENTS.md

## Branch workflow

- `develop` is the integration branch; `main` is the release branch.
- New work branches use the `feature/` prefix: `feature/<topic>`, cut from `develop` and merged back into `develop` via merge request. `feature/*` never merges straight into `main`.
- `develop` merges into `main` only after integration and packaging tests pass, via merge request: backend unittest suite, workbench `npm test` + `npm run build`, Flutter `analyze` + `test` + `build web`.
- CI (`.github/workflows/ci.yml`) runs the same gates on every pull request and every push to `develop`/`main`; the `gate` check must pass before a PR into `main` merges.
- Don't commit directly to `main` or `develop` for ongoing work.

## Design

- UI and design work follows `DESIGN.md` — the [google-labs-code/design.md](https://github.com/google-labs-code/design.md) format: YAML tokens are the normative values, prose explains intent.
- Token values mirror `apps/web/src/theme.css` (web) and `apps/flutter/lib/main.dart` (Flutter). When they disagree, the code wins and `DESIGN.md` gets updated.