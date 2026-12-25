#!/bin/zsh
# Builds "Passwards Test.app": the Debug Mac app under its own bundle ID, with no
# iCloud, App Group or shared Keychain access, for trying features with a made-up
# account. See TestMode.swift. Usage: scripts/build-test-app.sh [output folder]
set -euo pipefail
cd "${0:A:h}/.."
OUT="${1:-build/test}"; mkdir -p "$OUT"; OUT="${OUT:A}"
APP="$OUT/Passwards Test.app"
ID=com.michael.passwards.uitest

xcodebuild -project Passwards.xcodeproj -scheme Passwards -configuration Debug \
  -destination platform=macOS -derivedDataPath "$OUT/DerivedData" \
  -onlyUsePackageVersionsFromResolvedFile CODE_SIGNING_ALLOWED=NO build > "$OUT/build.log" 2>&1 \
  || { grep -E "error:" "$OUT/build.log" | sort -u; exit 1; }

rm -rf "$APP"
ditto "$OUT/DerivedData/Build/Products/Debug/Passwards.app" "$APP"
rm -rf "$APP/Contents/PlugIns" "$APP/Contents/embedded.provisionprofile"
PLIST="$APP/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string $ID "$PLIST"
plutil -replace CFBundleName -string "Passwards Test" "$PLIST"
plutil -replace CFBundleDisplayName -string "Passwards Test" "$PLIST"
for lib in "$APP"/Contents/MacOS/*.dylib(N); do codesign --force --sign - "$lib"; done
codesign --force --sign - --entitlements scripts/PasswardsTest.entitlements "$APP"

# Refuse to hand over an app that could reach the real one's data.
ENT="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null)"
[[ "$ENT" == *app-sandbox* ]] || { echo "not sandboxed"; exit 1; }
[[ "$ENT" != *application-groups* && "$ENT" != *icloud* && "$ENT" != *keychain-access-groups* ]] \
  || { echo "has shared entitlements"; exit 1; }
[[ "$(plutil -extract CFBundleIdentifier raw "$PLIST")" == $ID ]] || { echo "wrong bundle ID"; exit 1; }
echo "$APP"
