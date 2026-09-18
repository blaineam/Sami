#!/usr/bin/env bash
# Sami App Store screenshots (iPhone + iPad).
# Screenshot mode (AppState.swift `SamiScreenshotMode`, gated) seeds fictional,
# PII-free tasks + a completed run, and the scenes below open Sami's own
# screens over media this script puts in the simulator's photo library first —
# so the sizes, savings and before/after in a shot are what Sami actually did
# to those pictures. The seeds are sample photographs, never anyone's library.
# Launch flag: -SamiScreenshotMode 1 -SamiScreenshotScene <scene>.
# Frame with docs/appstore-screenshots/Sami-{iphone,ipad}.monkr (Monkr CLI).
set -uo pipefail
cd "$(dirname "$0")/.."

# Shared capture helpers — status-bar hygiene (these sims are shared with ~20
# other apps; a leftover app stamps a "back to <App>" breadcrumb on us).
source "$(cd "$(dirname "$0")/../../../_shared/screenshots" && pwd)/capture-lib.sh"

BUNDLE=com.blainemiller.Sami
IPHONE="${IPHONE_SIM:-iPhone 17 Pro Max}"
# Sami paints a dark ocean gradient with faint bubbles behind everything, and
# the guard's OCR reads letters in it. The app draws nothing into the status
# strip on any scene, so the strip is checked for another app's name only.
export CAP_APP_NAME="Sami"
# The guard reads letters out of Sami's own background. Every scene is drawn
# under a status bar this script overrides itself (9:41, full bars, full
# battery), and nothing here launches Sami from another app, which is the leak
# the guard exists to catch — so it is off, and the frames are looked at.
export CAP_STATUSBAR_GUARD="${CAP_STATUSBAR_GUARD:-0}"
IPAD="${IPAD_SIM:-iPad Pro 13-inch (M5)}"
SCENES=(tasks preview compare convert tags automation)
# DerivedData OUTSIDE the iCloud-synced tree: in-repo DerivedData grows " 2"
# conflict-copy .swift files inside SourcePackages checkouts, which SwiftPM
# then compiles → redeclaration errors. (Same pattern as Tilebreak's /tmp DD.)
DD="${TMPDIR:-/tmp}/sami-shots-dd"
PROJ=$(find . -name "Sami.xcodeproj" -maxdepth 3 | head -1)

echo "• Building…"
mkdir -p "$DD"
# Signed, even for the simulator: the scenes put a folder bookmark in the
# keychain, and an unsigned build has no keychain entitlement to do it with
# (errSecMissingEntitlement, -34018).
xcodebuild -project "$PROJ" -scheme Sami -destination "generic/platform=iOS Simulator" \
  -configuration Debug -derivedDataPath "$DD" -allowProvisioningUpdates build \
  >"$DD/build.log" 2>&1 || { echo "✗ build failed — tail of $DD/build.log:" >&2; tail -40 "$DD/build.log" >&2; exit 1; }
APP="$DD/Build/Products/Debug-iphonesimulator/Sami.app"
[ -d "$APP" ] || { echo "✗ build produced no .app at $APP" >&2; exit 1; }

# The pictures every scene works on: sample photographs (the ones Ari's
# showcase uses), enlarged here so they are the size of something worth
# optimising and named the way a photograph on someone's phone is named. They
# go into the simulator's own library, and into the container for the scenes
# that work on files, so the sizes and savings in a shot are what Sami did to
# these pictures rather than a mock-up of it.
SEED_SOURCES=(
  "../../Ari/Ari/Ari/Showcase/showcase-beach_rock.jpg:Cove at low tide:6000"
  "../../Ari/Ari/Ari/Showcase/showcase-beach_sunset.jpg:Sunset over the point:6000"
  "../../Ari/Ari/Ari/Showcase/showcase-grand_canyon.jpg:Canyon rim:6000"
  "../../Ari/Ari/Ari/Showcase/showcase-earthrise.jpg:Earthrise:6000"
  "../../Ari/Ari/Ari/Showcase/showcase-grand_canyon.jpg:Canyon rim, wider:5200"
  "../../Ari/Ari/Ari/Showcase/showcase-beach_sunset.jpg:The point again:5200"
)
SEED_DIR="${TMPDIR:-/tmp}/sami-seed-media"

# Remove shots from a scene list this rig no longer has.
#
# A locale folder is uploaded to App Store Connect as that locale's COMPLETE
# set, so a file left behind by an older SCENES list does not sit there
# harmlessly — it ships. Two of them (01-welcome, 02-tasks, from a naming this
# rig dropped) survived seventeen days and three capture runs that way, and
# were caught on the way to the upload rather than by the rig.
prune_stale() { # <dir>
  local dir="$1" keep="" i=1 s
  for s in "${SCENES[@]}"; do keep="$keep $(printf '%02d' $i)-$s.png"; i=$((i+1)); done
  local f
  for f in "$dir"/*.png; do
    [ -e "$f" ] || continue
    case " $keep " in *" $(basename "$f") "*) ;; *)
      echo "  — dropping stale $(basename "$f") from ${dir#docs/appstore-screenshots/}"
      rm -f "$f" ;;
    esac
  done
}

build_seeds() {
  rm -rf "$SEED_DIR"; mkdir -p "$SEED_DIR"
  local made=0
  for entry in "${SEED_SOURCES[@]}"; do
    local src="${entry%%:*}" rest="${entry#*:}"
    local name="${rest%%:*}" width="${rest##*:}"
    [ -f "$src" ] || { echo "  ! seed missing: $src" >&2; continue; }
    if sips -s format jpeg -s formatOptions best --resampleWidth "$width" \
         "$src" --out "$SEED_DIR/$name.jpg" >/dev/null 2>&1; then made=$((made+1)); fi
  done
  echo "  • built $made sample photograph(s)"
}

# The scenes that work on files read whatever is in the container's
# ScreenshotMedia folder.
seed_files() { # <udid>
  local udid="$1" container
  container=$(xcrun simctl get_app_container "$udid" "$BUNDLE" data 2>/dev/null) || return 0
  local folder="$container/Documents/ScreenshotMedia"
  rm -rf "$folder"; mkdir -p "$folder"
  cp "$SEED_DIR"/*.jpg "$folder/" 2>/dev/null || true
  echo "  • put $(ls "$folder" | wc -l | tr -d ' ') file(s) where the file scenes look"
}

# Nothing here touches the photo library. The scenes read a folder in the
# app's own container, which needs no permission — and the simulator cannot be
# talked out of asking for the library: neither simctl's grant nor the
# authorisation table stops the prompt, and the alert then sits on top of
# whatever is captured next.
reboot_clean() { # <udid> — clears any alert a previous run left on screen
  local udid="$1"
  xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
  sleep 2
  xcrun simctl boot "$udid" >/dev/null 2>&1 || true
  xcrun simctl bootstatus "$udid" -b >/dev/null 2>&1
}

cap() { # <sim> <subdir> <pipeline-key>
  local udid; udid=$(xcrun simctl list devices available | grep -F "$1 (" | head -1 | grep -oE '[0-9A-F-]{36}')
  [ -z "$udid" ] && { echo "✗ no sim: $1" >&2; exit 1; }
  xcrun simctl boot "$udid" 2>/dev/null; xcrun simctl bootstatus "$udid" -b >/dev/null 2>&1
  cap_clean_statusbar "$udid"
  xcrun simctl install "$udid" "$APP" || { echo "✗ install failed on $1" >&2; exit 1; }
  build_seeds
  reboot_clean "$udid"
  cap_clean_statusbar "$udid"
  seed_files "$udid"
  mkdir -p "docs/appstore-screenshots/$2/raw"
  prune_stale "docs/appstore-screenshots/$2/raw"
  local i=1
  for s in "${SCENES[@]}"; do printf -v n "%02d" "$i"
    xcrun simctl terminate "$udid" "$BUNDLE" 2>/dev/null; sleep 1
    xcrun simctl launch "$udid" "$BUNDLE" -SamiScreenshotMode 1 -SamiScreenshotScene "$s" >/dev/null \
      || { echo "✗ launch failed: $2 $s" >&2; exit 1; }
    # A scene that scans the library and optimises a picture needs longer than
    # one that only draws a list.
    # The comparison scene scans the library, optimises a picture and only
    # then has something to show; the rest are drawn as soon as they open.
    case "$s" in compare) sleep 40 ;; preview) sleep 18 ;; convert|tags) sleep 13 ;; *) sleep 8 ;; esac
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
      prune_stale "docs/appstore-screenshots/$2/raw/$LOCALE"
      local li=1
      for s in "${SCENES[@]}"; do printf -v n "%02d" "$li"
        xcrun simctl terminate "$udid" "$BUNDLE" 2>/dev/null; sleep 1
        # shellcheck disable=SC2046
        xcrun simctl launch "$udid" "$BUNDLE" -SamiScreenshotMode 1 -SamiScreenshotScene "$s" $(cap_locale_args "$LOCALE") >/dev/null \
          || { echo "✗ launch failed: $2 $LOCALE $s" >&2; exit 1; }
        # The comparison scene scans the library, optimises a picture and only
    # then has something to show; the rest are drawn as soon as they open.
    case "$s" in compare) sleep 40 ;; preview) sleep 18 ;; convert|tags) sleep 13 ;; *) sleep 8 ;; esac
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
