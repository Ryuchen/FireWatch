# AGENTS.md

## Branch workflow

- Development happens on `develop`; it is the integration branch.
- New work branches use the `feature/` prefix: `feature/<topic>`, cut from `develop` and merged back into it.
- `main` tracks what has been released or pushed; don't commit directly to it for ongoing work.

## Design

- UI and design work follows `DESIGN.md` — the [google-labs-code/design.md](https://github.com/google-labs-code/design.md) format: YAML tokens are the normative values, prose explains intent.
- Token values mirror `workbench/src/theme.css` (web) and `frontend/lib/main.dart` (Flutter). When they disagree, the code wins and `DESIGN.md` gets updated.