#!/usr/bin/env bash
# Sami App Store screenshots (iPhone + iPad).
# Screenshot mode (AppState.swift `SamiScreenshotMode`, gated) seeds fictional,
# PII-free tasks + a completed run and skips Photos/notification permissions.
# Launch flag: -SamiScreenshotMode 1 [-SamiScreenshotScene welcome|tasks].
# Frame with docs/appstore-screenshots/Sami-{iphone,ipad}.monkr (Monkr CLI).
set -uo pipefail
cd "$(dirname "$0")/.."

# Shared capture helpers — status-bar hygiene (these sims are shared with ~20
# other apps; a leftover app stamps a "back to <App>" breadcrumb on us).
source "$(cd "$(dirname "$0")/../../../_shared/screenshots" && pwd)/capture-lib.sh"

BUNDLE=com.blainemiller.Sami
IPHONE="${IPHONE_SIM:-iPhone 17 Pro Max}"
IPAD="${IPAD_SIM:-iPad Pro 13-inch (M5)}"
SCENES=(welcome tasks)
DD=.build-ios-shots
PROJ=$(find . -name "Sami.xcodeproj" -maxdepth 3 | head -1)

echo "• Building…"
xcodebuild -project "$PROJ" -scheme Sami -destination "generic/platform=iOS Simulator" \
  -configuration Debug -derivedDataPath "$DD" -allowProvisioningUpdates CODE_SIGNING_ALLOWED=NO build >/dev/null
APP="$DD/Build/Products/Debug-iphonesimulator/Sami.app"

cap() { # <sim> <subdir>
  local udid; udid=$(xcrun simctl list devices available | grep -F "$1 (" | head -1 | grep -oE '[0-9A-F-]{36}')
  [ -z "$udid" ] && { echo "  ✗ no sim: $1"; return; }
  xcrun simctl boot "$udid" 2>/dev/null; xcrun simctl bootstatus "$udid" -b >/dev/null 2>&1
  cap_clean_statusbar "$udid"
  xcrun simctl install "$udid" "$APP"
  mkdir -p "docs/appstore-screenshots/$2/raw"
  local i=1
  for s in "${SCENES[@]}"; do printf -v n "%02d" "$i"
    xcrun simctl terminate "$udid" "$BUNDLE" 2>/dev/null; sleep 1
    xcrun simctl launch "$udid" "$BUNDLE" -SamiScreenshotMode 1 -SamiScreenshotScene "$s" >/dev/null 2>&1
    sleep 6
    shot="docs/appstore-screenshots/$2/raw/$n-$s.png"
    xcrun simctl io "$udid" screenshot "$shot" 2>/dev/null \
      && { cap_verify_statusbar "$shot" || { echo "  ✗ $2 $n-$s rejected — status bar leak" >&2; exit 1; }; echo "  ✓ $2 $n-$s"; }
    i=$((i+1)); done
}
cap "$IPHONE" iphone
cap "$IPAD" ipad
echo "• Frame: monkr render docs/appstore-screenshots/Sami-{iphone,ipad}.monkr --screenshots <raw/*> --out <dir> --save"
