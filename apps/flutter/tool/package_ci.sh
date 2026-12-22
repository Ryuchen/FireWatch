#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=build/macos/Build/Products/Release/Firewatcher.app
test -s build/web/index.html
test -s build/web/main.dart.js
codesign --force --sign - --entitlements macos/Runner/Release.entitlements "$app"
codesign --verify --deep --strict "$app"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
ditto -c -k --keepParent --norsrc --noextattr "$app" "$out/Firewatcher-macOS.zip"
ditto -c -k --keepParent --norsrc --noextattr build/web "$out/Firewatcher-Web.zip"
ditto -x -k "$out/Firewatcher-macOS.zip" "$out/check"
codesign --verify --deep --strict "$out/check/Firewatcher.app"
unzip -tq "$out/Firewatcher-Web.zip"
(cd "$out" && shasum -a 256 ./*.zip > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
mkdir -p build/ci
cp "$out"/*.zip "$out/SHA256SUMS" build/ci/
