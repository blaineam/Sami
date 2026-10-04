// soren.config.mjs — QA suites for Sami.
//
// Run locally:   node ../../_shared/soren/soren.mjs run Sami
//                node ../../_shared/soren/soren.mjs run Sami unit
//                node ../../_shared/soren/soren.mjs doctor Sami
//
// Soren (🦉, the QA counterpart to Rocket) lives in _shared/soren and is pluggable
// per project via this file. See _shared/soren/docs/config.md for every field.
//
// ── Layout note (why `root` is computed) ─────────────────────────────────────
// Sami's git repo root is Apps/Sami/Sami — one level BELOW the Apps-root folder
// Soren discovers projects in. (Apps/Sami/ itself is not a repo; it also holds a
// stray Package.swift and a `duplicate-file-backup/` folder of iCloud conflict
// copies, neither of which is part of the app.) A one-line shim at
// Apps/Sami/soren.config.mjs re-exports this file so `soren list` finds it, so
// `root` is pinned to THIS file's directory rather than left to default.
//
// ── Schemes/targets (verified with `xcodebuild -list -project Sami.xcodeproj`) ──
//   Targets: Sami, SamiTests, SamiUITests      Schemes: Sami   (one scheme only)
// Sami is multiplatform (SUPPORTED_PLATFORMS = iphoneos iphonesimulator macosx,
// +xros for some targets), not macOS-only.

import { dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));

export default {
  name: 'Sami',
  root: HERE,
  suites: {
    // ── The real gate: SamiTests (Swift Testing, 79 tests / 19 suites) on the
    //    iOS simulator. Covers the App Intents surface (AppIntentsTests,
    //    RunTaskAndSpotlightTests), the continued-processing/checkpoint resume
    //    path (ContinuedProcessingTests), output delivery + orphan maintenance
    //    (OutputDeliveryAndMaintenanceTests), and core optimization logic
    //    (CoreLogicTests). App Intents resolve their dependencies from
    //    SamiIntentServices, which is injectable — so these run hermetically
    //    without touching a real Photos library.
    //
    //    This is the exact invocation README.md documents:
    //    -only-testing:SamiTests deliberately EXCLUDES SamiUITests (those launch
    //    the app and drive real UI — not a headless gate), and
    //    -parallel-testing-enabled NO because the optimizer services are
    //    process-global singletons.
    unit: {
      type: 'xcodebuild-test',
      project: 'Sami.xcodeproj',
      scheme: 'Sami',
      destination: 'platform=iOS Simulator,name=iPhone 17 Pro',
      // The Photos-library half of PhotoArchiveTests needs a simulator with
      // Photos access and would only SKIP here — reported as a pass. It runs
      // in `photos-archive` below, which provisions access and fails on skips.
      extraArgs: ['-only-testing:SamiTests', '-skip-testing:SamiTests/PhotoArchiveLibraryTests',
                  '-parallel-testing-enabled', 'NO'],
      description: 'SamiTests unit suite (Swift Testing, iOS simulator)',
      tags: ['regression'],
    },

    // ── The Photos archive pipeline against a REAL simulator photo library:
    //    an unreachable backup changes nothing, backups are checksum-verified,
    //    the compressed copy keeps date/place/favourite/albums, a Live Photo
    //    stays live, a restore is byte-for-byte the original, and the
    //    automation schedule. scripts/qa-photos-archive.sh owns its own
    //    "Sami Archive QA" simulator (grants Photos, incl. the iOS 26.5
    //    auth_version fix), FAILS if the library tests skip, and shuts the
    //    simulator down afterwards.
    'photos-archive': {
      type: 'cmd',
      cmd: './scripts/qa-photos-archive.sh',
      description: 'Photos archive pipeline on a real simulator library (fails on skips)',
      tags: ['regression'],
    },

    // ── The same, with every backup written to the NAS over SMB — the setup
    //    the feature exists for. Needs the LAN and the share's login in the
    //    Keychain (it mounts with `mount volume`), so it is not a release gate;
    //    run it when touching PhotoArchive / VerifiedCopy.
    'photos-archive-nas': {
      type: 'cmd',
      cmd: './scripts/qa-photos-archive.sh',
      env: {
        SAMI_QA_NAS_URL: process.env.SAMI_QA_NAS_URL ?? 'smb://nas.invalid/QA',
        SAMI_QA_NAS_MOUNT: process.env.SAMI_QA_NAS_MOUNT ?? '/Volumes/QA',
        SAMI_QA_ARCHIVE_ROOT: process.env.SAMI_QA_ARCHIVE_ROOT ?? '/Volumes/QA/SamiQA',
      },
      description: 'Photos archive pipeline with backups on the NAS (SMB)',
    },

    // ── macOS is BUILD-ONLY, and that is a deliberate, verified choice.
    //    Running the same bundle with -destination 'platform=macOS' does not
    //    work today: the build succeeds, but the test host never comes up —
    //    xcodebuild ends with "Sami (<pid>) encountered an error (The test
    //    runner hung before establishing connection.)" after ~5½ minutes. The
    //    macOS app apparently blocks during launch under XCTest (a TCC/Photos
    //    or iCloud stall is the likely cause). A suite that hangs for five
    //    minutes and then fails is a worse gate than no suite, and one that
    //    silently passed would be worse still — so assert only what is true:
    //    the macOS variant still COMPILES. Same build-only pattern Haven uses
    //    for its HavenMac scheme. If the launch hang is ever fixed, flip this
    //    to a full test action and drop `action`.
    macos: {
      type: 'xcodebuild-test',
      action: 'build',
      platform: 'macos',
      project: 'Sami.xcodeproj',
      scheme: 'Sami',
      destination: 'platform=macOS',
      description: 'Sami builds for macOS (test host hangs at launch — see note)',
    },
  },

  // No persistence-format migration harness exists; the regression-tagged unit
  // suites are what `soren migrate Sami` can honestly assert. (Sami DOES migrate
  // task definitions and security-scoped bookmarks out of UserDefaults into the
  // Keychain on first access — if a dedicated test for that lands, tag it
  // 'migration' and it will be picked up here automatically.)
  migration: ['unit'],

  release: { requireGreen: ['unit', 'photos-archive', 'macos'] },
};
