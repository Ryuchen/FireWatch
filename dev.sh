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
envdir="$root/apps/api/.venv"
setup_backend() {
  if [[ ! -x "$envdir/bin/python" ]]; then "$py" -m venv "$envdir"; fi
  if [[ ! -f "$envdir/.requirements" ]] || ! cmp -s "$root/apps/api/requirements.txt" "$envdir/.requirements"; then
    "$envdir/bin/python" -m pip install -r "$root/apps/api/requirements.txt"
    cp "$root/apps/api/requirements.txt" "$envdir/.requirements"
  fi
}
build_native() {
  xcodebuild -project "$root/apps/macos/FireWatch.xcodeproj" -scheme FireWatch -destination 'platform=macOS' \
    -derivedDataPath "$root/apps/macos/build/DerivedData" CODE_SIGNING_ALLOWED="${CODE_SIGNING_ALLOWED:-NO}" build
}
setup_workbench() {
  if [[ ! -f "$root/apps/web/node_modules/.firewatch-lock" ]] || ! cmp -s "$root/apps/web/package-lock.json" "$root/apps/web/node_modules/.firewatch-lock"; then
    npm --prefix "$root/apps/web" ci
    cp "$root/apps/web/package-lock.json" "$root/apps/web/node_modules/.firewatch-lock"
  fi
}
case "${1:-}" in
 backend) setup_backend; cd apps/api; exec "$envdir/bin/python" -m uvicorn server:app --host 127.0.0.1 --port "${FIREWATCH_PORT:-8765}" ;;
 web) setup_workbench; cd apps/web; exec npm run dev -- --open ;;
 build) setup_workbench; cd apps/web; exec npm run build ;;
 build-classic-web) cd apps/flutter; exec "$flutter_bin" build web --release --no-web-resources-cdn --base-href /classic/ ;;
 classic|classic-web) d=macos; [[ "$1" != classic-web ]] || d=chrome; cd apps/flutter; exec "$flutter_bin" run -d "$d" --dart-define="FIREWATCH_URL=${FIREWATCH_URL:-http://127.0.0.1:8765}" ;;
 native) build_native; export FIREWATCH_URL="${FIREWATCH_URL:-http://127.0.0.1:${FIREWATCH_PORT:-8765}}"; open "$root/apps/macos/build/DerivedData/Build/Products/Debug/FireWatch.app" ;;
 build-native) build_native ;;
 package-native) "$root/scripts/package_macos_embedded.sh" ;;
 test-native) (cd apps/macos && swift test) ;;
 test) setup_backend; (cd apps/api && FIREWATCH_TRACKING_DB=:memory: "$envdir/bin/python" -m unittest discover -v); setup_workbench; (cd apps/web && npm test && npm run build); (cd apps/flutter && "$flutter_bin" gen-l10n && "$flutter_bin" analyze && "$flutter_bin" test); (cd apps/macos && swift test); build_native ;;
 *) echo 'Usage: ./dev.sh {backend|web|build|build-classic-web|classic|classic-web|native|build-native|package-native|test-native|test}' >&2; exit 2 ;;
esac
