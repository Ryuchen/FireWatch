# Contributing

Thanks for helping with FireWatch. This document covers the branch flow, local setup, code style, and what the CI gates expect. [AGENTS.md](AGENTS.md) carries the same rules in short form for agent sessions.

## Branch workflow

- `develop` is the integration branch; `main` is the release branch.
- New work branches use the `feature/` prefix: `feature/<topic>`, cut from `develop` and merged back into `develop` via merge request. `feature/*` never merges straight into `main`.
- `develop` merges into `main` only after integration and packaging tests pass, via merge request.
- No direct commits to `main` or `develop` — both are branch-protected and require the `gate` check.

Rationale: [docs/adr/0001](docs/adr/0001-branch-workflow-and-release-gates.md).

## Local setup

Use macOS, Xcode and the Swift 6.2 toolchain. Run `./dev.sh native` to build and open the app. Run `./dev.sh test` for isolated Swift tests. The local gate runs these tests, checks the research collector and packages a signed Release build with an isolated startup check.

```sh
./scripts/local_gate.sh
```

Keep the local storage format compatible, scope records to the active account and use integer cents. Update design tokens in [DESIGN.md](DESIGN.md) and [DesignTokens.swift](apps/macos/FireWatch/DesignTokens.swift) together.

## Pull requests

- Fill in the PR template; keep PRs scoped to one concern.
- Commit messages: imperative mood, explain *why* — the repo history is the audit trail.
- The `gate` check must be green before review; a red gate means "do not merge".
- Update docs (README / docs/architecture.md / ADRs / DESIGN.md) when layout, flows, or tokens change.

## Questions?

Open an issue, or read [docs/architecture.md](docs/architecture.md) first.
