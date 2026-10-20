#!/bin/bash
# Soren suite `delete-helper-vm`: runs the Delete Helper end to end inside the macOS QA VM.
#
#   Scripts/qa-vm.sh
#
# The reset also restarts UserNotificationCenter (the system restarts it on demand): sheets from
# processes that have exited stay on screen, and would be seen by the next run.
# Everything touching Photos or Accessibility happens in the VM, never on this Mac.
# Needs: the VM running, UNLOCKED (a locked screen raises no sheet), and reachable over SSH (key ~/.ssh/soren_vm_ed25519, user soren),
# and a one-time manual grant inside the VM, because SIP stops us scripting it:
#   Accessibility -> "Sami Delete Helper"      Photos -> SamiDeleteQAHost (first run prompts)
# The Apple Development signature is stable, so both grants survive rebuilds.
# Exits 0 = pass or (with a soren-skip line) skipped because the VM or its grants are missing; 1 = fail.
set -uo pipefail
cd "$(dirname "$0")/.."

VM_HOST="${SAMI_VM_HOST:-192.168.64.4}"
VM_USER="${SAMI_VM_USER:-soren}"
KEY="${SAMI_VM_KEY:-$HOME/.ssh/soren_vm_ed25519}"
SSH=(ssh -i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=8 "$VM_USER@$VM_HOST")
SCP=(scp -q -r -i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes)
REMOTE='~/qa/delete-helper'
# A fresh folder per run: macOS caches a code-signing verdict per path, and one bad verdict
# (say, from an interrupted copy) would keep killing the helper from the same folder.
RUN="run-$(date +%Y%m%d-%H%M%S)"
APPDIR="$REMOTE/$RUN"
LABEL="com.blainemiller.sami.deletehelper"
PRODUCTS="${SAMI_HELPER_OUT:-$HOME/Library/Caches/SamiDeleteHelper/products}"

# Soren reports "exit 0 + soren-skip:" as SKIP, never PASS.
skip() { echo "soren-skip: $*"; exit 0; }

[[ -f "$KEY" ]] || skip "no VM key at $KEY"
"${SSH[@]}" true 2>/dev/null || skip "macOS QA VM not reachable at $VM_HOST"

# A locked session raises no Photos confirmation and exposes nothing to Accessibility, so every
# scenario would read as "not-seen". Say so instead of failing.
LOCKED="$("${SSH[@]}" 'ioreg -a -n Root -d1 2>/dev/null | plutil -p - 2>/dev/null | grep -c "\"CGSSessionScreenIsLocked\" => true"' 2>/dev/null)"
[[ "${LOCKED:-0}" -ge 1 ]] && skip "the macOS QA VM's screen is locked: unlock it, and set Lock Screen -> never lock / never sleep the display in the VM"

echo "== swift test (guard logic, on this Mac)"
swift test --scratch-path "${SAMI_HELPER_SCRATCH:-$HOME/Library/Caches/SamiDeleteHelper/build}" 2>&1 | tail -4
[[ ${PIPESTATUS[0]} -eq 0 ]] || { echo "FAIL: guard unit tests"; exit 1; }

echo "== build helper + QA host (QA allow-list)"
Scripts/build-helper.sh --qa >/dev/null || { echo "FAIL: build"; exit 1; }

echo "== deploy to VM"
"${SSH[@]}" "mkdir -p $REMOTE && launchctl bootout gui/\$(id -u)/$LABEL 2>/dev/null; pkill -x SamiDeleteHelper; pkill -x SamiDeleteQAHost; killall UserNotificationCenter 2>/dev/null; rm -rf $REMOTE/run-* \"$REMOTE/Sami Delete Helper.app\" $REMOTE/SamiDeleteQAHost.app $REMOTE/result.log; mkdir -p $APPDIR; rm -f ~/Library/Logs/SamiDeleteHelper.log; true"
"${SCP[@]}" "$PRODUCTS/Sami Delete Helper.app" "$PRODUCTS/SamiDeleteQAHost.app" "$VM_USER@$VM_HOST:qa/delete-helper/$RUN/" || { echo "FAIL: copy"; exit 1; }

echo "== start helper as a launchd agent in the VM"
"${SSH[@]}" bash -s <<REMOTE_SCRIPT
set -e
xattr -cr $APPDIR
PLIST=\$HOME/Library/LaunchAgents/$LABEL.plist
mkdir -p \$HOME/Library/LaunchAgents
cat > \$PLIST <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$LABEL</string>
<key>ProgramArguments</key><array><string>\$HOME/qa/delete-helper/$RUN/Sami Delete Helper.app/Contents/MacOS/SamiDeleteHelper</string></array>
<key>MachServices</key><dict><key>group.com.blainemiller.ReSpace.uploadledger.sami-delete-helper</key><true/></dict>
<key>EnvironmentVariables</key><dict><key>XPC_SERVICE_NAME</key><string>$LABEL</string></dict>
</dict></plist>
EOF
launchctl bootstrap gui/\$(id -u) \$PLIST
REMOTE_SCRIPT
[[ $? -eq 0 ]] || { echo "FAIL: could not start helper agent"; exit 1; }

echo "== run QA host scenarios in the VM (one launch each; a refused sheet dies with its process)"
OUT="/Users/$VM_USER/qa/delete-helper/result.log"
IDS="/Users/$VM_USER/qa/delete-helper/qa-ids.txt"
"${SSH[@]}" "rm -f $OUT $IDS"
run_scenario() {  # <scenario> [extra args]
  "${SSH[@]}" "open -W -n -a $APPDIR/SamiDeleteQAHost.app --args --scenario $* --out $OUT --ids $IDS" 2>/dev/null
}
for n in ${SAMI_QA_COUNTS:-1 2 3 5}; do run_scenario pos --count "$n"; done
run_scenario wrongcount
run_scenario idle
run_scenario cleanup
RESULT="$("${SSH[@]}" "cat $OUT 2>/dev/null")"
if grep -q "^FAIL" <<<"$RESULT"; then echo "QA-HOST-FAIL" >> /dev/null; RESULT="$RESULT"$'\n'"QA-HOST-FAIL"; else RESULT="$RESULT"$'\n'"QA-HOST-PASS"; fi
[[ -z "$("${SSH[@]}" "cat $OUT 2>/dev/null")" ]] && RESULT="FAIL no output from the QA host"
echo "$RESULT"
echo "== helper log (sheet texts)"
"${SSH[@]}" "grep -E 'sheet texts|pressed|rejected|armed|disarmed' ~/Library/Logs/SamiDeleteHelper.log 2>/dev/null | tail -40"
"${SSH[@]}" "launchctl bootout gui/\$(id -u)/$LABEL 2>/dev/null; pkill -x SamiDeleteQAHost; true"

if grep -q "helper unreachable" <<<"$RESULT" || grep -q "FAIL photos authorization" <<<"$RESULT" \
   || grep -q "FAIL helper has Accessibility" <<<"$RESULT"; then
  skip "grants missing in the VM (Accessibility for Sami Delete Helper, Photos for SamiDeleteQAHost)"
fi
grep -q "^QA-HOST-PASS" <<<"$RESULT" && exit 0
exit 1
