#!/usr/bin/env bash
# Tools/capture_screenshots_mac.sh — Sami macOS App Store screenshots
# (raw key "mac" in .local-screenshots.conf → APP_DESKTOP).
#
# THIS RIG DRIVES THE REAL DESKTOP. It launches a GUI app that takes focus
# once per scene (nine per locale) and screen-records that app's window. Run
# it only with the owner present, on an unlocked, awake display, from a
# terminal/host app that has Screen Recording permission (System Settings ›
# Privacy & Security › Screen Recording). It refuses to start otherwise.
#
# WHAT IT DOES
#   1. Builds the REAL Sami — Release, normal automatic signing — into a /tmp
#      DerivedData (or reuses SAMI_MAC_APP=/path/to/Sami.app).
#   2. Per locale × scene: launches the BUILT bundle in place (never a copy)
#      in its gated demo mode
#        -SamiScreenshotMode 1 -SamiScreenshotScene <scene> [-AppleLanguages (xx) -AppleLocale xx_YY]
#      under a fresh throwaway HOME, waits for its window, lets the scene
#      settle, composites ONLY that app's windows (main window + its sheet /
#      popovers, nothing else on screen) into a PNG via ScreenCaptureKit,
#      checks the pixel size against the Monkr design, and quits the app.
#   Scenes, in the live macOS listing's display order:
#        01-tasks 02-preview 03-compare 04-convert 05-tags 06-automation
#   Output: screenshots/mac/NN-<scene>.png            (en-US)
#           screenshots/mac/<locale>/NN-<scene>.png   (CAP_LOCALES / --locales)
#   Then:   ../../_shared/update-screenshots.sh --skip-capture --device mac
#
# WHY IT IS BUILT THIS WAY (2026-09-02 incident)
#   A previous rig ad-hoc-signed a COPY of the app and launched it 43 times.
#   Every keychain read of an item the installed Sami had written raised a
#   SecurityAgent dialog on the owner's desktop — a prompt storm. Two fixes:
#   • the app: screenshot mode never touches the keychain at all. The gate is
#     in the wrappers (KeychainManager, PassphraseManager, GrokAuthService,
#     LocalAPITokenStore, GitCredentialStore), not at call sites, and
#     screenshot mode never writes real conversations, heartbeats into the
#     dispatch registry, polls the dispatch queue or advertises on the LAN.
#   • the rig: it launches the built bundle in place, signed with the normal
#     Apple Development identity (same team as the installed app, so keychain
#     ACLs would match even if something slipped through), never copies or
#     re-signs it, and arms a PROMPT SENTINEL: from launch until quit it polls
#     for a SecurityAgent process/window (keychain), a coreautha window
#     (password/Touch ID) or a UserNotificationCenter window (TCC alert). If
#     one appears it kills the launched app, aborts, and names the locale and
#     scene — a prompt is a bug to fix, never something to click through.
#   The app is quit with SIGTERM, deliberately not an Apple-event `quit`: an
#   osascript quit would itself need an Automation consent dialog for the
#   host app, which is exactly the kind of prompt this rig must never raise.
#   Screenshot mode holds no state, so nothing is lost.
#
# BUILD RULES (owner's): /Applications/Xcode.app (the release Xcode — a beta toolchain
#   xcode-select points at yields an Sami.app with NO executable), Release,
#   -destination generic/platform=macOS, DerivedData under /tmp, no -sdk, no
#   -allowProvisioningUpdates (the Mac Team profile is already local), normal
#   CODE_SIGN_STYLE=Automatic with team 8ZVSPZYSVF — never
#   CODE_SIGNING_ALLOWED=NO. xcodebuild runs in the foreground with its output
#   in a LOG FILE (never piped); both the exit code AND `grep -c "error:"` on
#   the log are checked — exit 0 alone has lied in this repo.
#
# ISOLATION: Sami is sandboxed, so its container (~/Library/Containers/
#   com.blainemiller.Sami — preferences, caches, logs) is the REAL one whatever
#   HOME says; there is no separate profile to launch into. The guard against
#   real data is therefore in the app, not the environment: screenshot mode
#   stages canned data and never reads or writes real conversations, never
#   touches the keychain, never heartbeats into the dispatch registry, polls
#   the dispatch queue, advertises on the LAN, bumps the launch counter or
#   posts the passphrase notifications that clear caches. Each launch still
#   gets a fresh throwaway HOME for anything that honors $HOME (helper CLIs
#   the app spawns), and the rig verifies the process carries it. The process
#   is found by its exact executable path and signalled by PID, so the
#   owner's own Sami, if running, is never touched.
#
# USAGE
#   Tools/capture_screenshots_mac.sh                    # en-US (+ CAP_LOCALES)
#   CAP_LOCALES=big8 Tools/capture_screenshots_mac.sh   # en-US + the Big 8
#   --scenes 01-chat,06-api-settings   limit scenes (the NN- prefix is optional)
#   --locales en-US,de-DE              limit locales ("big8" expands)
#   --dry-run                          build, then list what would be captured
#   SAMI_MAC_APP=/path/Sami.app          reuse a Release build (skips xcodebuild)
#   SAMI_MAC_SETTLE=8                   seconds a scene settles before the grab
#   SAMI_MAC_DD=/tmp/sami-mac-shots-dd  DerivedData location
set -euo pipefail
cd "$(dirname "$0")/.."

# CAP_VM=1 (default) runs the capture in the QA VM (isolated: nothing launches, changes or is captured on this Mac and
# the owner's real Sami/container/keychain are never involved). CAP_VM=0 runs it on this Mac as before.
# See _shared/screenshots/capture-vm.sh.
CAP_VM="${CAP_VM:-1}"
# shellcheck disable=SC1091
source "../../_shared/screenshots/capture-lib.sh"
if [[ "$CAP_VM" == "1" ]] && ! type cap_vm_enable >/dev/null 2>&1; then
  echo "✗ CAP_VM=1 but the shared lib has no VM mode (merge _shared capture-vm.sh, or run with CAP_VM=0)" >&2; exit 1
fi
type cap_vm_enabled >/dev/null 2>&1 || cap_vm_enabled() { return 1; }

PROJECT="Sami.xcodeproj"
SCHEME="Sami"
BUNDLE_ID="com.blainemiller.Sami"
TEAM_ID="8ZVSPZYSVF"
DD="${SAMI_MAC_DD:-/tmp/sami-mac-shots-dd}"
SHOTS_HOME="/tmp/sami-mac-shots-home"
WORK="/tmp/sami-mac-shots-tmp"
OUT="${SAMI_SHOTS_OUT:-screenshots/mac}"   # SAMI_SHOTS_OUT: capture elsewhere (test runs)
MONKR="docs/appstore-screenshots/Sami-mac.monkr"
ALL_SCENES=(tasks preview compare convert tags automation)

# The pictures every scene works on are built per locale by
# Tools/screenshot_media.py — the same sample photographs and tagged videos
# the iPhone and iPad legs use, named in the language being captured, and for
# the same reason: what a shot shows is Sami's own work on real files.
SETTLE="${SAMI_MAC_SETTLE:-8}"
WINDOW_WAIT="${SAMI_MAC_WINDOW_WAIT:-$([[ "$CAP_VM" == "1" ]] && echo 60 || echo 30)}"   # the guest's first launch is slower

log()  { printf '• %s\n' "$*"; }
info() { printf '  %s\n' "$*"; }
fail() { printf '✗ %s\n' "$*" >&2; exit 1; }
usage() { sed -n '2,/^set -euo pipefail/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; }

# --- flags ---------------------------------------------------------------------
DRY_RUN=0; ONLY_SCENES=""; ONLY_LOCALES=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --scenes)  [[ $# -ge 2 ]] || fail "--scenes needs a value"; ONLY_SCENES="$2"; shift ;;
    --locales) [[ $# -ge 2 ]] || fail "--locales needs a value"; ONLY_LOCALES="$2"; shift ;;
    --dry-run) DRY_RUN=1 ;;
    -h|--help) usage; exit 0 ;;
    *) fail "unknown flag: $1 (try --help)" ;;
  esac
  shift
done

SCENES=()
if [[ -n "$ONLY_SCENES" ]]; then
  IFS=',' read -r -a wanted <<< "$ONLY_SCENES"
  for w in "${wanted[@]}"; do
    w="${w#[0-9][0-9]-}"
    found=0; for s in "${ALL_SCENES[@]}"; do [[ "$s" == "$w" ]] && found=1; done
    [[ $found == 1 ]] || fail "unknown scene '$w' (scenes: ${ALL_SCENES[*]})"
    SCENES+=("$w")
  done
else
  SCENES=("${ALL_SCENES[@]}")
fi
# Canonical NN for a scene: a limited run still writes 06-api-settings.png.
scene_index() {
  local i=1 s
  for s in "${ALL_SCENES[@]}"; do [[ "$s" == "$1" ]] && { printf '%02d' "$i"; return; }; i=$((i+1)); done
}

LOCALES=()
if [[ -n "$ONLY_LOCALES" ]]; then
  IFS=',' read -r -a wanted <<< "$ONLY_LOCALES"
  for w in "${wanted[@]}"; do
    if [[ "$w" == "big8" ]]; then
      for l in $CAP_BIG8_LOCALES; do LOCALES+=("$l"); done
    else
      [[ "$w" =~ ^[a-z]{2}(-[A-Z]{2})?$ || "$w" == "zh-Hans" || "$w" == "pt-BR" ]] || fail "'$w' is not an ASC locale id"
      LOCALES+=("$w")
    fi
  done
else
  LOCALES=(en-US)
  for l in $(cap_locales); do LOCALES+=("$l"); done
fi

# --- build (or reuse) ------------------------------------------------------------
if [[ -n "${SAMI_MAC_APP:-}" ]]; then
  APP="$SAMI_MAC_APP"
  log "Using existing build: $APP"
else
  mkdir -p "$DD"
  BUILD_LOG="$DD/build.log"
  log "Building $SCHEME (Release, macOS, automatic signing, team $TEAM_ID) → $DD"
  info "log: $BUILD_LOG"
  set +e
  # VM: the guest has no provisioning profile, so build UNSIGNED (no Apple account used) and run an ad-hoc copy there.
  if [[ "$CAP_VM" == "1" ]]; then SIGNARGS=(CODE_SIGNING_ALLOWED=NO); else SIGNARGS=(CODE_SIGN_STYLE=Automatic DEVELOPMENT_TEAM="$TEAM_ID"); fi
  DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild \
    -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
    -destination "generic/platform=macOS" -derivedDataPath "$DD" \
    -skipMacroValidation "${SIGNARGS[@]}" \
    build >"$BUILD_LOG" 2>&1
  BUILD_RC=$?
  set -e
  BUILD_ERRS=$(grep -c "error:" "$BUILD_LOG" || true)
  info "xcodebuild exit=$BUILD_RC, 'error:' lines=$BUILD_ERRS"
  if [[ $BUILD_RC -ne 0 || "$BUILD_ERRS" != "0" ]]; then
    grep -n "error:" "$BUILD_LOG" | head -20 >&2
    tail -30 "$BUILD_LOG" >&2
    fail "build failed (exit $BUILD_RC, $BUILD_ERRS error line(s))"
  fi
  APP="$DD/Build/Products/Release/Sami.app"
fi
[[ -x "$APP/Contents/MacOS/Sami" ]] || fail "$APP has no executable (built with the beta toolchain? see header)"
# LaunchServices starts the binary under its REAL path (/tmp is a symlink to
# /private/tmp), and the process is matched by that path — resolve it once.
APP=$(cd "$APP" && pwd -P)

# --- helpers (compiled once; sources embedded so the rig is self-contained) -----
mkdir -p "$WORK/bin" "$WORK/src"

cat > "$WORK/src/probe.swift" <<'SWIFT'
// probe — session/display state + Screen Recording preflight, one line of key=value.
import CoreGraphics
import Foundation
let d = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
let locked = (d["CGSSessionScreenIsLocked"] as? Int ?? 0) != 0
let asleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
let capture = CGPreflightScreenCaptureAccess()
var scale = 0.0
if let m = CGDisplayCopyDisplayMode(CGMainDisplayID()) { scale = Double(m.pixelWidth) / Double(m.width) }
print("locked=\(locked ? 1 : 0) asleep=\(asleep ? 1 : 0) capture=\(capture ? 1 : 0) scale=\(scale)")
SWIFT

cat > "$WORK/src/prompts.swift" <<'SWIFT'
// prompts — one line per on-screen window owned by a system consent-dialog
// process: SecurityAgent (keychain ACL/unlock), coreautha (password/Touch ID),
// UserNotificationCenter (TCC-style CFUserNotification alerts). Empty = clean.
import Cocoa
let owners: Set<String> = ["SecurityAgent", "SecurityAgentHelper", "coreautha", "UserNotificationCenter"]
let info = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
for w in info {
    let owner = w[kCGWindowOwnerName as String] as? String ?? ""
    guard owners.contains(owner) else { continue }
    let id = w[kCGWindowNumber as String] as? Int ?? 0
    let name = w[kCGWindowName as String] as? String ?? ""
    print("\(owner)#\(id)\(name.isEmpty ? "" : " \"\(name)\"")")
}
SWIFT

cat > "$WORK/src/capwin.swift" <<'SWIFT'
// capwin — ScreenCaptureKit grab of ONE app: every on-screen, layer-0 window
// owned by <pid> (its main window plus attached sheets and popovers) is
// composited and cropped to the largest window's frame at native pixel scale.
// Nothing else on screen is included — no desktop, no other app, no
// notification banner. Needs Screen Recording permission.
//   capwin <pid> <out.png>   → "<windowID> WxH windows=N"; exit 1 on failure
//   capwin <pid> --probe     → "<windowID>" once a window exists; exit 1 if none
import AppKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count == 3, let pid = pid_t(args[1]) else {
    FileHandle.standardError.write(Data("usage: capwin <pid> <out.png|--probe>\n".utf8)); exit(2)
}
func die(_ msg: String) -> Never {
    FileHandle.standardError.write(Data((msg + "\n").utf8)); exit(1)
}
Task {
    do {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let windows = content.windows.filter {
            $0.owningApplication?.processID == pid && $0.windowLayer == 0 && $0.isOnScreen
                && $0.frame.width > 1 && $0.frame.height > 1
        }
        guard let main = windows.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else {
            die("no on-screen window for pid \(pid)")
        }
        if args[2] == "--probe" { print(main.windowID); exit(0) }
        let center = CGPoint(x: main.frame.midX, y: main.frame.midY)
        guard let display = content.displays.first(where: { $0.frame.contains(center) }) ?? content.displays.first else {
            die("no display")
        }
        let filter = SCContentFilter(display: display, including: windows)
        let scale = CGFloat(filter.pointPixelScale)
        let cfg = SCStreamConfiguration()
        cfg.sourceRect = CGRect(x: main.frame.origin.x - display.frame.origin.x,
                                y: main.frame.origin.y - display.frame.origin.y,
                                width: main.frame.width, height: main.frame.height)
        cfg.width = Int((main.frame.width * scale).rounded())
        cfg.height = Int((main.frame.height * scale).rounded())
        cfg.scalesToFit = false
        cfg.showsCursor = false
        cfg.ignoreShadowsDisplay = true
        cfg.captureResolution = .best
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        let out = URL(fileURLWithPath: args[2])
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            die("cannot create \(out.path)")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { die("PNG write failed") }
        print("\(main.windowID) \(image.width)x\(image.height) windows=\(windows.count)")
        exit(0)
    } catch {
        die("capture failed: \(error)")
    }
}
dispatchMain()
SWIFT

cat > "$WORK/src/frameok.swift" <<'SWIFT'
// frameok <png> — exit 0 unless the frame is dead: almost nothing opaque, or
// >95 % near-black opaque pixels (a locked/asleep display, an undrawn window).
import CoreGraphics
import Foundation
import ImageIO
let a = CommandLine.arguments
guard a.count == 2,
      let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: a[1]) as CFURL, nil),
      let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { exit(2) }
let w = img.width, h = img.height
guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                          space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { exit(2) }
ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
let p = ctx.data!.bindMemory(to: UInt8.self, capacity: w * h * 4)
var dark = 0, opaque = 0
for i in stride(from: 0, to: w * h * 4, by: 4) where p[i + 3] > 8 {
    opaque += 1
    if (Int(p[i]) + Int(p[i + 1]) + Int(p[i + 2])) / 3 < 12 { dark += 1 }
}
exit(opaque > w * h / 2 && dark * 100 / max(opaque, 1) < 95 ? 0 : 1)
SWIFT

build_helper() {  # name
  local bin="$WORK/bin/$1" src="$WORK/src/$1.swift"
  if [[ ! -x "$bin" || "$0" -nt "$bin" ]]; then
    swiftc -O "$src" -o "$bin" >"$WORK/$1.swiftc.log" 2>&1 \
      || { cat "$WORK/$1.swiftc.log" >&2; fail "could not compile helper '$1'"; }
  fi
}
log "Compiling helpers (probe, prompts, capwin, frameok) → $WORK/bin"
if [[ "$CAP_VM" == "1" ]]; then build_helper frameok   # pure host-file check; the others run in the guest
else for h in probe prompts capwin frameok; do build_helper "$h"; done; fi
if [[ "$CAP_VM" == "1" ]]; then
  # Built on this Mac (compile only); from here on everything runs in the QA VM, holding its lock.
  cap_vm_enable
  APP=$(cap_vm_adhoc_copy "$APP" /tmp/sami-shots-adhoc/Sami.app); APP=$(cd "$APP" && pwd -P)
  # Helpers that query/drive the guest's desktop run THERE (wrappers keep the "$WORK/bin/<name>" calls working).
  for h in probe prompts capwin; do cap_vm_tool "$h" "$WORK/src/$h.swift" "$WORK/bin/$h"; done
  # kill/ps/pgrep act on the guest's pids, never this Mac's.
  kill()  { cap_vm_sh /bin/kill "$@"; }
  ps()    { cap_vm_sh /bin/ps "$@"; }
  pgrep() { cap_vm_sh /usr/bin/pgrep "$@"; }
fi

# --- preflight: unlocked, awake, 2×, Screen Recording, no dialog already up ----
preflight() {
  local st kv locked=0 asleep=0 capture=0 scale=0 problems=()
  st=$("$WORK/bin/probe")
  for kv in $st; do
    case "$kv" in
      locked=*) locked=${kv#*=} ;; asleep=*) asleep=${kv#*=} ;;
      capture=*) capture=${kv#*=} ;; scale=*) scale=${kv#*=} ;;
    esac
  done
  [[ "$locked" == "0" ]]  || problems+=("the screen is LOCKED — unlock it and re-run")
  [[ "$asleep" == "0" ]]  || problems+=("the display is ASLEEP — wake it and re-run")
  [[ "$capture" == "1" ]] || problems+=("Screen Recording is not granted for the app running this rig. Enable it in System Settings › Privacy & Security › Screen Recording (grant the terminal / host app), then relaunch that app and re-run.")
  [[ "$scale" == "2.0" ]] || problems+=("the main display is at ${scale}× — the Monkr design expects a 2× display (${EXPECT_W}×${EXPECT_H} raw)")
  if pgrep -x SecurityAgent >/dev/null 2>&1; then
    problems+=("a SecurityAgent (keychain dialog) process is already running — dismiss it first")
  fi
  local wins; wins=$("$WORK/bin/prompts" | tr '\n' ' ')
  [[ -z "${wins// /}" ]] || problems+=("a system consent dialog is already on screen: $wins")
  # Probe capture: a 4×4 pt corner, deleted at once — proves screencapture can
  # actually draw pixels (a locked screen fails with "could not create image").
  local probe="$WORK/probe.png"; rm -f "$probe"
  if ! screencapture -x -R0,0,4,4 "$probe" >/dev/null 2>&1 || [[ ! -s "$probe" ]]; then
    problems+=("probe capture failed (locked screen? Screen Recording grant?)")
  fi
  rm -f "$probe"
  if [[ ${#problems[@]} -gt 0 ]]; then
    for p in "${problems[@]}"; do printf '✗ %s\n' "$p" >&2; done
    [[ "$DRY_RUN" == "1" ]] && { info "(dry-run: continuing anyway)"; return 0; }
    exit 1
  fi
  info "display unlocked, awake, ${scale}×; Screen Recording granted; no consent dialog on screen"
}

# --- expected raw size: what the Monkr design embeds, and its canvas ---------
read -r CANVAS_W CANVAS_H EXPECT_W EXPECT_H < <(python3 - "$MONKR" <<'PY'
import base64, json, struct, sys
d = json.load(open(sys.argv[1]))
cs = d.get("canvasSize", {})
w = h = 0
try:
    head = base64.b64decode(d["sceneObjects"][0]["screenshotUrl"].split(",", 1)[1][:32])
    if head[:8] == b"\x89PNG\r\n\x1a\n":
        w, h = struct.unpack(">II", head[16:24])
except Exception:
    pass
print(cs.get("width", 0), cs.get("height", 0), w, h)
PY
)
if [[ "$EXPECT_W" == "0" ]]; then EXPECT_W=2080; EXPECT_H=1400; info "(Monkr design carries no embedded shot; assuming ${EXPECT_W}×${EXPECT_H})"; fi
case "${CANVAS_W}x${CANVAS_H}" in
  2880x1800|2560x1600) ;;
  *) fail "$MONKR canvas is ${CANVAS_W}×${CANVAS_H}; Mac App Store frames must be 2880×1800 or 2560×1600" ;;
esac
log "Design: $MONKR canvas ${CANVAS_W}×${CANVAS_H}, raw window ${EXPECT_W}×${EXPECT_H}"
preflight

if [[ "$CAP_VM" == "1" ]]; then
  info "VM: unsigned build, ad-hoc copy run in the guest (no real keychain/profile there)"
else
SIG=$(codesign -dv --verbose=2 "$APP" 2>&1 || true)
SIG_AUTH=$(printf '%s\n' "$SIG" | grep -m1 '^Authority=' | cut -d= -f2- || true)
SIG_TEAM=$(printf '%s\n' "$SIG" | grep -m1 '^TeamIdentifier=' | cut -d= -f2- || true)
info "signed: ${SIG_AUTH:-<none>} (team ${SIG_TEAM:-<none>})"
[[ "$SIG_TEAM" == "$TEAM_ID" ]] || fail "expected a team-$TEAM_ID signature, got '${SIG_TEAM:-none}' — ad-hoc/unsigned builds are what raise keychain prompts; never pass CODE_SIGNING_ALLOWED=NO"
APP_BID=$(defaults read "$APP/Contents/Info" CFBundleIdentifier 2>/dev/null || true)
[[ "$APP_BID" == "$BUNDLE_ID" ]] || fail "unexpected bundle id '$APP_BID' in $APP"
fi

# --- plan ------------------------------------------------------------------------
out_for() {  # locale scene
  local n; n=$(scene_index "$2")
  if [[ "$1" == "en-US" ]]; then printf '%s/%s-%s.png' "$OUT" "$n" "$2"; else printf '%s/%s/%s-%s.png' "$OUT" "$1" "$n" "$2"; fi
}
TOTAL=$(( ${#LOCALES[@]} * ${#SCENES[@]} ))
log "Plan: ${#LOCALES[@]} locale(s) × ${#SCENES[@]} scene(s) = $TOTAL capture(s)"
if [[ "$DRY_RUN" == "1" ]]; then
  for L in "${LOCALES[@]}"; do
    largs=""; [[ "$L" != "en-US" ]] && largs=" $(cap_locale_args "$L")"
    for S in "${SCENES[@]}"; do
      info "$(out_for "$L" "$S")  ←  open -n -a $APP --env HOME=$SHOTS_HOME --args -SamiScreenshotMode 1 -SamiScreenshotScene $S -NSRequiresAquaSystemAppearance 1$largs"
    done
  done
  log "Dry run — nothing launched, nothing captured."
  exit 0
fi

# --- run -------------------------------------------------------------------------
if [[ "$CAP_VM" == "1" ]]; then caffeinate -d -i -t 3600 >/dev/null 2>&1 & else caffeinate -d -i -w $$ & fi
PID=""; WID=""
kill_app() {
  [[ -n "${PID:-}" ]] || return 0
  if kill -0 "$PID" 2>/dev/null; then
    kill -TERM "$PID" 2>/dev/null || true
    local t=0
    while kill -0 "$PID" 2>/dev/null && [[ $t -lt 16 ]]; do sleep 0.5; t=$((t+1)); done
    if kill -0 "$PID" 2>/dev/null; then kill -KILL "$PID" 2>/dev/null || true; sleep 0.5; fi
  fi
  PID=""
}
trap 'kill_app' EXIT

sentinel() {  # prints offenders; exit 1 when a consent dialog is up
  # VM: the sentinel guards the owner's real keychain/TCC; the guest has none, and the capture-vm dismiss loop presses its
  # screen-recording consent, so a transient dialog there must not abort the run.
  [[ "$CAP_VM" == "1" ]] && return 0
  local hits=""
  pgrep -x SecurityAgent >/dev/null 2>&1 && hits="SecurityAgent process; "
  local wins; wins=$("$WORK/bin/prompts" | tr '\n' ' ')
  [[ -z "${wins// /}" ]] || hits+="window(s): $wins"
  [[ -z "$hits" ]] && return 0
  printf '%s' "$hits"; return 1
}
abort_prompt() {  # locale scene offenders
  {
    echo ""
    echo "✗ PROMPT SENTINEL: a system consent dialog appeared during $1 / $2 — $3"
    echo "  Killing the launched app and aborting. A keychain or TCC prompt in screenshot mode is a BUG"
    echo "  (screenshot mode must never ask for anything — the scenes read a folder in the container). Do not click through."
  } >&2
  kill_app
  exit 3
}
check_sentinel() { local hits; if ! hits=$(sentinel); then abort_prompt "$1" "$2" "$hits"; fi; }

precheck_display() {  # the owner may lock the screen mid-run
  local st; st=$("$WORK/bin/probe")
  case "$st" in *"locked=1"*|*"asleep=1"*) kill_app; fail "display locked/asleep mid-run ($st) — aborting" ;; esac
}

# Builds one locale's sample photographs and tagged videos into the work
# directory.
build_seeds() {  # locale
  python3 Tools/screenshot_media.py "$1" "$WORK/seeds/photos" "$WORK/seeds/tags" \
    || fail "could not build the $1 sample media"
}

# Where the app will actually look.
#
# Sami is sandboxed, and a sandboxed app's container is the real one whatever
# HOME says — the throwaway HOME hides preferences and caches, not the
# container. Seeding under $SHOTS_HOME put the pictures somewhere the app
# never looks, and every scene that reads them showed an empty folder.
SEEDED_DOCUMENTS="$HOME/Library/Containers/$BUNDLE_ID/Data/Documents/ScreenshotMedia"
SEEDED_TAGS="$HOME/Library/Containers/$BUNDLE_ID/Data/Documents/ScreenshotTagMedia"

# Replaced wholesale on every launch, so a scene never sees another locale's
# files (or what the convert scene wrote next to them).
seed_container() {
  if [[ "$CAP_VM" == "1" ]]; then
    # The GUEST's container (the owner's is never touched): ship the seeds, then copy them in there.
    local gseeds; gseeds=$(_cvm_push "$WORK/seeds")
    cap_vm_sh /bin/sh -c 'D="$HOME/Library/Containers/$1/Data/Documents"; rm -rf "$D/ScreenshotMedia" "$D/ScreenshotTagMedia"; mkdir -p "$D/ScreenshotMedia" "$D/ScreenshotTagMedia"; cp "$2"/photos/* "$D/ScreenshotMedia/"; cp "$2"/tags/* "$D/ScreenshotTagMedia/"' sh "$BUNDLE_ID" "$gseeds"
    return 0
  fi
  rm -rf "$SEEDED_DOCUMENTS" "$SEEDED_TAGS"
  mkdir -p "$SEEDED_DOCUMENTS" "$SEEDED_TAGS"
  cp "$WORK/seeds/photos"/* "$SEEDED_DOCUMENTS/"
  cp "$WORK/seeds/tags"/* "$SEEDED_TAGS/"
}

# The owner's own container is borrowed, so it is handed back.
unseed_container() {
  [[ "$CAP_VM" == "1" ]] && return 0   # the guest's copy is wiped with the guest's run; never rm the owner's container
  [[ "$SEEDED_DOCUMENTS" == *"/ScreenshotMedia" ]] && rm -rf "$SEEDED_DOCUMENTS"
  [[ "$SEEDED_TAGS" == *"/ScreenshotTagMedia" ]] && rm -rf "$SEEDED_TAGS"
  return 0
}
# One EXIT trap for both: a second `trap … EXIT` replaces the first, which
# had left a launched app running after a failed run. The status is kept.
trap 'rc=$?; kill_app; unseed_container; exit $rc' EXIT

launch_scene() {  # locale scene [locale-args…]
  local locale="$1" scene="$2"; shift 2
  rm -rf "$SHOTS_HOME"; mkdir -p "$SHOTS_HOME"
  seed_container
  # -NSRequiresAquaSystemAppearance 1 pins the Light appearance for this
  # launch only (the argument domain never persists), so the Mac set stays
  # coherent with the Light iPhone/iPad sets and the live listing whatever
  # the owner's system appearance is — the iOS rig pins the simulator alike.
  open -n -a "$APP" --env "HOME=$SHOTS_HOME" --args -SamiScreenshotMode 1 -SamiScreenshotScene "$scene" \
    -NSRequiresAquaSystemAppearance 1 "$@"
  local t=0
  PID=""
  while [[ -z "$PID" && $t -lt 40 ]]; do
    sleep 0.5; t=$((t+1))
    PID=$(pgrep -n -f "^$APP/Contents/MacOS/Sami" || true)
  done
  [[ -n "$PID" ]] || fail "$locale / $scene: the app did not start (open failed?)"
  if ! ps -p "$PID" -wwE -o command= 2>/dev/null | grep -q "HOME=$SHOTS_HOME"; then
    kill_app; fail "$locale / $scene: launched process is not running under $SHOTS_HOME — refusing to continue"
  fi
}

wait_window() {  # locale scene
  local t=0
  WID=""
  while [[ $t -lt $((WINDOW_WAIT * 2)) ]]; do
    check_sentinel "$1" "$2"
    kill -0 "$PID" 2>/dev/null || fail "$1 / $2: the app exited before showing a window"
    WID=$("$WORK/bin/capwin" "$PID" --probe 2>/dev/null || true)
    [[ -n "$WID" ]] && return 0
    sleep 0.5; t=$((t+1))
  done
  kill_app
  fail "$1 / $2: no window after ${WINDOW_WAIT}s — stuck before its window (a blocking dialog, or a crash)"
}

# How long a scene needs before it has anything to show. The ones that read
# the folder, measure it, and optimise a copy take far longer than the ones
# that only draw a list — captured at eight seconds they were a scanning
# animation and an empty sheet.
scene_settle() {  # scene
  case "$1" in
    compare) echo 45 ;;
    preview) echo 22 ;;
    convert|tags) echo 16 ;;
    *) echo "$SETTLE" ;;
  esac
}

settle() {  # locale scene — keep the sentinel armed while the scene settles
  local i=0 seconds
  seconds=$(scene_settle "$2")
  while [[ $i -lt $seconds ]]; do sleep 1; i=$((i+1)); check_sentinel "$1" "$2"; done
}

activate_app() {  # locale scene — make the launched instance key right before the grab
  # `open -a <bundle>` (no -n) re-activates the running instance through
  # LaunchServices: no Apple event from us, so no Automation consent dialog.
  # Without it the window is key on some launches and not on others (the
  # owner is at the machine), and the set mixes coloured and grey traffic
  # lights. If LaunchServices somehow started a second instance, kill it.
  open -a "$APP" 2>/dev/null || true
  sleep 1
  local extra
  for extra in $(pgrep -f "^$APP/Contents/MacOS/Sami" || true); do
    [[ "$extra" == "$PID" ]] || { kill -TERM "$extra" 2>/dev/null || true; }
  done
  check_sentinel "$1" "$2"
}

capture_window() {  # locale scene out
  local out="$3" tmp="$WORK/shot-$$-$RANDOM.png" res w h
  if ! res=$("$WORK/bin/capwin" "$PID" "$tmp" 2>"$WORK/capwin.err"); then
    kill_app; fail "$1 / $2: capture failed — $(cat "$WORK/capwin.err")"
  fi
  read -r w h < <(sips -g pixelWidth -g pixelHeight "$tmp" | awk '/pixel/{printf "%s ",$2} END{print ""}')
  if [[ "$w" != "$EXPECT_W" || "$h" != "$EXPECT_H" ]]; then
    rm -f "$tmp"; kill_app
    fail "$1 / $2: ${w}×${h}, expected ${EXPECT_W}×${EXPECT_H} — not written (window not sized for screenshot mode?)"
  fi
  if ! "$WORK/bin/frameok" "$tmp"; then rm -f "$tmp"; kill_app; fail "$1 / $2: blank/black frame — not written"; fi
  mkdir -p "$(dirname "$out")"; mv -f "$tmp" "$out"
  info "→ $out (${w}×${h}; $res)"
}

if [[ -z "$ONLY_SCENES" && -z "$ONLY_LOCALES" ]]; then
  # A full run starts from a clean directory so stale frames cannot survive;
  # a limited run only overwrites the frames it targets.
  rm -rf "$OUT"
fi
mkdir -p "$OUT"

DONE=0
for L in "${LOCALES[@]}"; do
  build_seeds "$L"
  LARGS=()
  [[ "$L" != "en-US" ]] && read -r -a LARGS <<< "$(cap_locale_args "$L")"
  log "$L → $(dirname "$(out_for "$L" "${SCENES[0]}")")"
  for S in "${SCENES[@]}"; do
    OUTFILE=$(out_for "$L" "$S")
    precheck_display
    launch_scene "$L" "$S" ${LARGS[@]+"${LARGS[@]}"}
    wait_window "$L" "$S"
    settle "$L" "$S"
    activate_app "$L" "$S"
    capture_window "$L" "$S" "$OUTFILE"
    check_sentinel "$L" "$S"
    kill_app
    DONE=$((DONE+1))
  done
done
# This tree lives in iCloud Drive, which leaves "<name> 2.png" conflict copies
# behind when a directory is replaced mid-sync — and the uploader would ship
# every PNG in a locale directory as a screenshot. Sweep them.
DUPES=$(find "$OUT" -name '* [0-9].png' -not -path '*/framed/*' -print)
if [[ -n "$DUPES" ]]; then
  printf '%s\n' "$DUPES" | sed 's/^/  ✂ removing iCloud duplicate: /'
  printf '%s\n' "$DUPES" | while IFS= read -r f; do rm -f "$f"; done
fi
RAW_COUNT=$(find "$OUT" -name '*.png' -not -path '*/framed/*' | wc -l | tr -d ' ')
log "Done: $DONE/$TOTAL captured ($RAW_COUNT raw PNG(s) under $OUT); sentinel saw no consent dialog on any launch"
