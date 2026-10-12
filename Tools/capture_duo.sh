#!/usr/bin/env bash
#
# Captures Sami on the iPhone Duo: the COVER panel (1398x2034) and the INNER panel
# (2853x2007 landscape when unfolded) — App Store slot APP_IPHONE_DUO.
#
# Mirrors the iPhone leg of Tools/capture_screenshots.sh (same scenes, same gated PII-free
# screenshot mode: -SamiScreenshotMode 1 -SamiScreenshotScene <scene>, same sample media built
# by Tools/screenshot_media.py into the app container, same per-scene settle times). Each scene
# is shot ONCE, on the panel DUO_PLAN in .local-screenshots.conf assigns it (opened = inner,
# folded = cover). iPad and Mac legs are not part of this rig.
#
# PRECONDITION: two booted iPhone Duo simulators, one folded (cover live) and one unfolded
# (inner live). A fresh boot always comes up folded and the fold cannot be scripted, so unfold
# one in Xcode's device hub once; this script never boots, reboots or shuts a Duo sim down
# (that would drop the posture). See _shared/screenshots/capture-lib.sh (cap_duo_*).
#
# Differences from the iPhone rig: no reboot_clean (a reboot drops the posture), no dedicated
# "Sami Shots" simulator, and per-language shots use launch arguments only (-AppleLanguages /
# -AppleLocale) — never a system-language change.
#
# SIGNED BUILD: the scenes put a folder bookmark in the keychain, which an unsigned build
# cannot do (errSecMissingEntitlement -34018). cap_duo_prepare hardcodes CODE_SIGNING_ALLOWED=NO,
# so this script does its own prep: signed simulator build, no -allowProvisioningUpdates (headless,
# that flag spends the signed-in Apple ID session), no forced -sdk (SDKROOT=auto, as the iPhone rig).
#
# Output: screenshots/iphone-duo-cover/ and screenshots/iphone-duo-inner/
#         (+ <locale>/ subdirs when CAP_LOCALES is set — launch arguments only).
# Env:    CAP_SKIP_CLEAN=1   keep existing frames (e.g. to add one locale without wiping others)
#         SAMI_SHOTS_SCENES="tags automation"   re-shoot only those scenes
# Usage:  ./Tools/capture_duo.sh
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_ROOT"

# Walk up to the Apps root (the fixed depth breaks inside a git worktree).
_d="$PROJECT_ROOT"
while [ "$_d" != "/" ]; do
    [ -d "$_d/_shared/screenshots" ] && break
    _d="$(dirname "$_d")"
done
# shellcheck disable=SC1091
source "$_d/_shared/screenshots/capture-lib.sh"

BUNDLE_ID="com.blainemiller.Sami"
MODE_FLAG="SamiScreenshotMode"
ROUTE_FLAG="SamiScreenshotScene"
# Same as the iPhone rig: the strip is checked for another app's name only, and the guard
# (which OCRs Sami's own ocean-gradient background) stays off unless asked for.
export CAP_APP_NAME="Sami"
export CAP_STATUSBAR_GUARD="${CAP_STATUSBAR_GUARD:-0}"
export CAP_STATUSBAR_STRIP=0.032   # wide panels: keep the OCR leak band shallow
OUT_DIR="$PROJECT_ROOT/screenshots"
DERIVED="$HOME/Library/Developer/Xcode/DerivedData/sami-shots-duo"

# scene|file — identical to SCENES in capture_screenshots.sh (numbered in that order)
SCENES=(
  "tasks|01-tasks.png"
  "preview|02-preview.png"
  "compare|03-compare.png"
  "convert|04-convert.png"
  "tags|05-tags.png"
  "automation|06-automation.png"
)

# The plan (DUO_PLAN=(01:inner 02:cover ...)) lives in .local-screenshots.conf.
# shellcheck disable=SC1091
source "$PROJECT_ROOT/.local-screenshots.conf"
plan_posture() { local e; for e in "${DUO_PLAN[@]}"; do [ "${e%%:*}" = "$1" ] && { echo "${e##*:}"; return; }; done; }

scene_wanted() {
    [ -z "${SAMI_SHOTS_SCENES:-}" ] && return 0
    case " $SAMI_SHOTS_SCENES " in *" $1 "*) return 0 ;; esac
    return 1
}

# ── Resolve both Duo sims (never boots anything) ───────────────────────────────────
cap_duo_sim_for cover >/dev/null || exit 1
cap_duo_sim_for inner >/dev/null || exit 1
echo "  Duo cover=$DUO_COVER_UDID inner=$DUO_INNER_UDID"
for u in "$DUO_COVER_UDID" "$DUO_INNER_UDID"; do
    xcrun simctl ui "$u" appearance light >/dev/null 2>&1 || true
    cap_clean_statusbar "$u" "$BUNDLE_ID"
done

# ── Signed build, installed fresh on both panels ────────────────────────────────────
PROJ="$(find . -maxdepth 3 -name "Sami.xcodeproj" | head -1)"
mkdir -p "$DERIVED"
echo "  Building Sami (signed)…"
if ! xcodebuild -project "$PROJ" -scheme Sami \
    -destination "platform=iOS Simulator,id=$DUO_COVER_UDID" -configuration Debug \
    -derivedDataPath "$DERIVED" build >"$DERIVED/build.log" 2>&1; then
    echo "  build failed; tail of log:" >&2; tail -40 "$DERIVED/build.log" >&2; exit 1
fi
APP="$DERIVED/Build/Products/Debug-iphonesimulator/Sami.app"
[ -d "$APP" ] || { echo "  no .app at $APP" >&2; exit 1; }
for u in "$DUO_COVER_UDID" "$DUO_INNER_UDID"; do
    xcrun simctl terminate "$u" "$BUNDLE_ID" >/dev/null 2>&1 || true
    xcrun simctl uninstall "$u" "$BUNDLE_ID" >/dev/null 2>&1 || true
    xcrun simctl install "$u" "$APP"
done

if [ -z "${CAP_SKIP_CLEAN:-}" ] && [ -z "${SAMI_SHOTS_SCENES:-}" ]; then
    for POSTURE in cover inner; do rm -rf "${OUT_DIR:?}/iphone-duo-$POSTURE"; done
fi
for POSTURE in cover inner; do mkdir -p "$OUT_DIR/iphone-duo-$POSTURE"; done

# The data container only exists once the app has run: warm-up launch on each panel.
for POSTURE in cover inner; do
    U="$(cap_duo_udid "$POSTURE")"
    xcrun simctl launch "$U" "$BUNDLE_ID" "-$MODE_FLAG" 1 >/dev/null 2>&1 || true
    sleep 4
    xcrun simctl terminate "$U" "$BUNDLE_ID" >/dev/null 2>&1 || true
done

# The scenes read sample media from the app's own container (no photo-library access); names
# are in the locale being captured, as in the iPhone rig.
seed_files() {  # seed_files <udid> <locale>
    local udid="$1" container
    container="$(xcrun simctl get_app_container "$udid" "$BUNDLE_ID" data)" \
        || { echo "  ✗ no data container for $BUNDLE_ID on $udid" >&2; exit 1; }
    python3 Tools/screenshot_media.py "$2" \
        "$container/Documents/ScreenshotMedia" "$container/Documents/ScreenshotTagMedia" \
        || { echo "  ✗ could not build the $2 sample media" >&2; exit 1; }
}

capture_locale() {  # capture_locale <locale or "" for the English base>
    local locale="$1" entry sc file nn posture udid dir settle p
    local largs=()
    # shellcheck disable=SC2207
    [ -n "$locale" ] && largs=($(cap_locale_args "$locale"))
    echo "  — ${locale:-en-US}"
    for p in cover inner; do seed_files "$(cap_duo_udid "$p")" "${locale:-en-US}"; done
    for entry in "${SCENES[@]}"; do
        sc="${entry%%|*}"; file="${entry#*|}"
        scene_wanted "$sc" || continue
        nn="${file%%-*}"; posture="$(plan_posture "$nn")"
        [ -n "$posture" ] || { echo "  ✗ $file is not in DUO_PLAN" >&2; return 1; }
        udid="$(cap_duo_udid "$posture")"
        dir="$OUT_DIR/iphone-duo-$posture"; [ -n "$locale" ] && dir="$dir/$locale"; mkdir -p "$dir"
        cap_terminate_foreign "$udid" "$BUNDLE_ID"
        xcrun simctl terminate "$udid" "$BUNDLE_ID" >/dev/null 2>&1 || true
        sleep 1
        xcrun simctl launch "$udid" "$BUNDLE_ID" "-$MODE_FLAG" 1 "-$ROUTE_FLAG" "$sc" \
            ${largs[@]+"${largs[@]}"} >/dev/null
        # The comparison scene scans the folder, optimises a picture and only then has
        # something to show; the rest are drawn as soon as they open (same as the iPhone rig).
        case "$sc" in compare) settle=40 ;; preview) settle=18 ;; convert|tags) settle=13 ;; *) settle=8 ;; esac
        cap_duo_shot "$posture" "$dir/$file" "$settle"
        echo "  iphone-duo-$posture/${locale:+$locale/}$file"
    done
}

capture_locale ""
# Localized sets (CAP_LOCALES=big8 or a space list): launch arguments only — a system-language
# change needs a reboot, which would drop the unfolded posture.
for LOCALE in $(cap_locales); do capture_locale "$LOCALE"; done

for POSTURE in cover inner; do
    U="$(cap_duo_udid "$POSTURE")"
    xcrun simctl terminate "$U" "$BUNDLE_ID" >/dev/null 2>&1 || true
done
echo "✓ Duo captures: $OUT_DIR/iphone-duo-{cover,inner}"
