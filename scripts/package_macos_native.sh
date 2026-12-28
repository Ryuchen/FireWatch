#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
derived="$PWD/apps/macos/build/native"
configuration="${FIREWATCH_BUILD_CONFIGURATION:-Release}"
case "$configuration" in Debug|Release) ;; *) exit 2 ;; esac
package_options=(-onlyUsePackageVersionsFromResolvedFile)
if [[ -d apps/macos/.build/repositories ]]; then
  package_options+=(-packageCachePath "$PWD/apps/macos/.build")
fi
xcodebuild -project apps/macos/FireWatch.xcodeproj -scheme FireWatch \
  -configuration "$configuration" -destination 'platform=macOS' \
  -derivedDataPath "$derived" "${package_options[@]}" \
  CODE_SIGNING_ALLOWED=NO build
app="$derived/Build/Products/$configuration/FireWatch.app"
resources="$app/Contents/Resources"
test -x "$app/Contents/MacOS/FireWatch"
test "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = com.ryuchen.FireWatch.native
cp research-index/reports.json "$resources/reports.json"
if [[ -n "$(find "$app" \( -iname '*python*' -o -name backend -o -name '*.py' -o -name '*.pyc' -o -name node_modules -o -name '*.html' -o -name '*.js' -o -name '*.css' \) -print -quit)" ]]; then
  echo "Unexpected legacy files in native build" >&2
  exit 1
fi
codesign --force --sign - "$app"
codesign --verify --strict --deep "$app"
"$app/Contents/MacOS/FireWatch" --verify-workspace
if [[ "$configuration" == Release ]]; then
  release="$(plutil -extract FireWatchDisplayVersion raw "$app/Contents/Info.plist")"
  version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
  [[ "$release" == "v$version" || "$release" == "v$version("[a-z]")" ]]
  archive="$derived/FireWatch-$release-macOS.zip"
  ditto -c -k --sequesterRsrc --keepParent "$app" "$archive"
  unzip -tq "$archive"
  echo "$archive"
fi
echo "$app"
