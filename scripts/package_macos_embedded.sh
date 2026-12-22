#!/usr/bin/env bash
# Package the native macOS app with an embedded relocatable Python runtime and backend.
# Output: apps/macos/build/embedded/Build/Products/Debug/FireWatch.app (self-contained)
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"

python_url="https://github.com/astral-sh/python-build-standalone/releases/download/20250517/cpython-3.13.3+20250517-aarch64-apple-darwin-install_only_stripped.tar.gz"
cache_dir="$repo_root/apps/macos/build/python-standalone"
runtime_root="$cache_dir/python"
python_bin="$runtime_root/bin/python3.13"

mkdir -p "$cache_dir"
if [[ ! -x "$python_bin" ]]; then
  echo "[1/5] Downloading relocatable Python 3.13.3 runtime…"
  curl -L -o "$cache_dir/python.tar.gz" "$python_url"
  tar -xzf "$cache_dir/python.tar.gz" -C "$cache_dir"
fi

echo "[2/5] Ensuring Python dependencies are installed into embedded runtime…"
"$python_bin" -m ensurepip --upgrade >/dev/null 2>&1 || true
"$python_bin" -m pip install --no-warn-script-location --upgrade pip >/dev/null 2>&1 || true
"$python_bin" -m pip install --no-warn-script-location -r "$repo_root/apps/api/requirements.txt"

echo "[3/5] Staging backend source…"
staging="$repo_root/apps/macos/build/embedded-backend"
rm -rf "$staging"
mkdir -p "$staging/apps/api" "$staging/research-index"
cp "$repo_root/apps/api/"*.py "$staging/apps/api/"
cp "$repo_root/apps/api/Agent.md" "$staging/apps/api/"
cp "$repo_root/apps/api/requirements.txt" "$staging/apps/api/"
cp "$repo_root/research-index/reports.json" "$staging/research-index/"

echo "[4/5] Building macOS app with xcodebuild…"
derived_data="$repo_root/apps/macos/build/embedded"
xcodebuild -project "$repo_root/apps/macos/FireWatch.xcodeproj" \
  -scheme FireWatch \
  -configuration Debug \
  -destination 'platform=macOS' \
  -derivedDataPath "$derived_data" \
  CODE_SIGNING_ALLOWED=NO \
  build

app="$derived_data/Build/Products/Debug/FireWatch.app"
resources="$app/Contents/Resources"

echo "[5/5] Injecting Python runtime and backend into app bundle…"
rm -rf "$resources/PythonRuntime" "$resources/backend"
cp -R "$runtime_root" "$resources/PythonRuntime"
mkdir -p "$resources/backend/apps" "$resources/backend/research-index"
cp -R "$staging/apps/api" "$resources/backend/apps/"
cp "$staging/research-index/reports.json" "$resources/backend/research-index/"

# Ad-hoc re-sign the bundle (inner-to-outer).
find "$resources/PythonRuntime" -type f \( -perm -111 -o -name '*.dylib' -o -name '*.so' \) -exec codesign --force --sign - {} \; 2>/dev/null || true
codesign --force --deep --sign - "$app"

echo "Done: $app"
du -sh "$app"
