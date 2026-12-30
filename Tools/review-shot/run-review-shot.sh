#!/bin/bash
# App Review screenshots, one per purchase, in the soren27 guest only (never the host). usage: run-review-shot.sh <out-dir> <monthly> <yearly> <lifetime>
# Guest-only: CaptureStoreKit.swift is copied into the guest package copy (not committed); -DCAPTURE_STOREKIT turns the app hook on.
set -u
APP=Sami; OUT=$1; mkdir -p "$OUT"; PRICES="$2 $3 $4"; LC=$(echo "$APP" | tr A-Z a-z)
WT=$(cd "$(dirname "$0")/../.." && pwd)
CAP=${CAPTURE_SWIFT:-$HOME/Worktrees/suite-capture/CaptureStoreKit.swift}
LOCK=/var/folders/sq/mrnkl0jn0xx4qmfddyt90vd80000gn/T/soren-vm.lock
SSHO=(-i "$HOME/.ssh/soren_vm_ed25519" -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=no -o ServerAliveInterval=30)
load() { uptime | awk '{gsub(",","",$(NF-2)); print int($(NF-2))}'; }
until [ "$(load)" -lt 15 ]; do sleep 60; done
until mkdir "$LOCK" 2>/dev/null; do sleep 20; done
printf '{"pid":%d,"at":%d000,"label":"%s-review-shot"}' $$ "$(date +%s)" "$LC" > "$LOCK/owner.json"
LOCAL=$(mktemp -u /tmp/review-shot.XXXXXX); G=admin@$(tart ip soren27); B=/Volumes/QA/tmp/$LC-review
cleanup() { ssh "${SSHO[@]}" "$G" "rm -rf $B; xcrun simctl shutdown all 2>/dev/null; xcrun simctl delete \"Review Shot iPhone 17 Pro Max\" 2>/dev/null; true" >/dev/null 2>&1; rm -rf "$LOCK"; }
trap cleanup EXIT
gs() { ssh "${SSHO[@]}" "$G" "$@"; }
gs "rm -rf $B; mkdir -p $B/src $B/shots"
rsync -a --delete --exclude .git --exclude build --exclude DerivedData --exclude '*.xcresult' --exclude screenshots --exclude appstore-creative --exclude TestResults -e "ssh ${SSHO[*]}" "$WT/" "$G:$B/src/" >/dev/null 2>&1
scp -q "${SSHO[@]}" "$CAP" "$G:$B/src/Packages/MillerSuite/Sources/MillerSuite/"
gs "cp $B/src/Tools/review-shot/${APP}ReviewShotUITests.swift $B/src/${APP}UITests/"
node "$WT/Tools/review-shot/gen-storekit.mjs" com.blainemiller.Sami $PRICES > "$LOCAL.storekit" && scp -q "${SSHO[@]}" "$LOCAL.storekit" "$G:$B/review.storekit"; rm -f "$LOCAL.storekit"
RT=$(gs "xcrun simctl list runtimes available | grep -oE 'com.apple.CoreSimulator.SimRuntime.iOS-[0-9-]+' | tail -1")
SIM=$(gs "xcrun simctl create 'Review Shot iPhone 17 Pro Max' com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro-Max $RT")
echo "sim=$SIM"
gs "xcrun simctl shutdown all 2>/dev/null; cd $B/src && TEST_RUNNER_SUITE_STOREKIT=$B/review.storekit TEST_RUNNER_REVIEW_SHOT_OUT=$B/shots xcodebuild test -project $APP.xcodeproj -scheme $APP -destination 'platform=iOS Simulator,id=$SIM' -only-testing:${APP}UITests/${APP}ReviewShotUITests -skipPackagePluginValidation -skipMacroValidation CODE_SIGNING_ALLOWED=NO -parallel-testing-enabled NO -derivedDataPath $B/dd OTHER_SWIFT_FLAGS='\$(inherited) -DCAPTURE_STOREKIT' > $B/t.log 2>&1; echo \$? > $B/t.exit" >/dev/null 2>&1
echo "exit=$(gs cat $B/t.exit)"
scp -q "${SSHO[@]}" "$G:$B/t.log" "$OUT/$LC-review-t.log"
scp -q "${SSHO[@]}" "$G:$B/shots/*.png" "$OUT/" && ls "$OUT"
