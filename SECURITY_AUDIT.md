# Security Audit Report — Sami

**Date:** 2026-04-06  
**Scope:** Full codebase review of the Sami macOS/iOS media optimization app  

---

## Critical Findings

### 1. Command Injection via Shell Execution
- **File:** `Sami/Services/SVTAV1Encoder.swift` (lines 245–266)
- **Type:** OS Command Injection (CWE-78)
- **Description:** Shell commands are constructed via string interpolation using file paths and configuration values, then executed through `sh -c`. A crafted filename (e.g., `video$(rm -rf /).mov` or `"; malicious_cmd; "`) can break out of the quoted context and execute arbitrary commands.
- **Vulnerable Code:**
  ```swift
  var command = "SvtAv1EncApp"
  command += " -i \"\(inputYUV.path)\""
  command += " -b \"\(outputIVF.path)\""
  // ... more interpolated values ...
  process.arguments = ["sh", "-c", command]
  ```
- **Fix:** Use `Process.executableURL` pointing directly to the `SvtAv1EncApp` binary and pass arguments as an array via `Process.arguments`. Remove the `sh -c` wrapper entirely.

---

## High Findings

### 2. Unsafe Pointer Arithmetic Without Bounds Checking
- **File:** `Sami/Services/SVTAV1Encoder.swift` (lines 196–202)
- **Type:** Out-of-Bounds Read (CWE-125)
- **Description:** Raw pointer operations on pixel buffer data (`uvPlane.advanced(by:)`, `.load(fromByteOffset:)`) have no validation that offsets remain within the allocated buffer. A pixel buffer with an unexpected format could trigger out-of-bounds reads.
- **Fix:** Validate buffer dimensions and format before pointer access. Add explicit bounds checks.

### 3. Unchecked CMBlockBuffer Data Pointer
- **File:** `Sami/Services/SVTAV1Encoder.swift` (lines 156–167)
- **Type:** Unchecked Return Value (CWE-252)
- **Description:** `CMBlockBufferGetDataPointer` return status is not checked. The `length` value could be invalid (negative or excessively large), leading to memory corruption or denial-of-service via excessive allocation.
- **Fix:** Check the `OSStatus` return value. Validate `length > 0` and within reasonable bounds before creating `Data`.

### 4. Private API Access via KVC
- **File:** `Sami/Services/PhotosService.swift` (lines 597–607)
- **Type:** Use of Private API (CWE-676)
- **Description:** `resource.value(forKey: "fileSize")` accesses an undocumented private property on `PHAssetResource` via Key-Value Coding. This bypasses type safety, can break on OS updates, and risks App Store rejection.
- **Fix:** Use documented public APIs for obtaining asset resource file sizes.

### 5. TOCTOU Race Condition in File Operations
- **File:** `Sami/Services/FolderService.swift` (lines 295–303)
- **Type:** Time-of-Check Time-of-Use (CWE-367)
- **Description:** A non-atomic write-then-delete pattern creates a race window. Concurrent optimizations on the same file can cause data loss.
- **Fix:** Use `FileManager.replaceItemAt()` for atomic file replacement.

### 6. Path Traversal in Backup Filename Handling
- **File:** `Sami/Services/BackupService.swift` (lines 262–278)
- **Type:** Path Traversal (CWE-22)
- **Description:** The `generateUniqueURL` function uses `fileName` in `appendingPathComponent()` without sanitization. A filename containing `../../` could write files outside the intended backup directory.
- **Fix:** Sanitize filenames to remove path separators and `..` sequences. Validate the resolved URL is within the expected directory.

### 7. Security-Scoped Bookmarks Stored Unencrypted
- **Files:** `Sami/Services/FolderService.swift` (line 68), `Sami/Views/Tasks/TaskEditorView.swift` (lines 935, 998, 1041), `Sami/Views/Tasks/TaskListView.swift` (lines 472, 510)
- **Type:** Cleartext Storage of Sensitive Information (CWE-312)
- **Description:** Security-scoped bookmarks — which grant filesystem access — are stored in `UserDefaults`, which writes plaintext plist files. An attacker with filesystem access can extract these tokens.
- **Fix:** Store bookmarks in the Keychain with appropriate access control.

### 8. Missing URL Validation in Open/Drop Handlers
- **File:** `Sami/Views/MainTabView.swift` (lines 222–244)
- **Type:** Improper Input Validation (CWE-20)
- **Description:** `handleOpenURL` accepts any URL without validating file type, file size, or whether it is a directory. Processing malicious or oversized files could cause crashes or resource exhaustion.
- **Fix:** Validate file type against an allowlist, check file size limits, and confirm the URL points to a regular file.

### 9. No Timeout on External Process Execution
- **Files:** `Sami/Services/ImageOptimizer.swift` (lines 362–371), `Sami/Services/SVTAV1Encoder.swift` (line 278)
- **Type:** Uncontrolled Resource Consumption (CWE-400)
- **Description:** `process.waitUntilExit()` blocks indefinitely with no timeout. A malformed input could cause the external tool to hang forever, making the app unresponsive.
- **Fix:** Implement a timeout mechanism using `DispatchSourceTimer` or similar. Terminate the process if the timeout is exceeded.

### 10. Unencrypted Task Definitions in UserDefaults
- **File:** `Sami/Models/TaskDefinition.swift` (lines 114–128)
- **Type:** Cleartext Storage of Sensitive Information (CWE-312)
- **Description:** Task definitions — which may contain folder bookmarks and user configuration — are serialized to `UserDefaults` without encryption.
- **Fix:** Migrate to SwiftData (already in use elsewhere) or encrypt before storing.

### 11. iCloud Stats Sync Without Explicit User Consent
- **File:** `Sami/Services/CloudStatsService.swift`
- **Type:** Privacy Violation (CWE-359)
- **Description:** Optimization statistics are synced to iCloud via `NSUbiquitousKeyValueStore` without a visible user consent mechanism or opt-out toggle.
- **Fix:** Add a user-facing toggle in Settings and document the data sync in the privacy policy.
