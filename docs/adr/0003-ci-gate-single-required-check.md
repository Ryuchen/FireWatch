# 3. The `gate` check as the single required status check

Date: 2026-12-07
Status: accepted (job list amended by [0005](0005-native-desktop-and-embedded-release.md); `gate` remains the single required check)

## Context

Branch protection needed required status checks. Requiring three checks (Backend, Web, Flutter) makes the protection config churn whenever jobs are added, renamed, or split, and gives reviewers three verdicts instead of one.

## Decision

- `ci.yml` runs Backend / Web / Flutter jobs, plus a `gate` job that needs all three, writes a summary table to the run page, and fails if any leg did not succeed.
- Branch protection on `develop` and `main` requires exactly one context: `gate`.
- Reviews: PRs required, 0 approving reviews (single maintainer), `enforce_admins` on, force-push and branch deletion off.

## Consequences

- Protection config is stable: the gate's name never changes when jobs do.
- One verdict per commit — a red gate means "do not merge", stated in the gate's own summary.
- `gate` runs `if: always()` so a failed leg still produces the summary table.
