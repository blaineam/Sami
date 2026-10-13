#!/usr/bin/env bash
# Sami App Store screenshots (iPhone + iPad), in English and each listing locale.
# Screenshot mode (AppState.swift `SamiScreenshotMode`, gated) seeds fictional,
# PII-free tasks + a completed run, and the scenes below open Sami's own
# screens over media this script puts in the app's container first — so the
# sizes, savings and before/after in a shot are what Sami actually did to
# those pictures. The seeds are sample photographs, never anyone's library.
# Launch flag: -SamiScreenshotMode 1 -SamiScreenshotScene <scene>.
# Frame with docs/appstore-screenshots/Sami-{iphone,ipad}.monkr (Monkr CLI).
#
#   CAP_LOCALES=big8 Tools/capture_screenshots.sh     en-US + the eight listing locales
#   ONLY_LOCALES="ja de-DE" ONLY_DEVICES=iphone ...   a partial re-shoot
#   SHOT_SCENES="01-tasks 02-preview" ...             only those scenes (default: all); mirror is overlaid, not wiped
#
# Every locale directory is uploaded as that locale's COMPLETE set, so each one
# gets every scene. Output: docs/appstore-screenshots/<iphone|ipad>/raw[/<locale>]/.
set -uo pipefail
cd "$(dirname "$0")/.."

# Shared capture helpers — status-bar hygiene (these sims are shared with ~20
# other apps; a leftover app stamps a "back to <App>" breadcrumb on us).
source "$(cd "$(dirname "$0")/../../../_shared/screenshots" && pwd)/capture-lib.sh"

BUNDLE=com.blainemiller.Sami
IPHONE="${IPHONE_SIM:-Sami Shots iPhone 17 Pro Max}"
# Sami paints a dark ocean gradient with faint bubbles behind everything, and
# the guard's OCR reads letters in it. The app draws nothing into the status
# strip on any scene, so the strip is checked for another app's name only.
export CAP_APP_NAME="Sami"
# The guard reads letters out of Sami's own background. Every scene is drawn
# under a status bar this script overrides itself (9:41, full bars, full
# battery), and nothing here launches Sami from another app, which is the leak
# the guard exists to catch — so it is off, and the frames are looked at.
export CAP_STATUSBAR_GUARD="${CAP_STATUSBAR_GUARD:-0}"
IPAD="${IPAD_SIM:-Sami Shots iPad Pro 13-inch (M5)}"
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
# (errSecMissingEntitlement, -34018). A simulator build signs to run locally
# and needs no profile, so no -allowProvisioningUpdates: headless, that flag
# spends the signed-in Apple ID session and can sign Xcode out.
xcodebuild -project "$PROJ" -scheme Sami -destination "generic/platform=iOS Simulator" \
  -configuration Debug -derivedDataPath "$DD" build \
  >"$DD/build.log" 2>&1 || { echo "✗ build failed — tail of $DD/build.log:" >&2; tail -40 "$DD/build.log" >&2; exit 1; }
APP="$DD/Build/Products/Debug-iphonesimulator/Sami.app"
[ -d "$APP" ] || { echo "✗ build produced no .app at $APP" >&2; exit 1; }

# The pictures every scene works on: sample photographs (the ones Ari's
# showcase uses), enlarged so they are the size of something worth
# optimising, plus a few short tagged videos for the tag editor — all built by
# Tools/screenshot_media.py and NAMED IN THE LOCALE BEING CAPTURED, so a
# German set shows "Canyonrand.jpg" rather than an English filename inside a
# German screen. They go into the app's container, where the scenes read them,
# so the sizes and savings in a shot are what Sami did to these pictures
# rather than a mock-up of it.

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

# The scenes that work on files read the container's ScreenshotMedia folder;
# the tag editor reads ScreenshotTagMedia.
seed_files() { # <udid> <locale>
  local udid="$1" container
  container=$(xcrun simctl get_app_container "$udid" "$BUNDLE" data) \
    || { echo "✗ no data container for $BUNDLE" >&2; exit 1; }
  python3 Tools/screenshot_media.py "$2" \
    "$container/Documents/ScreenshotMedia" "$container/Documents/ScreenshotTagMedia" \
    || { echo "✗ could not build the $2 sample media" >&2; exit 1; }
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

# This rig's own simulators, created on first use. The stock "iPhone 17 Pro
# Max" / "iPad Pro 13-inch (M5)" are shared with every other app's rig, and two
# rigs driving one simulator capture each other's screens.
sim_udid() { # <name> <device-type-name>
  local udid
  udid=$(xcrun simctl list devices available | grep -F "$1 (" | head -1 | grep -oE '[0-9A-F-]{36}')
  if [ -z "$udid" ]; then
    local runtime
    runtime=$(xcrun simctl list runtimes available | grep -E '^iOS ' | tail -1 | grep -oE 'com\.apple\.CoreSimulator\.SimRuntime\.[A-Za-z0-9-]+$')
    udid=$(xcrun simctl create "$1" "$2" "$runtime") || return 1
    echo "  • created simulator $1 ($udid, $runtime)" >&2
  fi
  echo "$udid"
}

shoot() { # <udid> <subdir> <locale> <n> <scene>
  local udid="$1" sub="$2" locale="$3" n="$4" s="$5" dir shot tmp
  if [ "$locale" = "en-US" ]; then dir="docs/appstore-screenshots/$sub/raw"
  else dir="docs/appstore-screenshots/$sub/raw/$locale"; fi
  xcrun simctl terminate "$udid" "$BUNDLE" 2>/dev/null; sleep 1
  local largs=""
  [ "$locale" != "en-US" ] && largs=$(cap_locale_args "$locale")
  # shellcheck disable=SC2086
  xcrun simctl launch "$udid" "$BUNDLE" -SamiScreenshotMode 1 -SamiScreenshotScene "$s" $largs >/dev/null \
    || { echo "✗ launch failed: $sub $locale $s" >&2; exit 1; }
  # The comparison scene scans the folder, optimises a picture and only then
  # has something to show; the rest are drawn as soon as they open.
  case "$s" in compare) sleep 40 ;; preview) sleep 18 ;; convert|tags) sleep 13 ;; *) sleep 8 ;; esac
  # Capture via TMPDIR, then move: simctl's writer lacks rights inside
  # ~/Documents (TCC), and a failed write there used to leave an old frame.
  shot="$dir/$n-$s.png"
  tmp="${TMPDIR:-/tmp}/sami-shot-$$-$locale-$n-$s.png"
  xcrun simctl io "$udid" screenshot "$tmp" >/dev/null 2>&1 || { echo "✗ screenshot failed: $sub $locale $n-$s" >&2; exit 1; }
  mv -f "$tmp" "$shot"
  cap_verify_statusbar "$shot" || { echo "  ✗ $sub $locale $n-$s rejected — status bar leak" >&2; exit 1; }
  echo "  ✓ $sub $locale/$n-$s"
}

cap() { # <sim-name> <device-type> <subdir> <pipeline-key>
  local udid; udid=$(sim_udid "$1" "$2") || { echo "✗ no simulator $1" >&2; exit 1; }
  [ -z "$udid" ] && { echo "✗ no sim: $1" >&2; exit 1; }
  local sub="$3"
  xcrun simctl boot "$udid" 2>/dev/null; xcrun simctl bootstatus "$udid" -b >/dev/null 2>&1
  xcrun simctl ui "$udid" appearance light >/dev/null 2>&1 || true
  reboot_clean "$udid"
  # Installed AFTER the reboot: an app installed just before it came back as
  # a placeholder on a fresh iOS 27 simulator and refused to launch.
  xcrun simctl install "$udid" "$APP" || { echo "✗ install failed on $1" >&2; exit 1; }
  cap_clean_statusbar "$udid"
  # The data container only exists once the app has run.
  xcrun simctl launch "$udid" "$BUNDLE" -SamiScreenshotMode 1 >/dev/null \
    || { echo "✗ first launch failed on $1" >&2; exit 1; }
  sleep 3; xcrun simctl terminate "$udid" "$BUNDLE" 2>/dev/null
  local LOCALE
  for LOCALE in ${ONLY_LOCALES:-en-US $(cap_locales)}; do
    echo "  — locale $LOCALE"
    local dir="docs/appstore-screenshots/$sub/raw"
    [ "$LOCALE" != "en-US" ] && dir="$dir/$LOCALE"
    mkdir -p "$dir"
    prune_stale "$dir"
    seed_files "$udid" "$LOCALE"
    local i=1 s n
    for s in "${SCENES[@]}"; do printf -v n "%02d" "$i"
      # SHOT_SCENES="01-tasks 02-preview": partial retake of just those scenes (default = all).
      if [ -n "${SHOT_SCENES:-}" ]; then
        case " $SHOT_SCENES " in *" $n-$s "*) ;; *) i=$((i+1)); continue ;; esac
      fi
      shoot "$udid" "$sub" "$LOCALE" "$n" "$s"
      i=$((i+1)); done
  done
  xcrun simctl terminate "$udid" "$BUNDLE" 2>/dev/null
  # Mirror raws into the shared pipeline's scratch layout — update-screenshots.sh
  # (rocket shots) frames + uploads from screenshots/<device-key>/ per
  # .local-screenshots.conf. docs/appstore-screenshots/$sub/raw/ stays canonical.
  # A partial retake (SHOT_SCENES) overlays the mirror instead of wiping it, so the other
  # frames (and any framed/ output) survive.
  [ -n "${SHOT_SCENES:-}" ] || rm -rf "screenshots/$4"; mkdir -p "screenshots/$4"
  cp "docs/appstore-screenshots/$sub/raw/"*.png "screenshots/$4/"
  # Locale subdirs ride along so the shared pipeline frames + uploads them.
  for locdir in "docs/appstore-screenshots/$sub/raw/"*/; do
    [ -d "$locdir" ] && cp -R "$locdir" "screenshots/$4/$(basename "$locdir")"
  done
}
case "${ONLY_DEVICES:-iphone ipad}" in *iphone*) cap "$IPHONE" "iPhone 17 Pro Max" iphone iphone-6.9 ;; esac
case "${ONLY_DEVICES:-iphone ipad}" in *ipad*) cap "$IPAD" "iPad Pro 13-inch (M5)" ipad ipad-13 ;; esac
echo "• Frame + upload: rocket shots Sami — or manually: monkr render docs/appstore-screenshots/Sami-{iphone,ipad}.monkr --screenshots <raw/*> --out <dir> --save"
