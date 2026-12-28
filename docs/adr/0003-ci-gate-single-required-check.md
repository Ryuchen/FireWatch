# 3. The `gate` check as the single required status check

Date: 2026-12-07
Status: accepted

## Context

Branch protection needs a stable check name when CI jobs change.

## Decision

- `ci.yml` runs the Native macOS job and a `gate` job that requires it to succeed.
- Branch protection on `develop` and `main` requires exactly one context: `gate`.
- Reviews: PRs required, 0 approving reviews (single maintainer), `enforce_admins` on, force-push and branch deletion off.

## Consequences

- Protection config is stable: the gate's name never changes when jobs do.
- `gate` runs with `if: always()` so that a failed or skipped native job blocks the merge.
