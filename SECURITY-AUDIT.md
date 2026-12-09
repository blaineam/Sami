# Security Audit

- **Last audit:** 2026-12-09 (AI-assisted, Claude, iterative loop)
- **Audited commit:** ef28b86 (main at start; branch sec-audit-2026-12)
- **Result:** clean after 2 passes, with owner action pending (below)
- **Method:** see AUDIT-PROMPT.md template (checklist + fix-until-clean loop). Static review only: no builds or tests were run (heavy-work ban), so the test change is unverified until a QA build.

Earlier audit (2026-04-06, 6 passes, 28 findings) is kept in SECURITY_AUDIT.md.

## Findings fixed
| # | Severity | Area | Summary | Fix commit |
|---|----------|------|---------|------------|
| 1 | Low | Share extension / App Group | Manifest entries `.`, empty and symlinks were not rejected when reading a shared batch; now skipped | this branch |
| 2 | Low | Delete Helper | `~/Library/Logs/SamiDeleteHelper.log` created with default (world-readable) permissions; now 0600 | this branch |
| 3 | Info | Repo hygiene | Tracked `xcuserdata` and `.claude/settings.local.json`; untracked, `.gitignore` extended | this branch |

## Verified, no finding
- Secrets: working tree and full git history (230 commits) searched for key, token and private-key patterns; none. ASC key is referenced by env/path only (scripts/asc_make_profiles.mjs).
- Entitlements: Mac app is sandboxed with hardened runtime, incoming network off, no USB/camera/mic/contacts/location; iOS has CloudKit/iCloud KVS and one App Group only. `aps-environment` is `development` in the release entitlement files; Xcode rewrites it at distribution signing.
- ATS: no exceptions; no http:// endpoints in code.
- URL schemes: `sami-share://` only triggers an inbox scan (no parameters used). Opened files are type-checked and copied to a temp session.
- Delete Helper XPC: code-signing requirement pinned to Sami's bundle ID and Team ID; QA client only under `-DQA_BUILD`.
- SWF player: private scheme handler with component-wise path containment, non-persistent data store, `allowNetworking: none`, navigation limited to the private scheme.
- Keychain: bookmarks, tasks and TMDB key stored `AfterFirstUnlock`, not synced.
- Dependencies: Package.resolved pins Lathe 1.4.4 (SVT-AV1, Ruffle and tag IO live in Lathe, not this repo) and MillerKit 1.1.0 by commit. No vendored binaries in this repo.

## Accepted risks (do not re-raise)
- See SECURITY_AUDIT.md (KVC fileSize, preferences/counters in UserDefaults).
- Private VM address in DeleteHelper QA script/docs (RFC1918, private repo).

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
