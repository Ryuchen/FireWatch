# Security Policy

## Supported versions

| Version | Supported |
| --- | --- |
| `main` / `develop` (latest) | yes |
| older commits | best effort |

## Reporting a vulnerability

Please report security issues through **GitHub private vulnerability reporting**:

1. Open <https://github.com/Ryuchen/FireWatch/security/advisories/new>.
2. Include: affected component (`apps/macos`, CI/workflows, docs), a reproduction, the impact, and any suggested fix.
3. You will get an acknowledgment as fast as a single-maintainer repo allows; coordinated-disclosure timing is agreed in the advisory thread.

If private reporting is unavailable for some reason, open a minimal issue that describes the class of problem without a working exploit, and reference it in the advisory.

## Scope notes

- **Secrets**: never commit `.env`, API keys, or tracking databases — `data/`, `.env`, and `*.sqlite3*` are gitignored; keep it that way.
- **Market data**: the native app talks to public endpoints (tencent, yahoo, sina, csindex, hkex). Per-host circuit breakers, rate gates, and polite user agents keep request volumes reasonable — changes to provider chains should preserve that.
- **Research index**: `research-index/reports.json` holds bibliographic metadata only; the collector (`scripts/sync_research_index.swift`) never downloads report bodies. A PR that widens its sources should keep that property.
- **Simulated ledger**: the tracking/warehouse stores are virtual (paper) data. A bug that let the app place real orders or infer real identities would be a severity amplifier — report it.

## Dependency hygiene

Dependabot checks GitHub Actions and Swift packages. The scheduled CodeQL workflow analyzes Swift.
