// Knox 🦊 audit config for Sami — a media optimizer for iPhone, iPad and Mac.
// Resolved by `knox audit Sami`. Lives WITH the repo so the audit surface
// travels with the code.
//
// What Sami actually does (verified in-repo, not assumed): it finds oversized
// RAW/JPEG/PNG/GIF images, videos and PDFs in the user's Photos Library and in
// local/watched folders, re-encodes them (HEIF, H.264/HEVC via AVFoundation,
// AV1 via a BUNDLED SVT-AV1 encoder, gifski for GIFs, recompressed PDFs), and
// then REPLACES OR DELETES THE ORIGINAL. It runs unattended: on a schedule, on
// a folder watch, from Shortcuts/App Intents, and as a background task.
//
// It is NOT a duplicate-file/backup tool — the `duplicate-file-backup/` folder
// one level up (Apps/Sami/) is a quarantine of iCloud conflict copies
// ("BackupService 2.swift"), not a feature and not part of this repo.
//
// That makes the crown jewel obvious: the user's IRREPLACEABLE ORIGINALS. Every
// other concern in this app is downstream of "did Sami destroy something it
// should not have, or something it could not put back?"

import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

// Knox reads `contextDocs` entries against the CWD it happens to be launched
// from, not against `root` — so resolve them here and hand it absolute paths.
const HERE = dirname(fileURLToPath(import.meta.url));
const doc = (p) => join(HERE, p);

export default {
  project: 'Sami',
  root: HERE, // git root is Apps/Sami/Sami; a shim at Apps/Sami/ re-exports this.

  scope: [
    // ── Destructive filesystem work. FolderService replaces user files in place
    //    (replaceItemAt) and removes originals; BackupService is the only thing
    //    standing between a bad optimization and permanent data loss.
    'Sami/Services/FolderService.swift',
    'Sami/Services/BackupService.swift',
    'Sami/Services/OutputDelivery.swift',
    'Sami/Services/RemoteFileCoordinator.swift',   // iCloud/network-volume files
    'Sami/Services/VolumeInfo.swift',
    'Sami/Services/WatchedFoldersManager.swift',   // long-lived security-scoped bookmarks
    'Sami/Services/FolderWatcher.swift',           // acts on files it did not choose

    // ── Photos Library deletion. PHAssetChangeRequest.deleteAssets on the user's
    //    camera roll is the least reversible thing this app can do.
    'Sami/Services/PhotosService.swift',

    // ── Subprocess execution with bundled binaries. A prior audit found (and
    //    fixed) command injection here; it is the highest-value regression site.
    'Sami/Services/SVTAV1Encoder.swift',
    'Sami/Services/ImageOptimizer.swift',          // bundled gifski via Process
    'Sami/Services/VideoOptimizer.swift',
    'Sami/Services/VideoSampleOptimizer.swift',
    'Sami/Services/PDFOptimizer.swift',

    // ── The unattended automation surface: any Shortcut, any other app's
    //    shortcut, and any background/scheduled run can drive the destructive
    //    paths above with no human watching.
    'Sami/Intents',
    'Sami/Services/ShortcutTaskQueue.swift',
    'Sami/Services/ShortcutJobMaintenance.swift',  // deletes orphaned/stranded files
    'Sami/Services/BackgroundTaskService.swift',
    'Sami/Services/ContinuedProcessingService.swift',
    'Sami/Services/RunConditions.swift',           // the guards that gate a run

    // ── Persistence of things that grant access: job definitions and
    //    security-scoped bookmarks, both moved into the Keychain by an earlier
    //    remediation pass (with a UserDefaults migration that must not leave a
    //    plaintext copy behind).
    'Sami/Models/TaskDefinition.swift',
    'Sami/Models/OptimizedAssetStore.swift',
    'Sami/Models/OptimizationSettings.swift',

    // ── Opt-in iCloud sync of usage stats.
    'Sami/Services/CloudStatsService.swift',

    // ── Entitlements: three variants, and they must not drift apart.
    'Sami/Sami.entitlements',
    'Sami/SamiDebug.entitlements',
    'Sami/SamiRelease.entitlements',
  ],

  focusAreas: [
    'business-logic',   // "did we delete the original before the replacement was durable?"
    'input-validation', // filenames, extensions, drag-and-drop URLs, intent parameters
    'injection',        // argv construction for SVT-AV1 and gifski
    'memory-safety',    // raw pixel-buffer / CMBlockBuffer pointer work in the encoders
    'authz',            // what an unattended Shortcut is allowed to destroy
    'key-management',   // Keychain storage of bookmarks and job definitions
    'privacy',          // Photos access, iCloud stats, what leaves the device
    'platform',         // sandbox, entitlements, security-scoped bookmark lifetime
  ],

  threatModel: `
    What Sami is: a local, mostly offline utility with no backend and no user
    account. It has no secrets worth stealing. Its risk is DATA LOSS and
    UNINTENDED DESTRUCTION, and secondarily code execution via the media it
    parses and the subprocesses it spawns.

    Attacker capabilities:
      - A MALICIOUS OR MALFORMED MEDIA FILE. This is the primary untrusted input.
        Sami ingests files it did not create — from a watched folder, a
        drag-and-drop, a Files/Photos pick, or an App Intent parameter — and
        feeds them to AVFoundation, Core Image, PDFKit, gifski and a bundled
        SVT-AV1 encoder. The encoders do raw pixel-buffer and CMBlockBuffer
        pointer arithmetic; a crafted frame geometry, plane count, or block
        length is a memory-safety attack on this app.
      - A HOSTILE FILENAME OR PATH. Filenames reach subprocess argv and reach
        backup-file construction. "../", a leading "-" that a bundled tool parses
        as a flag, a NUL, a path that is really a SYMLINK pointing outside the
        chosen folder, and a hardlink to a file the user did not select are all
        in scope. Sami operates on folders the user granted via security-scoped
        bookmarks — containment must hold against symlinks resolved AFTER the
        containment check (a prior pass fixed exactly this by standardizing URLs;
        verify it has not regressed).
      - ANOTHER APP OR SHORTCUT invoking Sami's App Intents. This is an
        UNATTENDED, UI-LESS entry point to destructive work: create a job, point
        it at a folder, run it, and originals get replaced. The audit should ask
        what an intent can destroy that a user standing at the UI would have been
        asked to confirm, and whether intent parameters (paths, profiles,
        filters) are validated as strictly as the UI's.
      - A RACE AGAINST THE USER OR ANOTHER PROCESS (TOCTOU). Sami checks a file,
        then writes it. Between those, the file can change, be replaced by a
        symlink, or be a cloud/network file that is not actually local. Watched
        folders and scheduled runs make this window routine rather than exotic.
      - AN ATTACKER WITH THE DEVICE AT REST. Security-scoped bookmarks are
        durable grants to arbitrary user folders and job definitions describe the
        user's library; both were moved to the Keychain by an earlier remediation
        and must not have a plaintext UserDefaults fallback left behind.
      - THE NETWORK, only narrowly: iCloud KVS stats sync (opt-in) and iCloud/
        network-backed files handled by RemoteFileCoordinator. There is no
        Sami-operated server.

    Trust boundaries:
      - Sandbox ⇄ user-granted folders: security-scoped bookmarks are the ONLY
        thing scoping Sami's filesystem reach. Their lifetime, their storage, and
        the containment checks performed against them are the boundary.
      - Sami ⇄ bundled executables (SVT-AV1, gifski): a Process boundary. The
        expected pattern is an absolute executable URL plus an ARGUMENTS ARRAY —
        never a shell, never string interpolation. Note SVTAV1Encoder currently
        launches via /usr/bin/env, which resolves through PATH; that indirection
        deserves scrutiny in an unsandboxed or inherited-environment context.
      - Sami ⇄ Photos: PHAssetChangeRequest.deleteAssets is a one-way door.
      - App ⇄ App Intents/Shortcuts: an automation boundary with no human in the
        loop.
      - Debug ⇄ Release entitlements: three entitlement files exist; a Debug-only
        relaxation must not ship.

    Crown jewels:
      - THE USER'S ORIGINALS. Photos, videos, PDFs — frequently the only copy.
        The invariant to audit is ordering and durability: the optimized output
        must be fully written, verified, and atomically in place (and a backup
        durably recorded, when backups are enabled) BEFORE any original is
        replaced or deleted. Any path that deletes first, deletes on a partial
        or failed encode, deletes on timeout/cancellation/backgrounding, or
        deletes when the backup write silently failed is the most severe class of
        finding available here.
      - CONTAINMENT: nothing outside the folders the user actually granted may be
        read, written, replaced, or deleted — including via symlink, hardlink,
        relative path, or an intent-supplied path.
      - Memory safety in the encoders and parsers that touch attacker-supplied
        media bytes.
      - Absence of command injection in every argv the app builds.
      - That an unattended run (Shortcut, schedule, folder watch, background
        task) can never do MORE damage than an attended one.
  `,

  acceptedRisks: [
    {
      id: 'accepted.destructive-by-design',
      note: 'Replacing and deleting the user’s originals IS the product — reclaiming space is the entire point, and PHAssetChangeRequest.deleteAssets goes to Recently Deleted, not oblivion. Do NOT report "the app deletes user files" or "consider not deleting originals" as findings. DO report every way that deletion happens at the WRONG time or on the WRONG file: before the replacement is durable, on a failed/partial/timed-out/cancelled encode, when the backup was requested but did not actually land, on a path outside the granted scope, or on a file the filter should have excluded.',
    },
    {
      id: 'accepted.bundled-subprocess-encoders',
      note: 'Shelling out to a BUNDLED, code-signed SVT-AV1 binary and a bundled gifski is intentional — AVFoundation has no AV1 encoder and Core Image has no good GIF quantizer. Do not report "spawns a subprocess" or "bundles a third-party binary" as findings. DO report how the argv is built, whether any user-controlled string can become a flag or a shell metacharacter, whether the executable path can be redirected (note the /usr/bin/env indirection in SVTAV1Encoder), and whether process timeouts and cancellation actually terminate the child.',
    },
    {
      id: 'accepted.broad-user-folder-access',
      note: 'Sami legitimately asks for access to arbitrary user folders and to the full Photos Library — it cannot optimize what it cannot see, and watched folders must survive relaunch, so long-lived security-scoped bookmarks are required. Do not report the breadth of the grant or the existence of persistent bookmarks. DO report bookmarks stored outside the Keychain, a plaintext UserDefaults copy left behind by the migration, stale-bookmark handling that silently widens scope, or any containment check that a symlink can defeat.',
    },
    {
      id: 'accepted.icloud-stats-optin',
      note: 'CloudStatsService syncs aggregate usage statistics through NSUbiquitousKeyValueStore, gated on an explicit user preference added in an earlier remediation pass. iCloud KVS is the user’s own iCloud account — the maker never sees it. Do not report "syncs data to the cloud". DO report anything beyond aggregate stats reaching that store (filenames, paths, bookmarks, library contents) or the consent gate being bypassable.',
    },
    {
      id: 'accepted.prior-audit-remediated',
      note: 'SECURITY_AUDIT.md (2026-04-06) records two passes of findings — command injection in SVTAV1Encoder, unchecked pointer/CMBlockBuffer handling, a TOCTOU in FolderService, path traversal in BackupService, unencrypted bookmarks, missing URL validation on open/drop, missing process timeouts, plaintext task definitions, ungated iCloud sync — ALL reported fixed. Treat that document as the intended design, NOT as proof. Re-verify each fix in the current code and report regressions; do not simply restate the historical finding as if it were open.',
    },
    {
      id: 'accepted.maker-holds-no-keys',
      note: 'Per the Kith security mandate governing all of these apps, the maker must never be a bypass target. Sami has no backend; anything that introduces a maker-reachable channel to user files or user data is IN scope, not accepted.',
    },
  ],

  // SECURITY_AUDIT.md is the record of the intended post-remediation design;
  // README.md documents the intent catalogue and the job/profile model.
  contextDocs: [doc('SECURITY_AUDIT.md'), doc('README.md')],
};
