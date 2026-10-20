#!/bin/bash
#
# build-dmg.sh — build, Developer-ID-sign, notarize and staple "Sami Delete Helper" as a DMG.
#
#   Scripts/build-dmg.sh                    # full release: sign + notarize + staple
#   Scripts/build-dmg.sh --skip-notarize    # signed DMG only (no Apple credentials needed)
#
# Same pipeline as Blip's and Enter Space's helper DMGs: Developer ID signature with the
# hardened runtime, a styled Finder window, notarytool, then stapler.
#
# Env overrides:
#   DEVELOPER_ID_APP   signing identity (SHA-1 or name). Default: first "Developer ID Application".
#   NOTARY_PROFILE     notarytool keychain profile. Default: blip-notarize (team 8ZVSPZYSVF).
#   OUTPUT_DIR         where the DMG lands. Default: DeleteHelper/dist.
#
# Output: dist/Sami-Delete-Helper-<version>.dmg
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
cd "$HERE"

SKIP_NOTARIZE=false
for arg in "$@"; do
  case "$arg" in
    --skip-notarize) SKIP_NOTARIZE=true ;;
    -h|--help) sed -n 2,16p "$0"; exit 0 ;;
    *) echo "unknown option $arg" >&2; exit 64 ;;
  esac
done

VERSION="$(tr -d '[:space:]' < VERSION)"
APP_NAME="Sami Delete Helper"
VOLNAME="Sami Delete Helper"
NOTARY_PROFILE="${NOTARY_PROFILE:-blip-notarize}"
OUTPUT_DIR="${OUTPUT_DIR:-$HERE/dist}"
mkdir -p "$OUTPUT_DIR"; OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"
DMG_PATH="$OUTPUT_DIR/Sami-Delete-Helper-$VERSION.dmg"
SHARK_SVG="$HERE/../Sami/Sami.icon/Assets/sami.svg"

# Work in /tmp: Spotlight and iCloud add xattrs to bundles in synced folders.
WORK="$(mktemp -d /tmp/sami-delete-helper.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

# --- Preflight: the window styling drives Finder, which needs Automation permission --------
if ! osascript -e 'tell application "Finder" to get name of startup disk' >/dev/null 2>&1; then
  echo "ERROR: this shell may not control Finder (Apple Events -1743)."
  echo "  Run this script from Terminal, or allow it under System Settings -> Privacy & Security -> Automation -> Finder."
  exit 1
fi

# --- Signing identity (by hash: a renewal can leave two certs with the same name) ---------
if [[ -z "${DEVELOPER_ID_APP:-}" ]]; then
  DEVELOPER_ID_APP="$(security find-identity -v -p codesigning | grep "Developer ID Application" | head -1 | awk '{print $2}')"
fi
[[ -n "$DEVELOPER_ID_APP" ]] || { echo "ERROR: no Developer ID Application identity in the keychain"; exit 1; }
echo "=== Signing identity: $DEVELOPER_ID_APP"

# --- Icon + background --------------------------------------------------------------------
echo "=== Generating icon and DMG background"
swift Scripts/generate-assets.swift "$SHARK_SVG" "$WORK/assets"

# --- Build, bundle and sign the app -------------------------------------------------------
echo "=== Building $APP_NAME $VERSION (release, hardened runtime)"
SAMI_HELPER_ICON="$WORK/assets/AppIcon.icns" SAMI_HELPER_OUT="$WORK/products" \
  Scripts/build-helper.sh --hardened --sign "$DEVELOPER_ID_APP" --out "$WORK/products"
APP="$WORK/products/$APP_NAME.app"
xattr -cr "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
# Notarization rejects anything without the hardened runtime: check before uploading.
# (Capture first: `grep -q` closing the pipe early makes codesign fail under pipefail.)
SIG_INFO="$(codesign -dvv "$APP/Contents/MacOS/SamiDeleteHelper" 2>&1)"
[[ "$SIG_INFO" == *"flags="*"(runtime)"* ]] \
  || { echo "ERROR: helper is not signed with the hardened runtime"; echo "$SIG_INFO"; exit 1; }
# The shipping helper must not contain the QA allow-list.
if strings "$APP/Contents/MacOS/SamiDeleteHelper" | grep -q "sami.deletehelper.qahost"; then
  echo "ERROR: this build contains the QA client allow-list; refusing to package it"; exit 1
fi

# --- Styled DMG ---------------------------------------------------------------------------
echo "=== Creating DMG"
STAGE="$WORK/stage"; mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
RW="$WORK/rw.dmg"
if [[ -d "/Volumes/$VOLNAME" ]]; then diskutil unmount force "/Volumes/$VOLNAME" >/dev/null 2>&1 || true; sleep 1; fi
hdiutil create -srcfolder "$STAGE" -volname "$VOLNAME" -fs HFS+ -ov -format UDRW "$RW" >/dev/null
ATTACH="$(hdiutil attach -readwrite -noverify "$RW")"
DEVICE="$(echo "$ATTACH" | head -1 | awk '{print $1}')"
VOLUME="/Volumes/$VOLNAME"

# Finder alias for Applications (shows the real folder icon), then the background.
osascript -e "tell application \"Finder\" to make alias file to (path to applications folder) at POSIX file \"$VOLUME\" with properties {name:\"Applications\"}" >/dev/null 2>&1 \
  || ln -s /Applications "$VOLUME/Applications"
mkdir -p "$VOLUME/.background"
COPYFILE_DISABLE=1 cp "$WORK/assets/dmg-background.png" "$VOLUME/.background/background.png"
SetFile -a V "$VOLUME/.background" 2>/dev/null || true
# Volume icon: the app icon, so the mounted disk matches.
COPYFILE_DISABLE=1 cp "$WORK/assets/AppIcon.icns" "$VOLUME/.VolumeIcon.icns"
SetFile -a C "$VOLUME" 2>/dev/null || true
sleep 3

osascript <<APPLESCRIPT >/dev/null
tell application "Finder"
  tell disk "$VOLNAME"
    open
    delay 3
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set sidebar width of container window to 0
    set bounds of container window to {200, 200, 860, 600}
    set opts to icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 100
    set text size of opts to 12
    try
      set background picture of opts to file ".background:background.png"
    end try
    try
      set position of item "$APP_NAME.app" of container window to {145, 185}
    end try
    try
      set position of item "Applications" of container window to {515, 185}
    end try
    try
      set position of item ".background" of container window to {999, 999}
    end try
    close
    delay 2
    open
    delay 2
    close
  end tell
end tell
APPLESCRIPT
osascript -e 'tell application "Finder" to close every window' >/dev/null 2>&1 || true
sleep 3; sync; sync; sleep 2
diskutil unmount "$DEVICE" >/dev/null 2>&1 || diskutil unmount force "$DEVICE" >/dev/null 2>&1 || hdiutil detach "$DEVICE" -force >/dev/null 2>&1 || true
sleep 1
[[ -d "$VOLUME" ]] && { hdiutil detach "$DEVICE" -force >/dev/null 2>&1 || true; sleep 2; }

rm -f "$DMG_PATH"
hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -o "$DMG_PATH" >/dev/null
codesign --force --sign "$DEVELOPER_ID_APP" --timestamp "$DMG_PATH"
echo "DMG: $DMG_PATH ($(du -h "$DMG_PATH" | cut -f1))"

# --- Notarize + staple --------------------------------------------------------------------
if $SKIP_NOTARIZE; then
  echo "=== Skipping notarization (--skip-notarize)"
else
  echo "=== Submitting for notarization (profile: $NOTARY_PROFILE)"
  xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
  echo "=== Stapling"
  xcrun stapler staple "$DMG_PATH"
  xcrun stapler validate "$DMG_PATH"
  spctl --assess --type open --context context:primary-signature -v "$DMG_PATH" || true
fi

# Stable name for the portfolio site, where Sami's Settings links to it.
cp "$DMG_PATH" "$OUTPUT_DIR/delete-helper.dmg"

echo
echo "=== DONE: $DMG_PATH  (version $VERSION)"
echo "Publish: copy $OUTPUT_DIR/delete-helper.dmg to apps/sami/delete-helper.dmg in the portfolio repo and push."
