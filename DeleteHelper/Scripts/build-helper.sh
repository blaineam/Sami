#!/bin/bash
# Builds "Sami Delete Helper.app" (and, with --qa, SamiDeleteQAHost.app) from this package.
#
#   Scripts/build-helper.sh [--qa] [--hardened] [--sign "<identity>"] [--out <dir>]
#
# Default signing identity is the Apple Development certificate: a stable signature, so
# the Accessibility and Photos grants in a QA VM survive rebuilds. A release build for
# distribution is signed with "Developer ID Application: …" instead (hardened runtime,
# secure timestamp). --qa compiles the QA client into the allow-list; never ship that build.
set -euo pipefail
cd "$(dirname "$0")/.."

QA=0
HARDENED=0
IDENTITY="${SAMI_HELPER_IDENTITY:-Apple Development}"
OUT="${SAMI_HELPER_OUT:-$HOME/Library/Caches/SamiDeleteHelper/products}"
SCRATCH="${SAMI_HELPER_SCRATCH:-$HOME/Library/Caches/SamiDeleteHelper/build}"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --qa) QA=1 ;;
    --hardened) HARDENED=1 ;;
    --sign) IDENTITY="$2"; shift ;;
    --out) OUT="$2"; shift ;;
    *) echo "unknown option $1" >&2; exit 64 ;;
  esac
  shift
done

SWIFT_FLAGS=()
[[ $QA == 1 ]] && SWIFT_FLAGS+=(-Xswiftc -DQA_BUILD)
SIGN_FLAGS=(--force --sign "$IDENTITY")
# Release builds: hardened runtime + secure timestamp, which notarization requires. Matching the
# identity's name is not enough (callers may pass its SHA-1), so ask for it explicitly.
if [[ $HARDENED == 1 || "$IDENTITY" == Developer\ ID* ]]; then SIGN_FLAGS+=(--options runtime --timestamp); fi

PRODUCTS=(SamiDeleteHelper)
[[ $QA == 1 ]] && PRODUCTS+=(SamiDeleteQAHost)
for p in "${PRODUCTS[@]}"; do
  swift build -c release --scratch-path "$SCRATCH" ${SWIFT_FLAGS[@]+"${SWIFT_FLAGS[@]}"} --product "$p"
done
BIN="$(swift build -c release --scratch-path "$SCRATCH" --show-bin-path)"
mkdir -p "$OUT"

# ---- Sami Delete Helper.app ---------------------------------------------------
HELPER="$OUT/Sami Delete Helper.app"
LABEL="com.blainemiller.sami.deletehelper"
MACH="group.com.blainemiller.ReSpace.uploadledger.sami-delete-helper"
rm -rf "$HELPER"
mkdir -p "$HELPER/Contents/MacOS" "$HELPER/Contents/Library/LaunchAgents"
cp "$BIN/SamiDeleteHelper" "$HELPER/Contents/MacOS/SamiDeleteHelper"
VERSION="$(tr -d '[:space:]' < VERSION)"
ICON_KEY=""
if [[ -n "${SAMI_HELPER_ICON:-}" && -f "$SAMI_HELPER_ICON" ]]; then
  mkdir -p "$HELPER/Contents/Resources"
  cp "$SAMI_HELPER_ICON" "$HELPER/Contents/Resources/AppIcon.icns"
  ICON_KEY="<key>CFBundleIconFile</key><string>AppIcon</string>"
fi
cat > "$HELPER/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$LABEL</string>
<key>CFBundleName</key><string>Sami Delete Helper</string>
<key>CFBundleExecutable</key><string>SamiDeleteHelper</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
$ICON_KEY
<key>NSHumanReadableCopyright</key><string>© Blaine Miller</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
EOF
cat > "$HELPER/Contents/Library/LaunchAgents/$LABEL.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$LABEL</string>
<key>BundleProgram</key><string>Contents/MacOS/SamiDeleteHelper</string>
<key>MachServices</key><dict><key>$MACH</key><true/></dict>
<key>AssociatedBundleIdentifiers</key><array><string>$LABEL</string></array>
</dict></plist>
EOF
codesign "${SIGN_FLAGS[@]}" "$HELPER"
echo "built $HELPER"

# ---- QA host ------------------------------------------------------------------
if [[ $QA == 1 ]]; then
  HOST="$OUT/SamiDeleteQAHost.app"
  rm -rf "$HOST"
  mkdir -p "$HOST/Contents/MacOS"
  cp "$BIN/SamiDeleteQAHost" "$HOST/Contents/MacOS/SamiDeleteQAHost"
  cat > "$HOST/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.blainemiller.sami.deletehelper.qahost</string>
<key>CFBundleName</key><string>SamiDeleteQAHost</string>
<key>CFBundleExecutable</key><string>SamiDeleteQAHost</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSPhotoLibraryUsageDescription</key><string>QA only: creates and deletes throwaway test photos.</string>
<key>NSPhotoLibraryAddUsageDescription</key><string>QA only: creates throwaway test photos.</string>
</dict></plist>
EOF
  codesign "${SIGN_FLAGS[@]}" "$HOST"
  echo "built $HOST"
fi
