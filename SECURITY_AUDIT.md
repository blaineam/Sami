# Security Audit Report — Sami

**Date:** 2026-04-06  
**Scope:** Full codebase review of the Sami macOS/iOS media optimization app  
**Status:** All findings remediated across two passes

---

## Pass 1 Findings (all fixed)

### 1. [CRITICAL] Command Injection via Shell Execution
- **File:** `Sami/Services/SVTAV1Encoder.swift`
- **Type:** OS Command Injection (CWE-78)
- **Description:** Shell commands constructed via string interpolation and executed through `sh -c`. Crafted filenames could execute arbitrary commands.
- **Fix:** Replaced with `Process.arguments` array. Added config validation for all numeric parameters.

### 2. [HIGH] Unsafe Pointer Arithmetic Without Bounds Checking
- **File:** `Sami/Services/SVTAV1Encoder.swift`
- **Type:** Out-of-Bounds Read (CWE-125)
- **Fix:** Added pixel format validation, plane count checks, and dimension bounds validation before pointer access.

### 3. [HIGH] Unchecked CMBlockBuffer Data Pointer
- **File:** `Sami/Services/SVTAV1Encoder.swift`
- **Type:** Unchecked Return Value (CWE-252)
- **Fix:** Added `OSStatus` return check, `length > 0` validation, and 50MB upper bound cap.

### 4. [HIGH] TOCTOU Race Condition in File Operations
- **File:** `Sami/Services/FolderService.swift`
- **Type:** Time-of-Check Time-of-Use (CWE-367)
- **Fix:** Used atomic writes (`.atomic` option) and `FileManager.replaceItemAt()` for file replacement.

### 5. [HIGH] Path Traversal in Backup Filename Handling
- **File:** `Sami/Services/BackupService.swift`
- **Type:** Path Traversal (CWE-22)
- **Fix:** Added `sanitizeFileName()` to strip directory components. Path containment check uses `standardizedFileURL` to prevent symlink bypass. Added 1000-attempt cap and fallback.

### 6. [HIGH] Security-Scoped Bookmarks Stored Unencrypted
- **Files:** `FolderService.swift`, `TaskEditorView.swift`, `TaskListView.swift`, `AppState.swift`
- **Type:** Cleartext Storage of Sensitive Information (CWE-312)
- **Fix:** All bookmark storage migrated to Keychain via `FolderService.saveBookmarkToKeychain/loadBookmarkFromKeychain`. Automatic migration from UserDefaults on first access. Legacy entries cleaned up.

### 7. [HIGH] Missing URL Validation in Open/Drop Handlers
- **File:** `Sami/Views/MainTabView.swift`
- **Type:** Improper Input Validation (CWE-20)
- **Fix:** Added `isValidMediaFile()` with extension allowlist, directory check, and 2GB size limit.

### 8. [HIGH] No Timeout on External Process Execution
- **Files:** `SVTAV1Encoder.swift`, `ImageOptimizer.swift`
- **Type:** Uncontrolled Resource Consumption (CWE-400)
- **Fix:** Added `DispatchSource` timer-based timeouts (10 min for SVT-AV1, 2 min for gifski). Process terminated on timeout.

### 9. [HIGH] Unencrypted Task Definitions in UserDefaults
- **File:** `Sami/Models/TaskDefinition.swift`
- **Type:** Cleartext Storage of Sensitive Information (CWE-312)
- **Fix:** Migrated persistence to Keychain with automatic UserDefaults migration fallback.

### 10. [HIGH] iCloud Stats Sync Without Explicit User Consent
- **File:** `Sami/Services/CloudStatsService.swift`
- **Type:** Privacy Violation (CWE-359)
- **Fix:** Added `enableCloudStatsSync` setting with UI toggle in Settings. All sync operations gated on preference.

### 11. [HIGH] Debug Logging in Release Builds
- **Files:** 12+ files across Services, Views, App layers
- **Type:** Information Exposure Through Log Files (CWE-532)
- **Fix:** All `print()`/`NSLog()` calls wrapped in `#if DEBUG` guards.

---

## Pass 2 Findings (all fixed)

### 12. [HIGH] Bookmarks Still in UserDefaults in TaskEditorView/TaskListView
- **Files:** `TaskEditorView.swift` (3 locations), `TaskListView.swift` (1 location)
- **Type:** Cleartext Storage of Sensitive Information (CWE-312)
- **Fix:** All direct `UserDefaults.standard.set(bookmarkData, ...)` calls replaced with `FolderService.saveBookmarkToKeychain()`. Stale bookmark re-creation also uses Keychain.

### 13. [HIGH] Path Traversal hasPrefix Bypass
- **File:** `Sami/Services/BackupService.swift`
- **Type:** Path Traversal (CWE-22)
- **Fix:** Replaced `hasPrefix(folder.path)` with `standardizedFileURL.path` comparison including trailing `/` to prevent prefix-collision and symlink attacks.

### 14. [HIGH] CMBlockBuffer Length DoS
- **File:** `Sami/Services/SVTAV1Encoder.swift`
- **Type:** Uncontrolled Resource Consumption (CWE-400)
- **Fix:** Added 50MB upper bound on per-sample audio data length.

### 15. [HIGH] Debug Prints in AppStoreRatingManager/SharkAnimationView/TaskEditorView/TaskListView
- **Type:** Information Exposure Through Log Files (CWE-532)
- **Fix:** Wrapped all remaining `print()`/`NSLog()` in `#if DEBUG` guards. Removed verbose diagnostic logging entirely where unnecessary.

### 16. [MEDIUM] CloudStatsService Type Parameter Injection
- **File:** `Sami/Services/CloudStatsService.swift`
- **Type:** Improper Input Validation (CWE-20)
- **Fix:** Added allowlist of valid type strings (`raw`, `heif`, `jpeg`, `png`, `gif`, `video`, `pdf`, `unknown`). Invalid types mapped to `"unknown"`.

### 17. [MEDIUM] ShortcutTaskQueue DoS via Rapid Invocation
- **File:** `Sami/Services/ShortcutTaskQueue.swift`
- **Type:** Uncontrolled Resource Consumption (CWE-400)
- **Fix:** Added 50-task queue size limit and duplicate task ID prevention.

### 18. [MEDIUM] Backup Directory Permissions
- **File:** `Sami/Services/BackupService.swift`
- **Fix:** Set POSIX permissions `0700` on created backup directories.

---

## Pass 3 Findings (all fixed)

### 19. [MEDIUM] Unvalidated Type Strings in CloudStatsService.mergeLocalStats
- **File:** `Sami/Services/CloudStatsService.swift`
- **Type:** Improper Input Validation (CWE-20)
- **Description:** `mergeLocalStats()` accepted arbitrary type strings in `typeBreakdown` without validating against the `validTypes` allowlist, unlike `recordOptimization()` which already validated.
- **Fix:** Applied same `validTypes` allowlist sanitization to type keys in the merge path.

### 20. [MEDIUM] Keychain Fallback to UserDefaults in Release Builds
- **File:** `Sami/Models/TaskDefinition.swift`
- **Type:** Cleartext Storage of Sensitive Information (CWE-312)
- **Description:** When Keychain write failed, task definitions silently fell back to unencrypted UserDefaults storage in both debug and release builds.
- **Fix:** Restricted UserDefaults fallback to `#if DEBUG` only, so release builds fail safely rather than downgrading storage security.

### 21. [LOW] Unbounded gifski Output File Read
- **File:** `Sami/Services/ImageOptimizer.swift`
- **Type:** Uncontrolled Resource Consumption (CWE-400)
- **Description:** The gifski output file was loaded entirely into memory without size validation. A crafted GIF could produce an extremely large output, exhausting memory.
- **Fix:** Added 500MB file size cap check before loading output into memory; falls back to native optimization if exceeded.

---

## Pass 4 Findings (all fixed)

### 22. [MEDIUM] Unvalidated Backup Path on Restore
- **File:** `Sami/Views/Tasks/TaskListView.swift`
- **Type:** Path Traversal (CWE-22)
- **Description:** When restoring assets from backup, the `backupPath` stored in SwiftData was used to read files without validating it was within the configured backup folder. A tampered database record could point to arbitrary files.
- **Fix:** Added path containment check using `standardizedFileURL` to verify the backup path is within the backup folder before reading.

---

## Pass 5 Findings (all fixed)

### 23. [HIGH] Force Unwrap on CGColorSpace Creation
- **File:** `Sami/Services/ImageOptimizer.swift`
- **Type:** NULL Pointer Dereference (CWE-476)
- **Description:** `CGColorSpace(name: CGColorSpace.displayP3)!` force-unwraps the color space creation. If Display P3 is unavailable, the app crashes.
- **Fix:** Replaced force unwrap with nil-coalescing fallback to `CGColorSpaceCreateDeviceRGB()`.

### 24. [MEDIUM] Unbounded PDF Page Count Causes DoS
- **File:** `Sami/Services/PDFOptimizer.swift`
- **Type:** Uncontrolled Resource Consumption (CWE-400)
- **Description:** A crafted PDF with an extreme page count (e.g. 100,000 pages) would render every page to a 2x-scale image, exhausting memory.
- **Fix:** Added 5,000-page cap on both `optimizePDF` entry points. PDFs exceeding the limit are rejected.

### 25. [MEDIUM] Division by Zero in Video Scale Factor
- **File:** `Sami/Views/Tasks/AssetComparisonView.swift` (2 locations)
- **Type:** Divide By Zero (CWE-369)
- **Description:** When `videoDuration` is 0 (malformed video), `sampleDuration` becomes 0 and `videoDuration / sampleDuration` causes a division-by-zero crash.
- **Fix:** Guard `sampleDuration > 0` before division, defaulting `scaleFactor` to 1.0.

### 26. [MEDIUM] Silent Data Loss on Keychain Failure
- **File:** `Sami/Models/TaskDefinition.swift`
- **Type:** Unchecked Error Condition (CWE-391)
- **Description:** If Keychain write fails in production, task definitions were silently lost. Previous fix overly restricted the UserDefaults fallback to DEBUG-only.
- **Fix:** Restored UserDefaults fallback for task definitions (which contain config, not secrets). Added retry on `errSecDuplicateItem`. Bookmark data remains Keychain-only.

---

## Pass 6 Findings (all fixed)

### 27. [HIGH] Unbounded File Load Into Memory (Multiple Files)
- **Files:** `FolderService.swift`, `QuickTaskView.swift`, `BackupService.swift`
- **Type:** Uncontrolled Resource Consumption (CWE-400)
- **Description:** `Data(contentsOf:)` loaded entire files into memory without size validation. A multi-gigabyte file (e.g. large RAW image, PDF, or file with faked extension) could exhaust memory and crash the app. MainTabView's 2GB drag-drop validation was bypassed by folder-based and quick task paths.
- **Fix:** Added 2GB file size cap before all `Data(contentsOf:)` calls. FolderService returns a failure result, QuickTaskView skips the file, BackupService throws `backupFailed`.

### 28. [MEDIUM] Missing Temp File Cleanup on AV1 Encoding Error
- **File:** `Sami/Services/VideoOptimizer.swift`
- **Type:** Incomplete Cleanup (CWE-459)
- **Description:** The temp `.mov` file created for SVT-AV1 encoding was only cleaned up on the success path. If `exportForAV1Encoding` or `encodeVideo` threw, the temp file was orphaned.
- **Fix:** Replaced inline cleanup with `defer` block to ensure cleanup on all paths.

---

## Accepted Risks

### PHAssetResource File Size via KVC
- **File:** `Sami/Services/PhotosService.swift`
- **Note:** `resource.value(forKey: "fileSize")` uses an undocumented KVC property. There is no public API alternative for `PHAssetResource` file size. This is the standard community workaround and is used by many shipping apps. Risk accepted.

### OptimizationSettings in UserDefaults
- **Note:** Non-sensitive user preferences (quality sliders, resolution caps) remain in UserDefaults. These contain no secrets or access tokens.

### AppStoreRatingManager Tracking in UserDefaults
- **Note:** Launch counts and dates are non-sensitive operational counters with no privacy implications.
