import Foundation
import UniformTypeIdentifiers

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Service for backing up original files before optimization
actor BackupService {
    private var cachedBackupURL: URL?

    // MARK: - Folder Selection

    #if os(macOS)
    /// Select a backup folder using NSOpenPanel (macOS)
    func selectBackupFolder() async throws -> URL {
        #if DEBUG
        NSLog("🟢 BackupService.selectBackupFolder() STARTED")
        #endif

        let url = try await MainActor.run {
            #if DEBUG
            NSLog("🟡 Creating NSOpenPanel...")
            #endif
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = false
            panel.canCreateDirectories = true
            panel.title = "Select Backup Folder"
            panel.message = "Choose a folder to store backup copies of original files"
            panel.prompt = "Select"

            #if DEBUG
            NSLog("🟡 Running modal dialog...")
            #endif
            let response = panel.runModal()
            #if DEBUG
            NSLog("🟡 Modal response: %d (OK=%d, Cancel=%d)", response.rawValue, NSApplication.ModalResponse.OK.rawValue, NSApplication.ModalResponse.cancel.rawValue)
            #endif

            if response == .OK {
                if let selectedURL = panel.url {
                    #if DEBUG
                    NSLog("✅ User selected folder: %@", selectedURL.path)
                    #endif
                    return selectedURL
                } else {
                    #if DEBUG
                    NSLog("❌ Response was OK but URL is nil!")
                    #endif
                    throw BackupServiceError.selectionCancelled
                }
            } else {
                #if DEBUG
                NSLog("⚠️ User cancelled or closed dialog")
                #endif
                throw BackupServiceError.selectionCancelled
            }
        }

        #if DEBUG
        NSLog("🟢 Back in selectBackupFolder, got URL: %@", url.path)
        print("📁 BackupService: Folder selected: \(url.path)")
        print("📁 BackupService: Attempting to save bookmark...")
        #endif

        // Save security-scoped bookmark
        do {
            try await MainActor.run { try FolderService.saveBookmark(for: url, key: BookmarkKeys.backupFolder) }
            #if DEBUG
            print("✅ BackupService: Bookmark saved successfully")
            #endif
            cachedBackupURL = url

            // Immediately test if we can restore it
            if let restored = try await MainActor.run(body: { try FolderService.restoreBookmark(for: BookmarkKeys.backupFolder) }) {
                #if DEBUG
                print("✅ BackupService: Bookmark restoration test PASSED - URL: \(restored.path)")
                #endif
            } else {
                #if DEBUG
                print("❌ BackupService: Bookmark restoration test FAILED - returned nil")
                #endif
            }

            return url
        } catch {
            #if DEBUG
            print("❌ BackupService: Failed to save bookmark - \(error.localizedDescription)")
            if let nsError = error as NSError? {
                print("   Error domain: \(nsError.domain), code: \(nsError.code)")
                print("   User info: \(nsError.userInfo)")
            }
            #endif
            throw error
        }
    }
    #endif

    // MARK: - Bookmark Management

    /// Get the currently configured backup folder URL
    /// Returns nil if no folder is configured or if bookmark resolution fails
    func getBackupFolder() async -> URL? {
        if let cached = cachedBackupURL {
            return cached
        }

        do {
            guard let url = try await MainActor.run(body: { try FolderService.restoreBookmark(for: BookmarkKeys.backupFolder) }) else {
                #if DEBUG
                print("⚠️ BackupService: No backup folder configured")
                #endif
                return nil
            }

            cachedBackupURL = url
            return url
        } catch {
            #if DEBUG
            print("❌ BackupService: Failed to restore backup folder bookmark - \(error.localizedDescription)")
            #endif
            if let nsError = error as NSError? {
                #if DEBUG
                print("   Error domain: \(nsError.domain), code: \(nsError.code)")
                #endif

                // Handle specific error cases
                switch nsError.code {
                case 100002:
                    #if DEBUG
                    print("   → Security-scoped bookmark issue. The backup folder may need to be re-selected.")
                    #endif
                case 259, 260, 261:
                    #if DEBUG
                    print("   → Corrupted or invalid bookmark data. Clearing bookmark - please re-select backup folder.")
                    #endif
                    // Clear the corrupted bookmark
                    await MainActor.run {
                        FolderService.deleteBookmark(for: BookmarkKeys.backupFolder)
                    }
                default:
                    #if DEBUG
                    print("   → Bookmark restoration failed. Backup will be skipped.")
                    #endif
                }
            }
            // Don't throw - just return nil to skip backup gracefully
            return nil
        }
    }

    /// Clear the backup folder setting
    func clearBackupFolder() async {
        await MainActor.run { FolderService.deleteBookmark(for: BookmarkKeys.backupFolder) }
        cachedBackupURL = nil
    }

    // MARK: - Backup Operations

    /// Backup an image from PhotosKit before optimization
    /// Returns backup URL on success, nil on failure (doesn't throw - failures are logged)
    func backupImage(
        data: Data,
        fileName: String,
        creationDate: Date?
    ) async -> URL? {
        guard let backupFolder = await getBackupFolder() else {
            #if DEBUG
            print("⏭️ BackupService: Skipping backup for \(fileName) - no backup folder available")
            #endif
            return nil
        }

        do {
            let backupURL = try await performBackup(
                data: data,
                fileName: fileName,
                creationDate: creationDate,
                to: backupFolder
            )
            #if DEBUG
            print("✅ BackupService: Backed up \(fileName) to \(backupURL.path)")
            #endif
            return backupURL
        } catch {
            #if DEBUG
            print("❌ BackupService: Failed to backup \(fileName) - \(error.localizedDescription)")
            #endif
            // Don't throw - backup failure shouldn't stop optimization
            return nil
        }
    }

    /// Backup a file from disk before optimization
    /// Throws an error if backup is configured but fails - optimization should NOT proceed without backup
    /// Note: Assumes the source file's parent folder is already being accessed (via task-level access)
    func backupFile(at url: URL, creationDate: Date?) async throws -> URL? {
        guard let backupFolder = await getBackupFolder() else {
            // No backup folder configured - return nil to allow optimization without backup
            return nil
        }

        // Sanity-check the source. Previous iterations capped this at 2 GB because the
        // backup path loaded the whole file into memory; the streaming rewrite removed
        // that constraint, so the cap just caused spurious failures on long videos.
        // We still require a positive size (zero-byte files aren't worth backing up).
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = attrs[.size] as? Int64 ?? 0
        guard fileSize > 0 else {
            throw BackupServiceError.backupFailed("Source file is empty or unreadable")
        }

        // Use streaming + throttling so network-mounted backup volumes (NAS / SMB /
        // iCloud) don't get saturated by back-to-back bulk writes.
        let dateFolder = try createDateFolder(in: backupFolder, for: creationDate)
        let destinationURL = generateUniqueURL(in: dateFolder, fileName: url.lastPathComponent)
        try await streamCopy(from: url, to: destinationURL, totalBytes: fileSize)
        return destinationURL
    }

    /// Backup a video file before optimization
    /// Returns backup URL on success, nil on failure (doesn't throw - failures are logged)
    /// Note: Assumes backupFolder is already being accessed (via AppState.init())
    func backupVideo(at url: URL, creationDate: Date?) async -> URL? {
        guard let backupFolder = await getBackupFolder() else {
            #if DEBUG
            print("⏭️ BackupService: Skipping backup for \(url.lastPathComponent) - no backup folder available")
            #endif
            return nil
        }

        do {
            let dateFolder = try createDateFolder(in: backupFolder, for: creationDate)
            let destinationURL = generateUniqueURL(in: dateFolder, fileName: url.lastPathComponent)

            let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { Int64($0) } ?? 0
            // Stream with back-pressure on bandwidth-sensitive targets. Previously this
            // was `FileManager.copyItem`, which writes at link speed and killed SMB mounts.
            try await streamCopy(from: url, to: destinationURL, totalBytes: fileSize)

            #if DEBUG
            print("✅ BackupService: Backed up \(url.lastPathComponent) to \(destinationURL.path)")
            #endif
            return destinationURL
        } catch {
            #if DEBUG
            print("❌ BackupService: Failed to backup \(url.lastPathComponent) - \(error.localizedDescription)")
            #endif
            return nil
        }
    }

    // MARK: - Private Helpers

    /// Perform the actual backup operation
    /// Note: Assumes backupFolder is already being accessed (via AppState.init())
    private func performBackup(
        data: Data,
        fileName: String,
        creationDate: Date?,
        to backupFolder: URL
    ) async throws -> URL {
        let dateFolder = try createDateFolder(in: backupFolder, for: creationDate)
        let destinationURL = generateUniqueURL(in: dateFolder, fileName: fileName)
        try await streamWrite(data, to: destinationURL)
        return destinationURL
    }

    // MARK: - Throttled streaming writes
    //
    // Writing backups with `Data.write(to:)` or `FileManager.copyItem(at:to:)` issues a
    // single bulk write at link speed. For local SSDs that's fine; for SMB/NAS or iCloud
    // it drops the connection or hammers the link hard enough to make everything else
    // unusable. These helpers chunk writes into ~4 MB pieces and yield between chunks
    // when the destination volume is network/File Provider-backed.

    /// Maximum chunk size (bytes) for streamed writes. 4 MB is small enough to yield
    /// quickly on slow links, large enough that local SSD writes don't get syscall-bound.
    private static let streamChunkBytes = 4 * 1024 * 1024

    /// Streaming copy from `source` to `destination`. On bandwidth-sensitive destination
    /// volumes, yields a short amount of time between chunks so the link stays responsive.
    private func streamCopy(from source: URL, to destination: URL, totalBytes: Int64) async throws {
        let destinationKind = VolumeInfo.classify(destination)
        let yieldNanos = Self.yieldNanoseconds(for: destinationKind)

        guard let input = InputStream(url: source) else {
            throw BackupServiceError.backupFailed("Couldn't open source \(source.lastPathComponent) for backup")
        }
        guard let output = OutputStream(url: destination, append: false) else {
            throw BackupServiceError.backupFailed("Couldn't open destination for backup")
        }

        input.open()
        output.open()
        defer {
            input.close()
            output.close()
        }

        if let error = output.streamError { throw error }

        var buffer = [UInt8](repeating: 0, count: Self.streamChunkBytes)
        while true {
            let bytesRead = buffer.withUnsafeMutableBufferPointer { ptr -> Int in
                input.read(ptr.baseAddress!, maxLength: ptr.count)
            }
            if bytesRead < 0 {
                throw input.streamError ?? BackupServiceError.writeFailed
            }
            if bytesRead == 0 { break }

            var written = 0
            while written < bytesRead {
                let chunk = buffer.withUnsafeBufferPointer { ptr -> Int in
                    output.write(ptr.baseAddress!.advanced(by: written), maxLength: bytesRead - written)
                }
                if chunk <= 0 {
                    throw output.streamError ?? BackupServiceError.writeFailed
                }
                written += chunk
            }

            if yieldNanos > 0 {
                try? await Task.sleep(nanoseconds: yieldNanos)
            } else {
                await Task.yield()
            }
        }
        _ = totalBytes  // currently unused; reserved for future per-file progress wiring.
    }

    /// In-memory streaming write — used for image/PDF data that's already been produced
    /// in RAM (no on-disk source).
    private func streamWrite(_ data: Data, to destination: URL) async throws {
        let destinationKind = VolumeInfo.classify(destination)
        let yieldNanos = Self.yieldNanoseconds(for: destinationKind)

        // Fast path: local volumes get a plain atomic write. No yields needed — the
        // system buffers and flushes on its own.
        if !destinationKind.isBandwidthSensitive {
            try data.write(to: destination, options: .atomic)
            return
        }

        // Slow path: bandwidth-sensitive destination. Write in chunks with yields.
        guard let output = OutputStream(url: destination, append: false) else {
            throw BackupServiceError.writeFailed
        }
        output.open()
        defer { output.close() }

        let total = data.count
        var offset = 0
        while offset < total {
            let chunkSize = min(Self.streamChunkBytes, total - offset)
            try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                guard let base = raw.baseAddress else { throw BackupServiceError.writeFailed }
                var written = 0
                while written < chunkSize {
                    let w = output.write(
                        base.advanced(by: offset + written).assumingMemoryBound(to: UInt8.self),
                        maxLength: chunkSize - written
                    )
                    if w <= 0 {
                        throw output.streamError ?? BackupServiceError.writeFailed
                    }
                    written += w
                }
            }
            offset += chunkSize

            if yieldNanos > 0 {
                try? await Task.sleep(nanoseconds: yieldNanos)
            } else {
                await Task.yield()
            }
        }
    }

    /// How long to sleep between chunks for a given destination volume. Network and
    /// File Provider volumes get a 100 ms breather per 4 MB chunk (~40 MB/s ceiling —
    /// plenty for backups, nice to the link). Local volumes get 0.
    private static func yieldNanoseconds(for kind: VolumeKind) -> UInt64 {
        switch kind {
        case .network: return 100_000_000  // 100 ms
        case .fileProvider: return 50_000_000  // 50 ms
        default: return 0
        }
    }

    /// Create YYYY/MM/DD folder structure
    private func createDateFolder(in baseURL: URL, for date: Date?) throws -> URL {
        let calendar = Calendar.current
        let targetDate = date ?? Date()

        let year = calendar.component(.year, from: targetDate)
        let month = calendar.component(.month, from: targetDate)
        let day = calendar.component(.day, from: targetDate)

        let yearFolder = baseURL.appendingPathComponent(String(format: "%04d", year))
        let monthFolder = yearFolder.appendingPathComponent(String(format: "%02d", month))
        let dayFolder = monthFolder.appendingPathComponent(String(format: "%02d", day))

        try FileManager.default.createDirectory(
            at: dayFolder,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        return dayFolder
    }

    /// Sanitize a filename by removing path separators and traversal sequences
    private func sanitizeFileName(_ fileName: String) -> String {
        // Extract just the last path component to strip any directory traversal
        let lastComponent = (fileName as NSString).lastPathComponent
        // Remove any remaining path separators or null bytes
        let sanitized = lastComponent
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "\0", with: "")
        // Ensure we have a non-empty filename
        return sanitized.isEmpty ? "unnamed_backup" : sanitized
    }

    /// Generate a unique filename if one already exists
    private func generateUniqueURL(in folder: URL, fileName: String) -> URL {
        let safeFileName = sanitizeFileName(fileName)
        var destinationURL = folder.appendingPathComponent(safeFileName)

        // Verify the resolved URL is still within the expected folder using standardized paths
        guard destinationURL.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/") ||
              destinationURL.standardizedFileURL.path == folder.standardizedFileURL.path else {
            // Fallback to a UUID-based name if path escapes the folder
            return folder.appendingPathComponent("\(UUID().uuidString).\((safeFileName as NSString).pathExtension)")
        }

        if FileManager.default.fileExists(atPath: destinationURL.path) {
            let baseName = destinationURL.deletingPathExtension().lastPathComponent
            let ext = destinationURL.pathExtension

            var counter = 1
            let maxAttempts = 1000
            repeat {
                let newName = "\(baseName)_\(counter).\(ext)"
                destinationURL = folder.appendingPathComponent(newName)
                counter += 1
            } while FileManager.default.fileExists(atPath: destinationURL.path) && counter <= maxAttempts

            if counter > maxAttempts {
                // Fallback to UUID-based name to avoid infinite loop
                destinationURL = folder.appendingPathComponent("\(UUID().uuidString).\(ext)")
            }
        }

        return destinationURL
    }

    // MARK: - Statistics

    /// Get backup folder statistics
    /// Note: Assumes backupFolder is already being accessed (via AppState.init())
    func getBackupStatistics() async throws -> BackupStatistics? {
        guard let backupFolder = await getBackupFolder() else {
            return nil
        }

        // Backup folder is already being accessed in AppState - don't call start/stop again

        var totalSize: Int64 = 0
        var fileCount = 0

        let fileManager = FileManager.default
        let enumerator = fileManager.enumerator(
            at: backupFolder,
            includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        )

        while let fileURL = enumerator?.nextObject() as? URL {
            let resourceValues = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])

            if resourceValues?.isDirectory == false {
                totalSize += Int64(resourceValues?.fileSize ?? 0)
                fileCount += 1
            }
        }

        return BackupStatistics(
            folderURL: backupFolder,
            totalSize: totalSize,
            fileCount: fileCount
        )
    }

    /// Delete all backups
    /// Note: Assumes backupFolder is already being accessed (via AppState.init())
    func clearAllBackups() async throws {
        guard let backupFolder = await getBackupFolder() else {
            return
        }

        // Backup folder is already being accessed in AppState - don't call start/stop again

        let fileManager = FileManager.default
        let contents = try fileManager.contentsOfDirectory(
            at: backupFolder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )

        for item in contents {
            try fileManager.removeItem(at: item)
        }
    }
}

// MARK: - Statistics

struct BackupStatistics {
    let folderURL: URL
    let totalSize: Int64
    let fileCount: Int

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file)
    }
}

// MARK: - Errors

enum BackupServiceError: LocalizedError {
    case selectionCancelled
    case accessDenied
    case writeFailed
    case noBackupFolderConfigured
    case backupFailed(String)

    var errorDescription: String? {
        switch self {
        case .selectionCancelled:
            return "Folder selection was cancelled"
        case .accessDenied:
            return "Cannot access the backup folder. Please select the folder again."
        case .writeFailed:
            return "Failed to write backup file"
        case .noBackupFolderConfigured:
            return "No backup folder has been configured"
        case .backupFailed(let details):
            return "Backup failed: \(details)"
        }
    }
}
