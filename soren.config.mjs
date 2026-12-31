// soren.config.mjs — QA suites for Sami.
//
// Run locally:   node ../../_shared/soren/soren.mjs run Sami
//                node ../../_shared/soren/soren.mjs run Sami unit
//                node ../../_shared/soren/soren.mjs run Sami ipad
//                node ../../_shared/soren/soren.mjs run Sami coverage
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
    // ── The real gate: SamiTests (Swift Testing, 420 tests in 62 suites as of 2026-10-05) on the
    //    iOS simulator. Beyond the App Intents surface, continued processing,
    //    output delivery, the media converters and the tag editor, it covers
    //    the data-safety core hermetically on temp folders and in-memory
    //    stores: folder replace/backup ordering (FolderReplaceSafetyTests),
    //    Keychain persistence + UserDefaults migration
    //    (PersistenceMigrationTests), never re-compressing a copy and the
    //    verified-backup deletion set, restore checksum refusal
    //    (OptimizedStoreAndRestoreTests), optimizer metadata/caps/PDF pages
    //    (OptimizerCorrectnessTests), run conditions, progress math and whole
    //    folder-task runs through TaskExecutor (ExecutionEngineTests), and
    //    background booking, folder watching and the Shortcuts queue
    //    (AutomationAndWatchingTests). App Intents resolve their dependencies
    //    from SamiIntentServices, which is injectable. Keychain tests use their
    //    own service names and defaults suites, never the host app's.
    //
    //    This is the exact invocation README.md documents:
    //    -only-testing:SamiTests deliberately EXCLUDES SamiUITests (those launch
    //    the app and drive real UI — not a headless gate), and
    //    -parallel-testing-enabled NO because the optimizer services are
    //    process-global singletons.
    unit: {
      buildGroup: 'unit',   // one compile shared by unit, ipad, migration (same scheme, platform, signing)
      type: 'xcodebuild-test',
      project: 'Sami.xcodeproj',
      scheme: 'Sami',
      destination: 'platform=iOS Simulator,name=iPhone 17 Pro,OS=27.0',
      // The Photos-library half of PhotoArchiveTests needs a simulator with
      // Photos access and would only SKIP here — reported as a pass. It runs
      // in `photos-archive` below, which provisions access and fails on skips.
      extraArgs: ['-only-testing:SamiTests', '-skip-testing:SamiTests/PhotoArchiveLibraryTests',
                  '-parallel-testing-enabled', 'NO'],
      // Signed (simulator signing: dev cert + entitlements, no provisioning
      // round-trip): the Keychain persistence and folder-run tests need the
      // app's keychain entitlement, which an unsigned build lacks
      // (errSecMissingEntitlement, -34018).
      signing: { team: '8ZVSPZYSVF' },
      // Unit-only figure: the SwiftUI views (about half the app) are driven by
      // the UI suites, so this is the logic-only slice. all-iphone is the app-wide figure.
      coverageFloor: 25,
      description: 'SamiTests unit suite (Swift Testing, iPhone simulator)',
      tags: ['regression'],
    },

    // ── iPadOS gets its own gate: the same bundle on an iPad simulator, so a
    //    regression that only shows on iPad (size classes, the iPad test host)
    //    can't ship on the iPhone suite's say-so. Run it after `unit`, not
    //    beside it — one simulator at a time.
    ipad: {
      buildGroup: 'unit',   // one compile shared by unit, ipad, migration (same scheme, platform, signing)
      type: 'xcodebuild-test',
      project: 'Sami.xcodeproj',
      scheme: 'Sami',
      destination: 'platform=iOS Simulator,name=iPad Pro 13-inch (M5),OS=27.0',
      extraArgs: ['-only-testing:SamiTests', '-skip-testing:SamiTests/PhotoArchiveLibraryTests',
                  '-parallel-testing-enabled', 'NO'],
      signing: { team: '8ZVSPZYSVF' },
      coverageFloor: 25,
      description: 'SamiTests unit suite on an iPad simulator',
      tags: ['regression'],
    },

    // ── The persistence/migration slice on its own, for `soren migrate Sami`:
    //    task definitions and folder bookmarks in the Keychain and their move
    //    out of UserDefaults, and settings round-trips (incl. the known-issue
    //    1.0 payload). Also part of `unit`.
    migration: {
      buildGroup: 'unit',   // one compile shared by unit, ipad, migration (same scheme, platform, signing)
      type: 'xcodebuild-test',
      project: 'Sami.xcodeproj',
      scheme: 'Sami',
      destination: 'platform=iOS Simulator,name=iPhone 17 Pro,OS=27.0',
      extraArgs: ['-only-testing:SamiTests/PersistenceMigrationTests', '-parallel-testing-enabled', 'NO'],
      signing: { team: '8ZVSPZYSVF' },
      description: 'Keychain persistence and UserDefaults migration tests',
      tags: ['migration'],
    },

    // ── App-logic line-coverage ratchet (scripts/coverage-check.sh): runs
    //    SamiTests with coverage on and fails if app-logic coverage drops
    //    below MIN_COVERAGE. Services with hermetic tests (FolderService,
    //    BackupService, PDFOptimizer, RunConditions, VolumeInfo,
    //    ShortcutTaskQueue, OptimizedAssetStore) count toward it.
    coverage: {
      type: 'cmd',
      cmd: './scripts/coverage-check.sh',
      description: 'App-logic line coverage ratchet (SamiTests with coverage)',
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

    // ── Sami Delete Helper (DeleteHelper/): the separate Mac app that confirms the
    //    system's "Allow Sami to delete…" Photos sheet for a deletion Sami just asked for.
    //    `delete-helper-unit` is the guard logic (which sheet may ever be pressed) on this Mac.
    'delete-helper-unit': {
      type: 'cmd',
      cmd: 'swift',
      args: ['test'],
      cwd: 'DeleteHelper',
      description: 'Delete Helper guard logic (Swift Testing, no UI, no Photos)',
      tags: ['regression'],
    },

    //    `delete-helper-vm` runs the real helper end to end INSIDE the macOS QA VM, never on
    //    this Mac: builds the helper and a QA stand-in for Sami, copies them over SSH, starts the
    //    helper as a launchd agent, creates throwaway photos in the VM's own library, deletes
    //    1/2/3/5 of them with the helper armed, and checks the negative cases (wrong count is
    //    refused, nothing on screen expires). Needs the VM up and a one-time Accessibility grant
    //    for "Sami Delete Helper" in it; skips (never passes) when those are missing.
    'delete-helper-vm': {
      type: 'cmd',
      cmd: './DeleteHelper/Scripts/qa-vm.sh',
      description: 'Delete Helper end to end in the macOS QA VM (skips without the VM)',
    },

    // ── macOS: `macos` proves the app still compiles for the Mac;
    //    `macos-unit` runs the whole SamiTests bundle on the Mac host.
    //
    //    The Mac test host used to hang at launch ("The test runner hung
    //    before establishing connection"): AppState.init read the saved tasks
    //    from the login Keychain, and an item the real (differently signed)
    //    Sami created makes a test build's read wait on a Keychain prompt
    //    nobody answers. A unit-test host now uses its own Keychain services
    //    (SamiTestHost: com.sami.tasks.unit-tests, …bookmarks.unit-tests,
    //    …tmdb.unit-tests), so it never touches the person's items.
    //
    //    Unsigned on purpose (Soren's default): an unsigned build is not
    //    sandboxed, so its defaults and Application Support land outside the
    //    real app's container (~/Library/Containers/com.blainemiller.Sami) and
    //    a test run cannot overwrite the owner's Sami data.
    macos: {
      type: 'xcodebuild-test',
      action: 'build',
      platform: 'macos',
      project: 'Sami.xcodeproj',
      scheme: 'Sami',
      destination: 'platform=macOS',
      description: 'Sami builds for macOS',
    },
    'macos-unit': {
      type: 'xcodebuild-test',
      platform: 'macos',
      project: 'Sami.xcodeproj',
      scheme: 'Sami',
      destination: 'platform=macOS',
      extraArgs: ['-only-testing:SamiTests', '-skip-testing:SamiTests/PhotoArchiveLibraryTests',
                  '-parallel-testing-enabled', 'NO'],
      coverageFloor: 26,
      vm: true,  // tests run in the UTM QA guest, never against the real Sami's bundle id / keychain
      description: 'SamiTests unit suite on the Mac (tests run in the QA VM; incl. MacPlatformTests)',
      tags: ['regression'],
    },

    // ── UI tests (SamiUITests, XCUITest) — every screen and key flow, on each
    //    platform Sami ships. The app launches in its DEBUG-only UI-test mode
    //    (-UITestMode, Sami/Helpers/SamiUITestMode.swift): tasks and folder
    //    bookmarks in Keychain services of their own (*.ui-tests), settings in
    //    a defaults suite of its own, run history in memory, statistics in an
    //    in-memory stand-in for iCloud — all wiped at each launch — small
    //    fixture files under the temporary directory, no Photos or
    //    notification prompts, no Spotlight, schedule, folder watching or
    //    background booking, and no animations. Release builds compile that
    //    mode out.
    //
    //    Dedicated simulators, so another agent's UI suite on the shared
    //    default devices can't rotate or relaunch under these. Create once:
    //      xcrun simctl create "Sami UI iPhone 17 Pro" "iPhone 17 Pro" com.apple.CoreSimulator.SimRuntime.iOS-27-0
    //      xcrun simctl create "Sami UI iPad Pro 13-inch (M5)" "iPad Pro 13-inch (M5)" com.apple.CoreSimulator.SimRuntime.iOS-27-0
    //    Signed for the Keychain entitlement the test-mode tasks and bookmarks
    //    need. Two template tests are left to an Xcode run and skipped here:
    //    testLaunchPerformance (five launches under `measure`) and
    //    SamiUITestsLaunchTests (one launch per language, appearance and
    //    orientation — dozens of launches, minutes on their own).
    ui: {
      type: 'xcodebuild-test',
      project: 'Sami.xcodeproj',
      scheme: 'Sami',
      destination: 'platform=iOS Simulator,name=Sami UI iPhone 17 Pro,OS=27.0',
      shutdownSimulator: true,
      derivedDataPath: '/tmp/sami-ui-dd-ios',
      extraArgs: ['-only-testing:SamiUITests', '-skip-testing:SamiUITests/SamiUITests/testLaunchPerformance',
                  '-skip-testing:SamiUITests/SamiUITestsLaunchTests',
                  '-parallel-testing-enabled', 'NO'],
      signing: { team: '8ZVSPZYSVF' },
      description: 'SamiUITests on an iPhone simulator (UI-test mode, fixtures, no prompts)',
      tags: ['ui'],
    },
    'ui-ipad': {
      type: 'xcodebuild-test',
      project: 'Sami.xcodeproj',
      scheme: 'Sami',
      destination: 'platform=iOS Simulator,name=Sami UI iPad Pro 13-inch (M5),OS=27.0',
      shutdownSimulator: true,
      derivedDataPath: '/tmp/sami-ui-dd-ipad',
      extraArgs: ['-only-testing:SamiUITests', '-skip-testing:SamiUITests/SamiUITests/testLaunchPerformance',
                  '-skip-testing:SamiUITests/SamiUITestsLaunchTests',
                  '-parallel-testing-enabled', 'NO'],
      signing: { team: '8ZVSPZYSVF' },
      description: 'SamiUITests on an iPad simulator',
      tags: ['ui'],
    },
    //    The Mac: an XCUITest runner must be signed to launch at all (Soren
    //    passes CODE_SIGNING_ALLOWED=NO and later settings win), so ad-hoc
    //    signed — WITHOUT the app's entitlements, so the build is not
    //    sandboxed and never opens the real app's container
    //    (~/Library/Containers/com.blainemiller.Sami). With the UI-test mode's
    //    own Keychain services, defaults suite and in-memory stores, a run
    //    never reads or writes the owner's real Sami data.
    'ui-mac': {
      type: 'xcodebuild-test',
      platform: 'macos',
      project: 'Sami.xcodeproj',
      scheme: 'Sami',
      destination: 'platform=macOS',
      derivedDataPath: '/tmp/sami-ui-dd-mac',
      extraArgs: ['CODE_SIGNING_ALLOWED=YES', 'CODE_SIGN_IDENTITY=-', 'CODE_SIGN_ENTITLEMENTS=', 'ENABLE_APP_SANDBOX=NO',
                  '-only-testing:SamiUITests', '-skip-testing:SamiUITests/SamiUITests/testLaunchPerformance',
                  '-skip-testing:SamiUITests/SamiUITestsLaunchTests',
                  '-parallel-testing-enabled', 'NO'],
      description: 'SamiUITests on the Mac (incl. MacWindowTests)',
      tags: ['ui'],
    },
    //    One coverage figure for the app: the unit and UI suites in a single
    //    invocation (Soren records coverage per suite and does not merge
    //    suites). The Photos-library half of PhotoArchiveTests runs in
    //    photos-archive.
    'all-iphone': {
      type: 'xcodebuild-test',
      project: 'Sami.xcodeproj',
      scheme: 'Sami',
      destination: 'platform=iOS Simulator,name=Sami UI iPhone 17 Pro,OS=27.0',
      shutdownSimulator: true,
      derivedDataPath: '/tmp/sami-ui-dd-ios',
      extraArgs: ['-only-testing:SamiTests', '-only-testing:SamiUITests',
                  '-skip-testing:SamiTests/PhotoArchiveLibraryTests',
                  '-skip-testing:SamiUITests/SamiUITests/testLaunchPerformance',
                  '-skip-testing:SamiUITests/SamiUITestsLaunchTests',
                  '-parallel-testing-enabled', 'NO'],
      signing: { team: '8ZVSPZYSVF' },
      // Measured 70.6% on 2026-10-14 (first per-file measurement).
      coverageFloor: 68,
      description: 'SamiTests + SamiUITests together on iPhone — the app-wide line coverage figure',
      // 'manual' keeps it out of Hopps' automatic QA: its constituents (unit + UI) already run there and Hopps
      // unions their per-line coverage by file, so this repeats ~15 min of work for the same figure. Run it by hand.
      tags: ['ui', 'coverage', 'manual'],
    },
  },

  // `soren migrate Sami`: the dedicated persistence/migration slice (Keychain
  // task definitions and bookmarks moving out of UserDefaults, settings
  // decoding) plus the full unit suite.
  migration: ['migration', 'unit'],

  release: { requireGreen: ['unit', 'ipad', 'photos-archive', 'macos', 'macos-unit', 'coverage', 'ui', 'ui-ipad', 'ui-mac'] },
};
