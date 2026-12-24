#!/usr/bin/env bash
# Package the native macOS app with an embedded relocatable Python runtime and backend.
# Default output: apps/macos/build/embedded/Build/Products/Release/FireWatch.app (self-contained).
# Env overrides: FIREWATCH_BUILD_CONFIGURATION (default Release), FIREWATCH_PYTHON_URL, FIREWATCH_CACHE_DIR.
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"

configuration="${FIREWATCH_BUILD_CONFIGURATION:-Release}"
arch="$(uname -m)"
case "$arch" in
  arm64) python_arch="aarch64" ; default_cache="$repo_root/apps/macos/build/python-standalone" ;;
  x86_64) python_arch="x86_64" ; default_cache="$repo_root/apps/macos/build/python-standalone-x86_64" ;;
  *) echo "Unsupported architecture: $arch" >&2 ; exit 1 ;;
esac

python_url="${FIREWATCH_PYTHON_URL:-https://github.com/astral-sh/python-build-standalone/releases/download/20250517/cpython-3.13.3+20250517-${python_arch}-apple-darwin-install_only_stripped.tar.gz}"
cache_dir="${FIREWATCH_CACHE_DIR:-$default_cache}"
runtime_root="$cache_dir/python"
python_bin="$runtime_root/bin/python3.13"

mkdir -p "$cache_dir"
if [[ ! -x "$python_bin" ]]; then
  echo "[1/5] Downloading relocatable Python 3.13.3 runtime ($python_arch)…"
  curl -fL -o "$cache_dir/python.tar.gz" "$python_url"
  tar -xzf "$cache_dir/python.tar.gz" -C "$cache_dir"
  rm -f "$cache_dir/python.tar.gz"
else
  echo "[1/5] Using cached relocatable Python runtime at $runtime_root"
fi

echo "[2/5] Ensuring Python dependencies are installed into embedded runtime…"
"$python_bin" -m ensurepip --upgrade >/dev/null 2>&1 || true
"$python_bin" -m pip install --no-warn-script-location --no-cache-dir --upgrade pip >/dev/null 2>&1 || true
"$python_bin" -m pip install --no-warn-script-location --no-compile --no-cache-dir -r "$repo_root/apps/api/requirements.txt"

echo "[3/5] Staging backend source…"
staging="$repo_root/apps/macos/build/embedded-backend"
rm -rf "$staging"
mkdir -p "$staging/apps/api" "$staging/research-index"
for file in "$repo_root/apps/api/"*.py; do
  base="$(basename "$file")"
  case "$base" in
    test_*) continue ;;
  esac
  cp "$file" "$staging/apps/api/"
done
for pkg_dir in "$repo_root/apps/api/"*/; do
  if [[ -f "$pkg_dir/__init__.py" ]]; then
    pkg_name="$(basename "$pkg_dir")"
    cp -R "$pkg_dir" "$staging/apps/api/$pkg_name"
  fi
done
find "$staging/apps/api" -type d -name '__pycache__' -prune -exec rm -rf {} + 2>/dev/null || true
find "$staging/apps/api" -type f -name '*.pyc' -delete 2>/dev/null || true
cp "$repo_root/apps/api/Agent.md" "$staging/apps/api/"
cp "$repo_root/apps/api/requirements.txt" "$staging/apps/api/"
cp "$repo_root/research-index/reports.json" "$staging/research-index/"

echo "[4/5] Building macOS app ($configuration) with xcodebuild…"
derived_data="$repo_root/apps/macos/build/embedded"
xcodebuild -project "$repo_root/apps/macos/FireWatch.xcodeproj" \
  -scheme FireWatch \
  -configuration "$configuration" \
  -destination 'platform=macOS' \
  -derivedDataPath "$derived_data" \
  CODE_SIGNING_ALLOWED=NO \
  build

app="$derived_data/Build/Products/$configuration/FireWatch.app"
resources="$app/Contents/Resources"
if [[ ! -d "$app" ]]; then
  echo "Built app bundle not found at $app" >&2
  exit 1
fi

echo "[5/5] Injecting Python runtime and backend into app bundle…"
rm -rf "$resources/PythonRuntime" "$resources/backend"
cp -R "$runtime_root" "$resources/PythonRuntime"
mkdir -p "$resources/backend/apps" "$resources/backend/research-index"
cp -R "$staging/apps/api" "$resources/backend/apps/"
cp "$staging/research-index/reports.json" "$resources/backend/research-index/"

find "$resources/PythonRuntime" -type d -name __pycache__ -prune -exec rm -rf {} +
find "$resources/PythonRuntime" -type f -name '*.pyc' -delete

# Ad-hoc sign inner-to-outer (sandbox stays disabled per FireWatch.entitlements).
find "$resources/PythonRuntime" -type f \( -perm -111 -o -name '*.dylib' -o -name '*.so' \) -exec codesign --force --sign - {} \; >/dev/null 2>&1 || true
codesign --force --sign - "$app"

echo "Done: $app"
du -sh "$app"
