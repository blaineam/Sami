# Changelog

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
