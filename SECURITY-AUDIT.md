# Security Audit

- **Last audit:** 2026-12-09 (AI-assisted, Claude, iterative loop)
- **Audited commit:** ef28b86 (main at start; branch sec-audit-2026-12)
- **Result:** clean after 2 passes, with owner action pending (below). Independent second audit (3 passes, 2026-12-09) found and fixed 4 more issues, rows 4-7 below.
- **Method:** see AUDIT-PROMPT.md template (checklist + fix-until-clean loop). Static review only: no builds or tests were run (heavy-work ban), so the test change is unverified until a QA build.

Earlier audit (2026-04-06, 6 passes, 28 findings) is kept in SECURITY_AUDIT.md.

## Findings fixed
| # | Severity | Area | Summary | Fix commit |
|---|----------|------|---------|------------|
| 1 | Low | Share extension / App Group | Manifest entries `.`, empty and symlinks were not rejected when reading a shared batch; now skipped | this branch |
| 2 | Low | Delete Helper | `~/Library/Logs/SamiDeleteHelper.log` created with default (world-readable) permissions; now 0600 | this branch |
| 3 | Info | Repo hygiene | Tracked `xcuserdata` and `.claude/settings.local.json`; untracked, `.gitignore` extended | this branch |
| 4 | Low-Medium | Backup restore | `.sami.json` manifest on the backup destination could name files or a preview as `../..`, an absolute path or with separators; restore and the browser would then read a file outside the backup folder (restore also trusts the manifest's own checksum). Names must now be one plain component; such manifests are skipped | this branch |
| 5 | Low | Delete Helper XPC (client side) | Sami connected to the helper's Mach name without checking who answered; the helper checked Sami, not the reverse. Sami now sets a code-signing requirement (helper bundle ID + Team ID) | this branch |
| 6 | Low | Keychain | TMDb key (code comment said "this device only") and folder bookmarks used `AfterFirstUnlock`, which restores from encrypted backups onto other devices; now `...ThisDeviceOnly`, existing key upgraded on first read | this branch |
| 7 | Info | SWF player | Script message handler now ignores messages from non-main frames | this branch |

## Verified, no finding
- Secrets: working tree and full git history (230 commits) searched for key, token and private-key patterns; none. ASC key is referenced by env/path only (scripts/asc_make_profiles.mjs).
- Entitlements: Mac app is sandboxed with hardened runtime, incoming network off, no USB/camera/mic/contacts/location; iOS has CloudKit/iCloud KVS and one App Group only. `aps-environment` is `development` in the release entitlement files; Xcode rewrites it at distribution signing.
- ATS: no exceptions; no http:// endpoints in code.
- URL schemes: `sami-share://` only triggers an inbox scan (no parameters used). Opened files are type-checked and copied to a temp session.
- Delete Helper XPC: helper pins Sami (bundle ID + Team ID), QA client only under `-DQA_BUILD`; Sami pins the helper (row 5). It presses Delete on a system sheet; it never takes a path. Residual (accepted): the sheet is matched by app name and item count, so a different process whose Photos delete prompt carries the same name and count inside the 60 s window could be confirmed; the sheet cannot be tied to a PID through Accessibility.
- SWF player: private scheme handler with component-wise path containment, non-persistent data store, `allowNetworking: none`, navigation limited to the private scheme.
- Keychain: not synced. TMDB key and bookmarks are `AfterFirstUnlockThisDeviceOnly` (row 6); task definitions stay `AfterFirstUnlock` so they restore with a device backup (config, not secrets).
- Dependencies: Package.resolved pins Lathe 1.4.4 (SVT-AV1, Ruffle and tag IO live in Lathe, not this repo) and MillerKit 1.1.0 by commit. No vendored binaries in this repo.

## Accepted risks (do not re-raise)
- See SECURITY_AUDIT.md (KVC fileSize, preferences/counters in UserDefaults).
- Private VM address in DeleteHelper QA script/docs (RFC1918, private repo).

## Needs a QA build
- Delete Helper: Sami's new requirement on the helper (row 5) must be confirmed with the real Developer ID helper (Settings should still show "ready").
- Tests added but not run (no builds allowed): ArchiveCatalog escaping-manifest test, requirement-parses test, iOS device-only Keychain test.

## Owner action required
- Audit Lathe (blaineam/Lathe) separately: SVT-AV1/libaom provenance and pinned versions, Ruffle runtime version and checksum, and fuzzing of its demuxers/tag readers, since all untrusted video/SWF parsing happens there.
- Consider an SPM `exact:` pin or keep Package.resolved committed (it is) for Lathe/MillerKit; currently `upToNextMajor`.
- No CI exists in this repo (Xcode Cloud only): consider Dependabot-equivalent checks for the two packages.
- Optional hardening: add a Content-Security-Policy meta tag to Sami/Resources/SWFPlayer/swf-player.html (needs `wasm-unsafe-eval`, `connect-src 'self'`); requires a QA run with real SWF files.

## History
| Date | Commit | Passes | Result |
|------|--------|--------|--------|
| 2026-04-06 | n/a | 6 | all fixed (SECURITY_AUDIT.md) |
| 2026-12-09 | sec-audit-2026-12 | 2 | clean, owner action pending |
| 2026-12-09 | sec-audit-2026-12 (independent rescan) | 3 | 4 fixed (rows 4-7), final pass clean; needs a QA build (below) |
