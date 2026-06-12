# Changelog

## Unreleased (build 35)

### Changed
- **Optimize Media long conversions now continue in the background (iOS 26 `BGContinuedProcessingTask`).** Build 34 staged a predicted-long encode (>150 s) into a silent queued job that only ran the next time Sami opened. The intent now submits a continued-processing task instead: the system shows its progress pill driven by the **real encoder progress** (AVAssetWriter/SVT-AV1 fraction, 100 units per file, monotonic), the shortcut returns immediately, and a local notification fires when the encode finishes or fails. A backgrounded intent first hops to the foreground (`supportedModes = [.background, .foreground(.dynamic)]` + `continueInForeground`) because continued-processing submissions are made on behalf of the foregrounded app. The request uses the `.fail` strategy and asks for **no GPU resource** (Sami's encodes are media-engine work): if the system declines the submission, the foreground hop is denied, or the platform has no continued processing (macOS), the build-34 queued-job path is used unchanged.

### Added
- `BGTaskSchedulerPermittedIdentifiers` wildcard `com.blainemiller.Sami.continued.*` (Info.plist); every encode runs under a one-shot `com.blainemiller.Sami.continued.<job UUID>` instance identifier (continued tasks register at submit time and an identifier can only ever be registered once).
- **Shortcut job visibility.** New `ShortcutJobActivityBoard` persists queued/running/completed/failed state (+ live progress and detail) for jobs started from Shortcuts. The in-app task list shows a live progress row that mirrors the system pill while a background encode runs, "Runs the next time Sami opens" for queued one-offs, and the failure reason for failed ones; **Get Job Status** now reports "Optimizing — N% (file)" for running background encodes and "Failed — reason" for failed ones (until a newer run supersedes the record). Completed continued runs stamp the job's normal last-run summary.
- Completion/failure local notifications for background optimizations (`NotificationService: ShortcutOptimizationNotifying`; permission is requested when the task is submitted, while the app is foregrounded).
- **Expiration safety:** if the system expires the continued task mid-batch the encode cancels cleanly — outputs are written atomically and originals deleted only after a file fully succeeds — and the remaining files are re-queued on the build-34 queued path, so the work is never lost.

### Fixed
- Stale shortcut-job rows: starting an in-app run for a job now clears its shortcut-activity record, so a drained queued one-off (or a re-run after a background failure) no longer shows an outdated "queued"/"failed" line in the task list.

### Developer
- Everything is testable without BGTaskScheduler: `LongEncodePolicy` (pure decision function), `ContinuedProcessingScheduling`/`ContinuedProcessingTaskHandle` seams (production wraps `BGTaskScheduler`/`BGContinuedProcessingTask`, iOS-only), `ContinuedOptimizationRunner` with injected optimizer/board/notifier/store/requeue, new `SamiIntentServices` hooks (`continuedProcessingSupported`, `startContinuedOptimization`, `jobActivity`), and `OneOffShortcutJobFactory.makeStagedJob`/`discardStagedJob` (staging split from queueing; rejected submissions roll the staged job back). New `ContinuedProcessingTests` suite — 22 tests covering the policy matrix, the activity board (ordering, clamping, bounding, change notifications), the intent's long-conversion dispatch (foreground hop, declined hop, rejected submission, unsupported platform), the runner (success with real-progress mapping, multi-file titles, encoder failure, expiration requeue, rejected submission), and Get Job Status activity reporting. SamiTests: 34 → 56 tests, all hermetic.

## Unreleased (build 34)

### Fixed
- **Optimize Media (Shortcuts) no longer times out on videos.** The intent previously only advanced its progress once per *file*, so a multi-minute video encode looked stalled and Shortcuts killed the intent. It now pipes the real encoder progress (AVAssetWriter / SVT-AV1 fraction from `VideoOptimizer`) into the intent's `ProgressReportingIntent` progress — 100 sub-units per file, monotonic, throttled to whole-percent updates — so Shortcuts sees steady forward movement for the entire encode. Images and PDFs still advance one step per file.

### Added
- **Safety valve for very long conversions** (Optimize Media intent): before converting, each video's duration is probed (metadata read) and the encode time predicted — H.264/HEVC ≈ real time on the hardware encoder (conservative), SVT-AV1 ≈ 8× real time. If any file is predicted to take **more than 150 s (2.5 minutes — `SamiIntentServices.longConversionThreshold`; Shortcuts kills foreground app intents around the 3-minute mark)**, nothing is converted inline: the whole batch is staged into the app container, wrapped in a one-off local-folder job (preview off, fully permissive filters, the chosen profile's settings), saved to the job store, and enqueued on the existing Shortcuts task queue (`OneOffShortcutJobFactory`). The intent returns immediately with "Optimizing in Sami — check Job Status for '<job name>'", and the job runs through the normal queued-task path next time the app is active (background processing on iOS). Unreadable/garbage video bytes degrade to a nil prediction and run inline as before.

### Developer
- `OnTheFlyOptimizing` gained two seams: `onProgress` (per-file conversion fraction) and `predictedConversionSeconds` (safety-valve probe); `SamiIntentServices.enqueueLongConversionJob` is the mockable fallback hook. New hermetic tests cover mid-encode progress mapping (including monotonicity under out-of-order callbacks), per-file stepping for images/PDFs, the long-path fallback (whole batch enqueued, nothing converted inline), the exact-threshold boundary (still inline), and nil predictions for non-videos/unreadable bytes.
- Removed leftover Xcode template scaffolding: `Sami/Item.swift` (unused SwiftData `Item` model), `Sami/ContentView.swift` (unused template list view — the app's entry is `SamiApp` → `MainTabView`), and the empty `SamiTests/SamiTests.swift` example test. Dropped their now-dead exclusion patterns from `scripts/coverage-check.sh`.
- **App-logic coverage gate** (`scripts/coverage-check.sh`, wired into `.local-ci.conf` as `PREBUILD_CMD`): runs the hermetic `SamiTests` suite with coverage and fails the release pipeline if app-logic line coverage drops below 50% (ratchet — raise as coverage grows, never lower). App-logic = everything except SwiftUI view bodies, the app shell, Photos/AVFoundation/encoder-bound service internals, and other documented exclusions listed in the script.
- New `CoreLogicTests` suite (5 tests): `MediaTypeFilter` matching, `MediaResourceType` UTI mapping (including the `public.mpeg-4` regression case), `TaskOptimizationConfig` ↔ `OptimizationSettings` mapping, `TaskDefinition` legacy-payload decoding (notification-flag migration, optionless `.localFolder`), and `OptimizationResult`/`OptimizationSummary` math. Gated app-logic coverage: 25.1% → 52.7%.

## 1.2.0 (build 32) — 2026-06-11

### Added
- **Full App Intents / Shortcuts support** (iOS 26 wave):
  - **Create Optimization Job** — creates a Photos Library job with the real model's parameters: media-type filters (photos/videos/PDFs), age window, minimum file size, image quality, video codec/resolution/frame-rate caps, preview requirement, and enabled state. Returns the job entity.
  - **Run Sami Task** (existing) — queues a job for background processing.
  - **List Jobs** — returns all jobs (optionally enabled-only) as entities for chaining.
  - **Get Job Status** — Queued / Disabled / Idle with last-run time / Never run.
  - **Optimize Media** — runs image (JPEG/PNG/GIF/RAW), video, and PDF files straight through Sami's real optimizers with a chosen **Preference Profile** (your global settings or any job's profile) and returns the optimized files. Reports progress.
  - **Get Setting / Set Setting** — curated global settings (image/video quality, auto video quality, codec, max resolution, max frame rate, time window, resource usage, backup toggle). The security-scoped backup folder bookmark is never exposed.
  - App Shortcuts: "Run Sami task" and new "Optimize media with Sami".
  - Jobs and preference profiles are donated to Spotlight (IndexedEntity) at launch and whenever jobs change.

### Fixed
- Two main-actor isolation warnings in `OptimizationSettings.readShowMenuBarExtraAtLaunch()` (would be errors in Swift 6 mode).

### Notes
- Jobs created from Shortcuts always use the Photos Library source; local-folder jobs need a security-scoped folder bookmark that can only be granted through the app's folder picker.

## 1.1.0 (build 10)
- Watched folders, run conditions, resource usage levels, backup service, screenshot automation.
