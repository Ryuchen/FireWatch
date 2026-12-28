#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
action=${1:-native}
if [[ $# -gt 0 ]]; then shift; fi
case "$action" in
  native|build-native|build)
    FIREWATCH_BUILD_CONFIGURATION=Debug bash scripts/package_macos_native.sh
    if [[ "$action" == native ]]; then open apps/macos/build/native/Build/Products/Debug/FireWatch.app; fi
    ;;
  package-native) exec bash scripts/package_macos_native.sh ;;
  test|test-native) cd apps/macos; exec swift test --disable-automatic-resolution "$@" ;;
  *) echo 'Usage: ./dev.sh {native|build|build-native|package-native|test|test-native}' >&2; exit 2 ;;
esac
