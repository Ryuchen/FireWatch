#!/usr/bin/env bash
# Smoke-test the self-contained macOS bundle by starting its embedded Python backend
# exactly the way BackendLauncher does and probing local-only API contracts.
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
configuration="${FIREWATCH_BUILD_CONFIGURATION:-Release}"
app="${1:-$repo_root/apps/macos/build/embedded/Build/Products/$configuration/FireWatch.app}"

resources="$app/Contents/Resources"
python_bin="$resources/PythonRuntime/bin/python3.13"
api_dir="$resources/backend/apps/api"

if [[ ! -x "$python_bin" || ! -f "$api_dir/server.py" ]]; then
  echo "Embedded runtime or backend missing in $app" >&2
  exit 1
fi

codesign --verify --deep --strict "$app"

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/fw-embedded-smoke.XXXXXX")"
backend_pid=""
cleanup() {
  if [[ -n "$backend_pid" ]] && kill -0 "$backend_pid" 2>/dev/null; then
    kill "$backend_pid" 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      kill -0 "$backend_pid" 2>/dev/null || break
      sleep 0.2
    done
    kill -9 "$backend_pid" 2>/dev/null || true
  fi
  if [[ -n "$backend_pid" ]]; then
    wait "$backend_pid" 2>/dev/null || true
  fi
  rm -rf "$tmp_dir"
}
trap cleanup EXIT

mkdir -p "$tmp_dir/data"
port="$("$python_bin" -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')"
base_url="http://127.0.0.1:$port"

launcher_py='import os, sys, time, threading
parent_pid = int(os.environ.get("FIREWATCH_PARENT_PID", "0"))
def watchdog():
    while True:
        time.sleep(2)
        if parent_pid <= 1:
            os._exit(0)
        try:
            os.kill(parent_pid, 0)
        except OSError:
            os._exit(0)
threading.Thread(target=watchdog, daemon=True).start()
import uvicorn
uvicorn.run("server:app", host="127.0.0.1", port=int(sys.argv[1]), log_level="info")'

echo "Starting embedded backend on $base_url (cwd: $api_dir)…"
(
  cd "$api_dir"
  FIREWATCH_PARENT_PID="$$" \
  FIREWATCH_TRACKING_DB="$tmp_dir/data/tracking.sqlite3" \
  FIREWATCH_MARKET_DB="$tmp_dir/data/market.sqlite3" \
  FIREWATCH_MODEL_CONFIG="$tmp_dir/data/model-settings.json" \
  FIREWATCH_CATALOG_AUTO=0 \
  PYTHONUNBUFFERED=1 \
  PYTHONDONTWRITEBYTECODE=1 \
  PYTHONNOUSERSITE=1 \
  HOME="$tmp_dir" \
  LANG=en_US.UTF-8 \
  exec "$python_bin" -c "$launcher_py" "$port" >"$tmp_dir/backend.log" 2>&1
) &
backend_pid=$!

healthy=0
for _ in $(seq 1 200); do
  if ! kill -0 "$backend_pid" 2>/dev/null; then
    break
  fi
  if "$python_bin" -c 'import sys, urllib.request; urllib.request.urlopen(sys.argv[1] + "/health", timeout=1).read()' "$base_url" >/dev/null 2>&1; then
    healthy=1
    break
  fi
  sleep 0.3
done

if [[ "$healthy" != "1" ]]; then
  echo "Embedded backend failed to become healthy. Log tail:" >&2
  tail -n 60 "$tmp_dir/backend.log" >&2 || true
  exit 1
fi

"$python_bin" - "$base_url" <<'PY'
import json
import sys
import urllib.request

base = sys.argv[1]

def fetch(path):
    with urllib.request.urlopen(base + path, timeout=15) as resp:
        assert resp.status == 200, (path, resp.status)
        return resp.read()

health = json.loads(fetch("/health"))
assert health.get("ok") is True, health

index = json.loads(fetch("/api/research-index?limit=1"))
assert index, "research index returned an empty payload"

agent_doc = fetch("/api/agent/Agent.md").decode("utf-8")
assert len(agent_doc) > 100, "Agent.md template was not bundled correctly"

session = json.loads(fetch("/api/identity/session"))
assert "accounts" in session or "user" in session, session

print("Embedded smoke test passed: /health, /api/research-index, /api/agent/Agent.md, /api/identity/session")
PY

codesign --verify --deep --strict "$app"
echo "Code signature still valid after backend run."
