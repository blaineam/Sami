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
#   - Sami/Views/ + ContentView.swift: SwiftUI view bodies. Their only
#     coverage comes incidentally from the test HOST app launching
#     (WelcomeView reads 92% just because the host shows the welcome
#     screen), which is nondeterministic run-to-run — unusable under a
#     ratchet, and view bodies aren't unit-testable logic
#   - Sami/App/ (SamiApp, AppState): app shell — scene graph, Photos
#     authorization wiring, executor orchestration; same host-launch-only,
#     nondeterministic coverage problem
#   - Sami/Item.swift: leftover Xcode SwiftData template scaffolding,
#     referenced only by the (also excluded) template ContentView
#   - Sami/Intents/SamiShortcuts.swift: declarative AppShortcuts phrase
#     list — no branching logic; Siri-exercised, not unit-testable
#   - Sami/Helpers/AppStoreRatingManager.swift: StoreKit prompt +
#     UserDefaults.standard singleton — not hermetically testable
#   - Sami/Models/OptimizedAssetStore.swift: SwiftData @Model store
#     exercised only through ModelContext in the running app
#   - Sami/Services/: Photos/AVFoundation/encoder-bound optimizer
#     internals and system-framework monitors, untestable hermetically:
#     PhotosService (PHPhotoLibrary), ImageOptimizer/VideoOptimizer/
#     VideoSampleOptimizer/SVTAV1Encoder (CoreImage/AVAssetWriter/encoder
#     binaries), PDFOptimizer (PDFKit render), BackupService/FolderService/
#     FolderWatcher/RemoteFileCoordinator/WatchedFoldersManager (security-
#     scoped bookmarks + File Provider), CloudStatsService (CloudKit),
#     NotificationService (UNUserNotificationCenter), BackgroundTaskService
#     (BGTaskScheduler), RunConditions (NWPathMonitor/UIDevice singleton),
#     VolumeInfo (statfs), ShortcutTaskQueue (UserDefaults.standard
#     singleton). The protocol seams above them (SamiIntentServices
#     mocks) ARE gated via the intent suites.
#   - generated code (*/DerivedSources/*, *GeneratedAssetSymbols*)
#
# Skips cleanly (exit 0) when no iOS simulator runtime is available, so an
# archive-only Xcode Cloud workflow stays green.
#
# Env:
#   MIN_COVERAGE   gate threshold, integer percent (default: ratchet below)

set -euo pipefail

# ── The ratchet. Only raise, never lower. ──
# Measured 52.71% app-logic on 2026-06-11 (after CoreLogicTests added filter
# matching, UTI mapping, config mapping, legacy decoding, and result math).
# MIN sits ~2% under the measurement to absorb host-app-launch coverage
# noise in the intent files.
MIN_COVERAGE="${MIN_COVERAGE:-50}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCHEME="Sami"
TEST_TARGET="SamiTests"
DD="/tmp/sami-coverage-dd"
XCRESULT="/tmp/sami-coverage-$$.xcresult"

echo "=== Sami app-logic coverage gate (min ${MIN_COVERAGE}%) ==="

SIM_NAME="$(xcrun simctl list devices available 2>/dev/null \
    | grep -E '^\s+iPhone' | head -1 | sed -E 's/^ +//; s/ \([0-9A-F-]+\).*//')"
if [ -z "$SIM_NAME" ]; then
    echo "  no iOS simulator available → skipping coverage gate (exit 0)."
    exit 0
fi
echo "  simulator: $SIM_NAME"

rm -rf "$XCRESULT"
cd "$ROOT"
LOG="/tmp/sami-coverage-$$.log"
if ! xcodebuild test \
        -project "Sami.xcodeproj" \
        -scheme "$SCHEME" \
        -only-testing:"$TEST_TARGET" \
        -destination "platform=iOS Simulator,name=$SIM_NAME" \
        -enableCodeCoverage YES \
        -parallel-testing-enabled NO \
        -derivedDataPath "$DD" \
        -resultBundlePath "$XCRESULT" \
        CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO \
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
    "*/SamiTests/*", "*/SamiUITests/*",
    "*/Sami/Views/*", "*/Sami/ContentView.swift",
    "*/Sami/App/*",
    "*/Sami/Item.swift",
    "*/Sami/Intents/SamiShortcuts.swift",
    "*/Sami/Helpers/AppStoreRatingManager.swift",
    "*/Sami/Models/OptimizedAssetStore.swift",
    "*/Sami/Services/*",
    "*/DerivedSources/*", "*GeneratedAssetSymbols*",
]
files = {}
for t in d["targets"]:
    if t["name"].endswith("Tests.xctest"):
        continue
    for f in t["files"]:
        p = f["path"]
        if any(fnmatch.fnmatch(p, pat) for pat in EXCLUDE):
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
