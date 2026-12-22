# Sami Delete Helper

A small Mac app that confirms the system's **"Allow “Sami” to delete…"** Photos sheet, and
only that sheet, for a deletion Sami has just asked for. It exists because PhotoKit always
asks the person to confirm deleting a photo the app didn't create, and no API or entitlement
turns that off. The sheet is drawn by the system (`UserNotificationCenter`), so the only way
to answer it from software is Accessibility.

Mac only. iOS and iPadOS have no way to act on another process's UI, so there the
Deletion Queue keeps one system prompt per batch.

## Where it lives

| | |
|---|---|
| Code | `DeleteHelper/` (Swift package: `DeleteGuard`, `SamiDeleteHelper`, QA-only `SamiDeleteQAHost`) |
| Sami side | `Sami/Services/DeleteConfirmation.swift`; hooked in `PhotosService.permanentlyDeleteAssets` |
| Switch | Settings → **Photos Deletion** (Mac). Off by default. Shown only once the helper is installed and running |
| Tests | `SamiTests/DeleteConfirmationTests` (Sami's side), `DeleteHelper/Tests` (guard), Soren `delete-helper-unit`, `delete-helper-vm` |
| Release | `DeleteHelper/Scripts/build-dmg.sh` → Developer ID signed, notarized, stapled DMG, published as `apps/sami/delete-helper.dmg` on the portfolio site (Settings links to it) |

## Why it is a separate app

The Mac App Store build of Sami is sandboxed, and a sandboxed app cannot drive another app's
UI. The helper is therefore a **separate, non-sandboxed, Developer ID** app, distributed as a
DMG, never inside the App Store bundle. Sami (sandboxed) reaches it over XPC through a Mach
service whose name carries Sami's app-group prefix
(`group.com.blainemiller.ReSpace.uploadledger.sami-delete-helper`), which the sandbox allows.

## How a deletion is covered

1. The person has switched the setting on, and `ping` shows the helper is running with
   Accessibility access and speaks protocol version 1. Otherwise nothing below happens and
   the normal system prompt is shown.
2. Sami calls `arm(requestID, itemCount, ttl)`, then asks PhotoKit to delete, then
   `disarm(requestID)` (also when the deletion throws).
3. While armed, the helper watches `UserNotificationCenter`'s Accessibility tree. It presses
   **Delete** once, only if `SheetGuard` accepts the sheet, then watches for it to go away.
4. `disarm` reports `confirmed`, `pressed-stuck`, `not-seen`, `expired` or `rejected`.
   A stuck or rejected sheet is left on screen for the person. The helper never retries and
   never clicks.

### What `SheetGuard` requires (all of it, or nothing is pressed)

- the request has not passed its deadline (clamped to 60 s);
- the window belongs to the one running process at
  `/System/Library/CoreServices/UserNotificationCenter.app`, found by bundle path, not name;
- it is an `AXWindow` / `AXSystemDialog` with description `alert`;
- exactly two buttons, **Delete** and **Don't Allow**;
- exactly one text reading `Allow “<app>” to delete …`, where `<app>` is the display name of
  the **verified XPC peer**, never a string the caller supplies (so `Sami` does not match
  `SamiEvil`);
- the item count in the title equals the count Sami armed for. Wording the guard has not
  verified fails closed, so unfamiliar sheets (other languages, other macOS wording) are left
  for the person;
- exactly one on-screen sheet qualifies (`SheetGuard.selectPressable`), otherwise it is ambiguous.

### Who may arm it

The shipping helper accepts one client: `com.blainemiller.Sami`, pinned by code-signing
requirement to Team ID `8ZVSPZYSVF`, checked by the system on the connection. The QA host is
accepted only by a build compiled with `-DQA_BUILD`, which `build-dmg.sh` refuses to package.

## What was verified (macOS 27.0.1 VM, 2026-10-19/20)

The `delete-helper-vm` suite passes end to end in the QA VM:

- The sheet is exposed to Accessibility with its title, both buttons and the requesting app's
  name. `AXPress` on **Delete** dismisses it.
- **Wording captured from real sheets:** `Allow “App” to delete this photo?` and
  `Allow “App” to delete N photos?` (the body text says "These photos…"; the title has no
  "these"). Both are verified; videos and mixed selections are not yet captured, so they fail
  closed and fall back to the normal prompt.
- Deleting 1, 2, 3 and 5 photos, each armed for exactly that count: all confirmed by the helper,
  all photos gone.
- Armed for the wrong count: refused, nothing pressed, the photo kept.
- Armed with no sheet on screen: expires, nothing pressed.
- The helper started as a launchd agent accepts the QA host over XPC and refuses to arm
  without Accessibility.

Things the VM runs taught us, now built in:

- **Track the window that was pressed.** Judging "did it work" by whether *any* sheet for the app
  was still up made a leftover sheet look like a stuck press. The helper now watches the exact
  window it pressed.
- **Refuse ambiguity.** If more than one on-screen sheet would qualify, nothing is pressed.
- **A locked screen shows no sheet at all**, so nothing can be confirmed. The VM must be
  unlocked (and set to never lock); the suite skips with that reason when it is locked.
- **A sheet outlives its requesting process.** macOS keeps it, and may re-present it after
  `UserNotificationCenter` restarts. A leftover sheet from an *earlier* Sami request whose count
  happens to match could be confirmed while the helper is armed. That is still Sami's own
  deletion, but it is why the QA host answers "Don't Allow" to refused sheets (QA build only)
  and the suite restarts `UserNotificationCenter` before each run.
- One early press returned success but the sheet stayed up. That was the leftover-sheet
  confusion above, not a failed press.

**Not yet verified:** the sandboxed App Store build of Sami looking up the group-prefixed Mach
service (the Mac App Store build cannot be signed locally: its provisioning profile lacks App
Groups); non-English systems (the guard fails closed on them); videos and mixed selections.

## Installing (for people)

Open the DMG, drag **Sami Delete Helper** to Applications, open it once. It registers its
background agent (approve it under System Settings → General → Login Items & Extensions) and
asks for Accessibility access (System Settings → Privacy & Security → Accessibility). On macOS
27.3 and later that is **System & App Protection Override**: pick **Choose Apps** and add only
`/System/Library/CoreServices/UserNotificationCenter.app`, the one app the helper reads and
presses. It does not need control of the entire Mac. (Not yet tried on a 27.3 Mac.) Then
turn on **Photos Deletion → Confirm deletions automatically** in Sami's Settings.

## Releasing

```bash
DeleteHelper/Scripts/build-dmg.sh                 # sign + notarize + staple
DeleteHelper/Scripts/build-dmg.sh --skip-notarize # signed only
```

Uses the first Developer ID Application identity and the `blip-notarize` notarytool profile
(override with `DEVELOPER_ID_APP`, `NOTARY_PROFILE`). The DMG window is styled through Finder,
so run it from Terminal (a shell without Automation access to Finder stops early with
instructions). The icon (Sami's shark on its green, with a confirmed badge) and the DMG
background are drawn by `Scripts/generate-assets.swift`; bump `DeleteHelper/VERSION` first.

## Running the VM suite

```bash
node ../../_shared/soren/soren.mjs run Sami delete-helper-unit
node ../../_shared/soren/soren.mjs run Sami delete-helper-vm
```

The VM suite needs the macOS QA VM up (SSH `soren@192.168.64.4`, key `~/.ssh/soren_vm_ed25519`)
and, once per VM, **Accessibility** granted to `Sami Delete Helper` (SIP is on in the VM, so it
cannot be scripted), and the VM screen must stay unlocked. Both builds are signed with the Apple Development certificate so the grant
survives rebuilds. Without the VM or the grant the suite reports SKIP.
