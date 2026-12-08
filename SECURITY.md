# Security Policy

## Supported versions

| Version | Supported |
| --- | --- |
| `main` / `develop` (latest) | yes |
| older commits | best effort |

## Reporting a vulnerability

Please report security issues through **GitHub private vulnerability reporting**:

1. Open <https://github.com/Ryuchen/FireWatch/security/advisories/new>.
2. Include: affected component (`apps/api`, `apps/web`, `apps/flutter`, CI/workflows, docs), a reproduction, the impact, and any suggested fix.
3. You will get an acknowledgment as fast as a single-maintainer repo allows; coordinated-disclosure timing is agreed in the advisory thread.

If private reporting is unavailable for some reason, open a minimal issue that describes the class of problem without a working exploit, and reference it in the advisory.

## Scope notes

- **Secrets**: never commit `.env`, API keys, or tracking databases — `data/`, `.env`, and `*.sqlite3*` are gitignored; keep it that way. `OPENAI_API_KEY` and friends live in the shell environment only.
- **Market data**: the backend talks to public endpoints (tencent, yahoo, sina, csindex, nasdaq, hkex, baostock). Per-host circuit breakers, rate gates, and polite user agents keep request volumes reasonable — changes to provider chains should preserve that.
- **Research index**: `research-index/reports.json` holds bibliographic metadata only; the collector (`scripts/sync_research_index.py`) never downloads report bodies. A PR that widens its sources should keep that property.
- **Simulated ledger**: the tracking/warehouse stores are virtual (paper) data. A bug that let the app place real orders or infer real identities would be a severity amplifier — report it.

## Dependency hygiene

Dependabot opens weekly update PRs for GitHub Actions, pip (`apps/api`), and npm (`apps/web`); CodeQL runs weekly over Python and JavaScript/TypeScript. Review them like any other change — the gates decide.
