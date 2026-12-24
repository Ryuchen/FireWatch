# 5. Native macOS desktop focus and embedded Release packaging

Date: 2026-12-24
Status: accepted

## Context

Maintaining four Flutter build legs (web, macOS, Windows, Linux) alongside the Web workbench and the native SwiftUI app doubled UI implementation effort and consumed most of the GitHub Actions budget. The native macOS bundle was built in Debug configuration with only the Swift binary injected, so double-clicking `FireWatch.app` without a manually started API on `127.0.0.1:8765` failed to start a backend.

## Decision

- The native SwiftUI app (`apps/macos`) is the primary desktop client; `apps/web` remains the browser workbench on the same FastAPI contracts.
- `apps/flutter` stays in the repo as the classic client but moves out of `ci.yml` into `flutter-ci.yml`, which runs only via manual `workflow_dispatch` and is not part of the required `gate` check.
- The required `gate` check aggregates Backend, Web and Native macOS. Native CI runs `swift test`, packages a Release self-contained `FireWatch.app` with `scripts/package_macos_embedded.sh`, and verifies it with `scripts/smoke_macos_embedded.sh`.
- `scripts/package_macos_embedded.sh` defaults to `Release` (override via `FIREWATCH_BUILD_CONFIGURATION`), excludes `test_*.py` modules and bytecode caches, ad-hoc signs inner-to-outer with App Sandbox disabled so embedded Python can spawn, and leaves Developer ID signing + notarization for external distribution.
- `./dev.sh package-native` runs the packaging script.

## Consequences

- PR/push CI consumes far fewer runner minutes and stops blocking `develop` merges on classic Flutter packaging legs.
- A locally packaged Release app starts its own embedded backend on a free loopback port when no API is already listening on `127.0.0.1:8765`; its persistent data lives in `~/Library/Application Support/FireWatch/data`, separate from repo `data/`.
- Embedded Kronos model inference stays unavailable by default because its heavy dependencies (`torch`, `pandas`) are intentionally not bundled in `requirements.txt`; the lazy loader already treats them as optional.
