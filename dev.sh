#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
root=$PWD
export PUB_CACHE="${PUB_CACHE:-$root/.firewatch-tools/pub-cache}"
export FLUTTER_SUPPRESS_ANALYTICS=true
flutter_bin=${FLUTTER_BIN:-}
if [[ -z "$flutter_bin" && -x "$root/.firewatch-tools/flutter/bin/flutter" ]]; then flutter_bin="$root/.firewatch-tools/flutter/bin/flutter"; fi
flutter_bin=${flutter_bin:-flutter}
py=${PYTHON_BIN:-python3}
if [[ -z "${PYTHON_BIN:-}" ]]; then
  for alt in python3.13 python3.12 python3.11 python3.14; do
    if command -v "$alt" >/dev/null; then py=$alt; break; fi
  done
fi
envdir="$root/backend/.venv"
setup_backend() {
  if [[ ! -x "$envdir/bin/python" ]]; then "$py" -m venv "$envdir"; fi
  if [[ ! -f "$envdir/.requirements" ]] || ! cmp -s "$root/backend/requirements.txt" "$envdir/.requirements"; then
    "$envdir/bin/python" -m pip install -r "$root/backend/requirements.txt"
    cp "$root/backend/requirements.txt" "$envdir/.requirements"
  fi
}
setup_workbench() {
  if [[ ! -f "$root/workbench/node_modules/.firewatch-lock" ]] || ! cmp -s "$root/workbench/package-lock.json" "$root/workbench/node_modules/.firewatch-lock"; then
    npm --prefix "$root/workbench" ci
    cp "$root/workbench/package-lock.json" "$root/workbench/node_modules/.firewatch-lock"
  fi
}
case "${1:-}" in
 backend) setup_backend; cd backend; exec "$envdir/bin/python" -m uvicorn server:app --host 127.0.0.1 --port "${FIREWATCH_PORT:-8765}" ;;
 frontend|web) setup_workbench; cd workbench; exec npm run dev -- --open ;;
 build) setup_workbench; cd workbench; exec npm run build ;;
 classic|classic-web) d=macos; [[ "$1" != classic-web ]] || d=chrome; cd frontend; exec "$flutter_bin" run -d "$d" --dart-define="FIREWATCH_URL=${FIREWATCH_URL:-http://127.0.0.1:8765}" ;;
 test) setup_backend; (cd backend && FIREWATCH_TRACKING_DB=:memory: "$envdir/bin/python" -m unittest discover -v); setup_workbench; (cd workbench && npm test && npm run build); (cd frontend && "$flutter_bin" gen-l10n && "$flutter_bin" analyze && "$flutter_bin" test) ;;
 *) echo 'Usage: ./dev.sh {backend|frontend|web|build|classic|classic-web|test}' >&2; exit 2 ;;
esac
