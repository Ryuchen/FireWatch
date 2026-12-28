#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in
  --fast) exec ./dev.sh test ;;
  "") ;;
  *) echo 'Usage: ./scripts/local_gate.sh [--fast]' >&2; exit 2 ;;
esac
./dev.sh test
swift scripts/sync_research_index.swift --self-test
./dev.sh package-native
