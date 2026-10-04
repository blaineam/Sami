#!/bin/zsh
# qa-photos-archive.sh — the Photos archive pipeline against a real simulator
# photo library. Run through Soren:
#
#   node ../../_shared/soren/soren.mjs run Sami photos-archive
#   node ../../_shared/soren/soren.mjs run Sami photos-archive-nas   # backup on the NAS
#
# What it does:
#   1. Uses (or creates) a dedicated simulator, "Sami Archive QA", so it never
#      touches another session's device.
#   2. Builds for testing, installs, and grants Photos access. On iOS 26.5,
#      `simctl privacy grant photos` writes an auth_version 1 row that the
#      system reads as add-only, so the row is rewritten to version 2 while the
#      device is shut down.
#   3. Runs PhotoArchiveFileTests, AutomationScheduleTests and
#      PhotoArchiveLibraryTests. With SAMI_QA_ARCHIVE_ROOT set, every backup is
#      written there instead of to a temporary folder (the -nas suite mounts
#      the share first).
#   4. FAILS if a library test was skipped: a skip means Photos access was
#      missing, and a gate that passes on skips proves nothing.
#   5. Shuts the simulator down again.
set -u
set -o pipefail

HERE=${0:A:h}
ROOT=${HERE:h}
NAME="Sami Archive QA"
BUNDLE=com.blainemiller.Sami
DD=/tmp/soren-dd-sami-photos-archive
LOG=$(mktemp -t sami-photos-archive)

fail() { echo "✘ $*"; exit 1; }

# ── NAS mount (the -nas suite) ────────────────────────────────────────────────
if [[ -n "${SAMI_QA_NAS_URL:-}" ]]; then
  MOUNT=${SAMI_QA_NAS_MOUNT:?SAMI_QA_NAS_MOUNT is required with SAMI_QA_NAS_URL}
  if ! mount | grep -q " on ${MOUNT} "; then
    echo "▸ mounting ${SAMI_QA_NAS_URL} (Keychain login)"
    osascript -e "mount volume \"${SAMI_QA_NAS_URL}\"" >/dev/null 2>&1 \
      || fail "could not mount ${SAMI_QA_NAS_URL} — is the NAS reachable and its login in the Keychain?"
  fi
  mkdir -p "${SAMI_QA_ARCHIVE_ROOT:?}" || fail "cannot create ${SAMI_QA_ARCHIVE_ROOT}"
fi

# ── Simulator ─────────────────────────────────────────────────────────────────
UDID=$(xcrun simctl list devices -j | /usr/bin/python3 -c '
import json, sys
name = sys.argv[1]
for runtime, devices in json.load(sys.stdin)["devices"].items():
    for d in devices:
        if d["name"] == name and d.get("isAvailable"):
            print(d["udid"]); sys.exit()
' "$NAME")
if [[ -z "$UDID" ]]; then
  RUNTIME=$(xcrun simctl list runtimes -j | /usr/bin/python3 -c '
import json, sys
rs = [r for r in json.load(sys.stdin)["runtimes"] if r["platform"] == "iOS" and r["isAvailable"] and r["version"].startswith("26.")]
print(sorted(rs, key=lambda r: [int(x) for x in r["version"].split(".")])[-1]["identifier"])')
  UDID=$(xcrun simctl create "$NAME" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro "$RUNTIME") \
    || fail "could not create the QA simulator"
  echo "▸ created $NAME ($UDID)"
fi
trap 'xcrun simctl shutdown "$UDID" >/dev/null 2>&1' EXIT

xcrun simctl boot "$UDID" >/dev/null 2>&1
xcrun simctl bootstatus "$UDID" -b >/dev/null || fail "simulator did not boot"

# ── Build, install, grant Photos ──────────────────────────────────────────────
echo "▸ building for testing"
xcodebuild build-for-testing -project "$ROOT/Sami.xcodeproj" -scheme Sami \
  -destination "id=$UDID" -derivedDataPath "$DD" >"$LOG" 2>&1 \
  || { tail -40 "$LOG"; fail "build-for-testing failed"; }

APP=$(ls -d "$DD"/Build/Products/Debug-iphonesimulator/Sami.app 2>/dev/null) || fail "no Sami.app built"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1
xcrun simctl install "$UDID" "$APP" || fail "install failed"
xcrun simctl privacy "$UDID" grant photos "$BUNDLE"

xcrun simctl shutdown "$UDID" >/dev/null 2>&1
TCC=~/Library/Developer/CoreSimulator/Devices/$UDID/data/Library/TCC/TCC.db
sqlite3 "$TCC" "update access set auth_version=2, auth_reason=2 where client='$BUNDLE' and service='kTCCServicePhotos'" \
  || fail "could not update the simulator's Photos permission"
xcrun simctl boot "$UDID" >/dev/null 2>&1
xcrun simctl bootstatus "$UDID" -b >/dev/null || fail "simulator did not reboot"

# ── Test ──────────────────────────────────────────────────────────────────────
echo "▸ testing${SAMI_QA_ARCHIVE_ROOT:+ (backups on ${SAMI_QA_ARCHIVE_ROOT})}"
[[ -n "${SAMI_QA_ARCHIVE_ROOT:-}" ]] && export TEST_RUNNER_SAMI_QA_ARCHIVE_ROOT="$SAMI_QA_ARCHIVE_ROOT"
xcodebuild test-without-building -project "$ROOT/Sami.xcodeproj" -scheme Sami \
  -destination "id=$UDID" -derivedDataPath "$DD" \
  -only-testing:SamiTests/PhotoArchiveFileTests \
  -only-testing:SamiTests/AutomationScheduleTests \
  -only-testing:SamiTests/PhotoArchiveLibraryTests >"$LOG" 2>&1
STATUS=$?

grep -E "^(✔|✘|​?➜)|Test run with|recorded an issue" "$LOG" | grep -v "^◇"
if grep -q 'Suite "Photo archive — library" skipped' "$LOG"; then
  fail "the Photos library tests were skipped — Photos access was not granted, so nothing was proven"
fi
[[ $STATUS -eq 0 ]] || fail "tests failed (log: $LOG)"
grep -q "Test run with .* passed" "$LOG" || fail "no passing test run found (log: $LOG)"
echo "✔ Photos archive pipeline verified"
