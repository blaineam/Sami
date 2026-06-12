# Changelog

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
