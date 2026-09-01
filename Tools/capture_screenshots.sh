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
# DerivedData OUTSIDE the iCloud-synced tree: in-repo DerivedData grows " 2"
# conflict-copy .swift files inside SourcePackages checkouts, which SwiftPM
# then compiles → redeclaration errors. (Same pattern as Tilebreak's /tmp DD.)
DD="${TMPDIR:-/tmp}/sami-shots-dd"
PROJ=$(find . -name "Sami.xcodeproj" -maxdepth 3 | head -1)

echo "• Building…"
mkdir -p "$DD"
xcodebuild -project "$PROJ" -scheme Sami -destination "generic/platform=iOS Simulator" \
  -configuration Debug -derivedDataPath "$DD" -allowProvisioningUpdates CODE_SIGNING_ALLOWED=NO build \
  >"$DD/build.log" 2>&1 || { echo "✗ build failed — tail of $DD/build.log:" >&2; tail -40 "$DD/build.log" >&2; exit 1; }
APP="$DD/Build/Products/Debug-iphonesimulator/Sami.app"
[ -d "$APP" ] || { echo "✗ build produced no .app at $APP" >&2; exit 1; }

cap() { # <sim> <subdir> <pipeline-key>
  local udid; udid=$(xcrun simctl list devices available | grep -F "$1 (" | head -1 | grep -oE '[0-9A-F-]{36}')
  [ -z "$udid" ] && { echo "✗ no sim: $1" >&2; exit 1; }
  xcrun simctl boot "$udid" 2>/dev/null; xcrun simctl bootstatus "$udid" -b >/dev/null 2>&1
  cap_clean_statusbar "$udid"
  xcrun simctl install "$udid" "$APP" || { echo "✗ install failed on $1" >&2; exit 1; }
  mkdir -p "docs/appstore-screenshots/$2/raw"
  local i=1
  for s in "${SCENES[@]}"; do printf -v n "%02d" "$i"
    xcrun simctl terminate "$udid" "$BUNDLE" 2>/dev/null; sleep 1
    xcrun simctl launch "$udid" "$BUNDLE" -SamiScreenshotMode 1 -SamiScreenshotScene "$s" >/dev/null \
      || { echo "✗ launch failed: $2 $s" >&2; exit 1; }
    sleep 6
    # Capture via TMPDIR, then move: simctl's writer may lack rights inside
    # ~/Documents (TCC/sandbox) even when this shell has them.
    shot="docs/appstore-screenshots/$2/raw/$n-$s.png"
    tmp="${TMPDIR:-/tmp}/sami-shot-$$-$n-$s.png"
    xcrun simctl io "$udid" screenshot "$tmp" || { echo "✗ screenshot failed: $2 $n-$s" >&2; exit 1; }
    mv -f "$tmp" "$shot"
    cap_verify_statusbar "$shot" || { echo "  ✗ $2 $n-$s rejected — status bar leak" >&2; exit 1; }
    echo "  ✓ $2 $n-$s"
    i=$((i+1)); done
  # Localized hero captures (CAP_LOCALES=big8) → <subdir>/raw/<locale>/ — the
  # OS 27 creative-asset variants embed these so each locale's banner shows
  # localized UI.
  if { [ "$2" = "iphone" ] || [ "$2" = "ipad" ]; } && [ -n "$(cap_locales)" ]; then
    for LOCALE in $(cap_locales); do
      echo "  — locale $LOCALE"
      mkdir -p "docs/appstore-screenshots/$2/raw/$LOCALE"
      local li=1
      for s in "${SCENES[@]}"; do printf -v n "%02d" "$li"
        xcrun simctl terminate "$udid" "$BUNDLE" 2>/dev/null; sleep 1
        # shellcheck disable=SC2046
        xcrun simctl launch "$udid" "$BUNDLE" -SamiScreenshotMode 1 -SamiScreenshotScene "$s" $(cap_locale_args "$LOCALE") >/dev/null \
          || { echo "✗ launch failed: $2 $LOCALE $s" >&2; exit 1; }
        sleep 6
        tmp="${TMPDIR:-/tmp}/sami-shot-$$-$LOCALE-$n.png"
        xcrun simctl io "$udid" screenshot "$tmp" || { echo "✗ screenshot failed: $2 $LOCALE $n-$s" >&2; exit 1; }
        mv -f "$tmp" "docs/appstore-screenshots/$2/raw/$LOCALE/$n-$s.png"
        echo "  ✓ $2 $LOCALE/$n-$s"
        li=$((li+1)); done
    done
  fi
  # Mirror raws into the shared pipeline's scratch layout — update-screenshots.sh
  # (rocket shots) frames + uploads from screenshots/<device-key>/ per
  # .local-screenshots.conf. docs/appstore-screenshots/$2/raw/ stays canonical.
  rm -rf "screenshots/$3"; mkdir -p "screenshots/$3"
  cp "docs/appstore-screenshots/$2/raw/"*.png "screenshots/$3/"
  # Locale subdirs ride along so the shared pipeline frames + uploads them.
  for locdir in "docs/appstore-screenshots/$2/raw/"*/; do
    [ -d "$locdir" ] && cp -R "$locdir" "screenshots/$3/$(basename "$locdir")"
  done
}
cap "$IPHONE" iphone iphone-6.9
cap "$IPAD" ipad ipad-13
echo "• Frame + upload: rocket shots Sami — or manually: monkr render docs/appstore-screenshots/Sami-{iphone,ipad}.monkr --screenshots <raw/*> --out <dir> --save"
