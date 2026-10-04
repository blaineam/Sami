# Sami

Sami is a media optimizer for iPhone, iPad, and Mac. It hunts down oversized media — RAW/JPEG/PNG/GIF images, videos, and PDFs — in your Photos Library and local/watched folders, and re-encodes them (HEIF images, H.264/HEVC/AV1 video via AVFoundation + bundled SVT-AV1, recompressed PDFs) to reclaim space, with optional backups, previews before changes, run conditions (power/network), and scheduled or folder-watch automation.

## Core concepts

- **Jobs ("Tasks", `TaskDefinition`)** — reusable optimization configurations: a source (Photos Library or a local folder), album include/exclude rules, media-type/size/age/favorite filters, per-job optimization config, automation rules, and run history. Persisted encrypted in the Keychain.
- **Preference profiles** — the global `OptimizationSettings` plus each job's `TaskOptimizationConfig`; both are selectable in the Optimize Media intent.
- **Optimizers** — `ImageOptimizer` (RAW→HEIF, JPEG/PNG/GIF recompression, HDR preserved), `VideoOptimizer` (codec/resolution/frame-rate caps, HDR-aware, SVT-AV1 for AV1), `PDFOptimizer`.
- **Execution** — `TaskExecutor` runs every task (task list, schedule, iPhone background launch) without needing a window. `AutomationScheduler` starts due Daily/Weekly/Monthly tasks while Sami runs, and `BackgroundRunner` books a `BGProcessingTask` for them on iOS (photos only in the background — no GPU or video encoding there; videos and Live Photos wait for the foreground).
- **Photos pipeline** (`PhotoLibraryPipeline`) — compress to temp → back up and verify → add the copy (same date, place, favourite, hidden, albums) → queue the original in the "Sami Deletion Queue" album. A task that backs up never replaces without a verified backup: an unreachable/full destination stops the run with nothing changed.
- **Archive** (`PhotoArchive`) — every stored original (photo, RAW alternate, Live Photo video, edited render + adjustments) exported through `PHAssetResourceManager`, copied with `VerifiedCopy` (fsync, `F_NOCACHE` read-back, SHA-256), into `YYYY/MM/DD/` with a `.sami.json` manifest (dates, location, favourite, albums, iCloud identifiers, checksums, replacement identifier) and a `.sami.jpg` preview. `BackupBrowserView` / `ArchiveRestorer` browse a destination and put originals back, re-checking checksums.
