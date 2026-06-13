# Sami

Sami is a media optimizer for iPhone, iPad, and Mac. It hunts down oversized media — RAW/JPEG/PNG/GIF images, videos, and PDFs — in your Photos Library and local/watched folders, and re-encodes them (HEIF images, H.264/HEVC/AV1 video via AVFoundation + bundled SVT-AV1, recompressed PDFs) to reclaim space, with optional backups, previews before changes, run conditions (power/network), and scheduled or folder-watch automation.

## Core concepts

- **Jobs ("Tasks", `TaskDefinition`)** — reusable optimization configurations: a source (Photos Library or a local folder), album include/exclude rules, media-type/size/age/favorite filters, per-job optimization config, automation rules, and run history. Persisted encrypted in the Keychain.
- **Preference profiles** — the global `OptimizationSettings` plus each job's `TaskOptimizationConfig`; both are selectable in the Optimize Media intent.
- **Optimizers** — `ImageOptimizer` (RAW→HEIF, JPEG/PNG/GIF recompression, HDR preserved), `VideoOptimizer` (codec/resolution/frame-rate caps, HDR-aware, SVT-AV1 for AV1), `PDFOptimizer`.

## Shortcuts / App Intents (1.2.0+)

| Intent | What it does |
| --- | --- |
| **Create Optimization Job** | Creates a Photos Library job with filters + optimization settings; returns the job entity. |
| **Run Sami Task** | Queues a job for background processing. |
| **List Jobs** | Returns all jobs (optionally enabled-only). |
| **Get Job Status** | Optimizing (live %, background encodes) / Queued / Paused (resumes on open) / Failed / Disabled / Idle (last run) / Never run. |
| **Optimize Media** | Optimizes image/video/PDF files with a preference profile; returns the optimized files. Long video encodes continue in the background as an iOS 26 continued-processing task (system progress pill + completion notification). The encode survives backgrounding via a progress keepalive; if the system reclaims the task (e.g. the device locks) the job is checkpointed and **resumes from where it left off** the next time Sami foregrounds, and the in-app live progress row appears immediately on foreground. Falls back to a queued Sami job (visibly, with a notification) when the system declines. Background-delivered outputs land back in Photos (camera-roll sources) or in the Files-visible `Documents/Optimized` folder, and the completion notification says which. |
| **Get / Set Setting** | Curated global optimization settings (no secrets/bookmarks). |

Jobs and profiles are indexed in Spotlight. App Shortcuts: "Run Sami task", "Optimize media with Sami".

## Development

- Open `Sami.xcodeproj` (filesystem-synchronized groups). iOS/iPadOS/macOS (+ visionOS family).
- Unit tests (Swift Testing): `xcodebuild test -project Sami.xcodeproj -scheme Sami -only-testing:SamiTests -parallel-testing-enabled NO -destination 'platform=iOS Simulator,name=iPad Pro 11-inch (M5)'`
- App Intents resolve dependencies from `SamiIntentServices` (`Sami/Intents/SamiIntentServices.swift`) — job store, optimizer, settings, and Shortcuts queue are all injectable for hermetic tests.

See [CHANGELOG.md](CHANGELOG.md) and `docs/` for App Store screenshot automation.
