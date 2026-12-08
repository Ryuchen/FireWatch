# 1. Branch workflow and release gates

Date: 2026-12-07
Status: accepted

## Context

FireWatch is a single-maintainer repo with three apps and a CI gate pipeline. Early history committed directly to `develop` and released by ad-hoc `develop`→`main` merges; the rules lived in people's heads (and agent sessions).

## Decision

- `develop` is the integration branch; `main` is the release branch.
- New work branches use `feature/<topic>`, cut from `develop`, merged back into `develop` via merge request.
- `feature/*` never merges straight into `main`.
- `develop` merges into `main` only after integration and packaging tests pass (backend suite, workbench test + build, Flutter analyze + test + build web), via merge request.
- The rules are codified in `AGENTS.md` and enforced by branch protection on both branches.

## Consequences

- Every change to `develop` and `main` goes through CI + MR; no silent direct commits.
- Releases are deliberate: `main` only moves when the gates say the integration state is shippable.
- Slightly more ceremony for solo work — accepted in exchange for an auditable history.
