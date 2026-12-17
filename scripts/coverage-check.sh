#!/usr/bin/env bash
#
# Sami app-logic coverage gate (ratchet).
#
# Runs the hermetic unit suite (SamiTests — no UI tests) with code coverage
# enabled, computes APP-LOGIC line coverage, and FAILS (exit 1) if it drops
# below MIN_COVERAGE. Raise MIN_COVERAGE as coverage grows; never lower it.
#
# APP-LOGIC coverage = covered/executable lines over all non-test targets,
# deduplicated per source file, MINUS the explicit exclusions below.
# Exclusions are explicit by design — never silent:
#   - test bundles (SamiTests.xctest, SamiUITests.xctest)
#   - Sami/Views/: SwiftUI view bodies. Their only
#     coverage comes incidentally from the test HOST app launching
#     (WelcomeView reads 92% just because the host shows the welcome
#     screen), which is nondeterministic run-to-run — unusable under a
#     ratchet, and view bodies aren't unit-testable logic
#   - Sami/Suite/SamiPaywall.swift: the Miller Suite paywall, a SwiftUI view body like the ones in Views/ (the plan, trial and
#     renewal logic is in the MillerSuite package, which has its own tests)
#   - Sami/App/ (SamiApp, AppState): app shell — scene graph, Photos
#     authorization wiring, executor orchestration; same host-launch-only,
#     nondeterministic coverage problem
#   - Sami/Intents/SamiShortcuts.swift: declarative AppShortcuts phrase
#     list — no branching logic; Siri-exercised, not unit-testable
#   - Sami/Helpers/AppStoreRatingManager.swift: StoreKit prompt +
#     UserDefaults.standard singleton — not hermetically testable
#   - Sami/Services/, EXCEPT the files listed in INCLUDE below:
#     Photos/AVFoundation/encoder-bound optimizer internals and
#     system-framework monitors — PhotosService (PHPhotoLibrary),
#     ImageOptimizer/VideoOptimizer/VideoSampleOptimizer (CoreImage/
#     AVAssetWriter/encoder binaries), FolderWatcher/RemoteFileCoordinator/
#     WatchedFoldersManager (File Provider, macOS-only sync),
#     CloudStatsService (CloudKit), NotificationService
#     (UNUserNotificationCenter), AutomationScheduler (BGTaskScheduler).
#     The protocol seams above them (SamiIntentServices mocks) ARE gated
#     via the intent suites.
#   - INCLUDED back from Services/ because they now have hermetic tests on
#     temp folders, isolated Keychain services/defaults suites and
#     in-memory stores: FolderService, BackupService, PDFOptimizer,
#     RunConditions, VolumeInfo, ShortcutTaskQueue. (OptimizedAssetStore,
#     in Models/, is no longer excluded either.)
#   - generated code (*/DerivedSources/*, *GeneratedAssetSymbols*)
#
# Skips cleanly (exit 0) when no iOS simulator runtime is available, so an
# archive-only Xcode Cloud workflow stays green.
#
# Env:
#   MIN_COVERAGE   gate threshold, integer percent (default: ratchet below)

set -euo pipefail

# On the owner's Mac the simulator gate runs in the silent Tart guest, never on the host:
# gate-in-guest (~/.local/bin) syncs this repo to the guest and re-runs this very script there.
# GATE_LOCAL=1 forces a local run; CI / machines without the helper run locally as before.
if [[ -z "${GATE_IN_GUEST:-}" && -z "${GATE_LOCAL:-}" && -x "$HOME/.local/bin/gate-in-guest" ]]; then
  exec "$HOME/.local/bin/gate-in-guest" "$0" "$@"
fi

# ── The ratchet. Only raise, never lower. ──
# Measured 52.71% app-logic on 2026-06-11 (after CoreLogicTests added filter
# matching, UTI mapping, config mapping, legacy decoding, and result math).
# Measured 72.98% (2758/3779 lines, 19 files) on 2026-10-05, after the
# folder-safety, persistence, store, optimizer, execution-engine and
# automation suites landed and FolderService, BackupService, PDFOptimizer,
# RunConditions, VolumeInfo, ShortcutTaskQueue and OptimizedAssetStore were
# brought into the measured set. MIN sits ~3% under the measurement to
# absorb host-app-launch coverage noise in the intent files.
MIN_COVERAGE="${MIN_COVERAGE:-70}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCHEME="Sami"
TEST_TARGET="SamiTests"
DD="/tmp/sami-coverage-dd"
XCRESULT="/tmp/sami-coverage-$$.xcresult"

echo "=== Sami app-logic coverage gate (min ${MIN_COVERAGE}%) ==="

# Resolve a CONCRETE device UDID, newest iOS runtime first. This used to take
# the first "iPhone…" line of `simctl list` — a device of the OLDEST runtime —
# and pass it as a bare `name=`; this machine carries several runtimes exposing
# identically-named devices, so the destination was ambiguous (the documented
# "Mach error -308" / hang-before-first-test failure).
SIM_SELECT_PY='
import json, re, sys
PREFERRED = ["iPhone 17 Pro", "iPhone 17 Pro Max", "iPhone 17", "iPhone 17e"]
try:
    devices = json.load(sys.stdin).get("devices", {})
except Exception:
    sys.exit(0)
best = None
for runtime, devs in devices.items():
    m = re.search(r"SimRuntime\.iOS-(\d+)-(\d+)", runtime)
    if not m:
        continue
    version = (int(m.group(1)), int(m.group(2)))
    for d in devs:
        name = d.get("name", "")
        if not d.get("isAvailable") or name not in PREFERRED:
            continue
        key = (version, -PREFERRED.index(name), d["udid"])
        if best is None or key > best[0]:
            best = (key, d["udid"], "%s (iOS %d.%d)" % (name, version[0], version[1]))
if best:
    print("%s\t%s" % (best[1], best[2]))
'
SIM_LINE="$(xcrun simctl list devices available --json 2>/dev/null \
    | /usr/bin/python3 -c "$SIM_SELECT_PY" 2>/dev/null || true)"
SIM_UDID="${SIM_LINE%%	*}"
if [ -z "$SIM_UDID" ]; then
    echo "  no iOS simulator available → skipping coverage gate (exit 0)."
    exit 0
fi
echo "  simulator: ${SIM_LINE#*	} — $SIM_UDID"

rm -rf "$XCRESULT"
cd "$ROOT"
# Signed with the project's own (simulator) signing, not unsigned: the
# Keychain persistence and folder-run tests need the app's keychain
# entitlement, which an unsigned build lacks (errSecMissingEntitlement).
LOG="/tmp/sami-coverage-$$.log"
if ! xcodebuild test \
        -project "Sami.xcodeproj" \
        -scheme "$SCHEME" \
        -only-testing:"$TEST_TARGET" \
        -destination "platform=iOS Simulator,id=$SIM_UDID" \
        -enableCodeCoverage YES \
        -parallel-testing-enabled NO \
        -derivedDataPath "$DD" \
        -resultBundlePath "$XCRESULT" \
        > "$LOG" 2>&1; then
    echo "  UNIT TESTS FAILED — log: $LOG"
    tail -30 "$LOG"
    exit 1
fi
echo "  unit suite passed."

xcrun xccov view --report --json "$XCRESULT" > "/tmp/sami-coverage-$$.json"

python3 - "$MIN_COVERAGE" "/tmp/sami-coverage-$$.json" << 'PYEOF'
import json, fnmatch, sys
min_cov = float(sys.argv[1])
d = json.load(open(sys.argv[2]))
EXCLUDE = [
    # Sibling Tether package (TetherKit, with its own tests) only appears in the release layout
    "*/Tether/swift/*",
    "*/SamiTests/*", "*/SamiUITests/*",
    "*/Sami/Views/*",
    # The Miller Suite paywall is a SwiftUI view body like the ones in Views/ (the plans, trial and renewal logic it shows lives in
    # the MillerSuite package, which has its own tests).
    "*/Sami/Suite/SamiPaywall.swift",
    "*/Sami/App/*",
    "*/Sami/Intents/SamiShortcuts.swift",
    "*/Sami/Helpers/AppStoreRatingManager.swift",
    "*/Sami/Services/*",
    "*/DerivedSources/*", "*GeneratedAssetSymbols*",
]
INCLUDE = [
    "*/Sami/Services/FolderService.swift",
    "*/Sami/Services/BackupService.swift",
    "*/Sami/Services/PDFOptimizer.swift",
    "*/Sami/Services/RunConditions.swift",
    "*/Sami/Services/VolumeInfo.swift",
    "*/Sami/Services/ShortcutTaskQueue.swift",
]
def excluded(p):
    if any(fnmatch.fnmatch(p, pat) for pat in INCLUDE):
        return False
    return any(fnmatch.fnmatch(p, pat) for pat in EXCLUDE)
files = {}
for t in d["targets"]:
    if t["name"].endswith("Tests.xctest"):
        continue
    for f in t["files"]:
        p = f["path"]
        if excluded(p):
            continue
        prev = files.get(p)
        if prev is None or f["coveredLines"] > prev["coveredLines"]:
            files[p] = f
cov = sum(f["coveredLines"] for f in files.values())
ex = sum(f["executableLines"] for f in files.values())
pct = 100.0 * cov / ex if ex else 0.0
print(f"  app-logic coverage: {pct:.2f}% ({cov}/{ex} lines, {len(files)} files)")
print(f"  raw total (no exclusions): {d['lineCoverage']*100:.2f}%")
if pct < min_cov:
    print(f"  FAIL: below MIN_COVERAGE={min_cov:.0f}%")
    worst = sorted(files.values(), key=lambda f: f["lineCoverage"])[:8]
    for f in worst:
        print(f"    {f['lineCoverage']*100:5.1f}%  {f['path'].rsplit('/',1)[-1]}")
    sys.exit(1)
print(f"  OK: >= MIN_COVERAGE={min_cov:.0f}%")
PYEOF

rm -rf "$XCRESULT" "/tmp/sami-coverage-$$.json" "$LOG"
echo "=== coverage gate passed ==="
