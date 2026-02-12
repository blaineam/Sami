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
        NSLog("🟢 BackupService.selectBackupFolder() STARTED")

        let url = try await MainActor.run {
            NSLog("🟡 Creating NSOpenPanel...")
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = false
            panel.canCreateDirectories = true
            panel.title = "Select Backup Folder"
            panel.message = "Choose a folder to store backup copies of original files"
            panel.prompt = "Select"

            NSLog("🟡 Running modal dialog...")
            let response = panel.runModal()
            NSLog("🟡 Modal response: %d (OK=%d, Cancel=%d)", response.rawValue, NSApplication.ModalResponse.OK.rawValue, NSApplication.ModalResponse.cancel.rawValue)

            if response == .OK {
                if let selectedURL = panel.url {
                    NSLog("✅ User selected folder: %@", selectedURL.path)
                    return selectedURL
                } else {
                    NSLog("❌ Response was OK but URL is nil!")
                    throw BackupServiceError.selectionCancelled
                }
            } else {
                NSLog("⚠️ User cancelled or closed dialog")
                throw BackupServiceError.selectionCancelled
            }
        }

        NSLog("🟢 Back in selectBackupFolder, got URL: %@", url.path)
        print("📁 BackupService: Folder selected: \(url.path)")
        print("📁 BackupService: Attempting to save bookmark...")

        // Save security-scoped bookmark
        do {
            try await MainActor.run { try FolderService.saveBookmark(for: url, key: BookmarkKeys.backupFolder) }
            print("✅ BackupService: Bookmark saved successfully")
            cachedBackupURL = url

            // Immediately test if we can restore it
            if let restored = try await MainActor.run(body: { try FolderService.restoreBookmark(for: BookmarkKeys.backupFolder) }) {
                print("✅ BackupService: Bookmark restoration test PASSED - URL: \(restored.path)")
            } else {
                print("❌ BackupService: Bookmark restoration test FAILED - returned nil")
            }

            return url
        } catch {
            print("❌ BackupService: Failed to save bookmark - \(error.localizedDescription)")
            if let nsError = error as NSError? {
                print("   Error domain: \(nsError.domain), code: \(nsError.code)")
                print("   User info: \(nsError.userInfo)")
            }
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
                print("⚠️ BackupService: No backup folder configured")
                return nil
            }

            cachedBackupURL = url
            return url
        } catch {
            print("❌ BackupService: Failed to restore backup folder bookmark - \(error.localizedDescription)")
            if let nsError = error as NSError? {
                print("   Error domain: \(nsError.domain), code: \(nsError.code)")

                // Handle specific error cases
                switch nsError.code {
                case 100002:
                    print("   → Security-scoped bookmark issue. The backup folder may need to be re-selected.")
                case 259, 260, 261:
                    print("   → Corrupted or invalid bookmark data. Clearing bookmark - please re-select backup folder.")
                    // Clear the corrupted bookmark
                    await MainActor.run {
                        FolderService.deleteBookmark(for: BookmarkKeys.backupFolder)
                    }
                default:
                    print("   → Bookmark restoration failed. Backup will be skipped.")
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
            print("⏭️ BackupService: Skipping backup for \(fileName) - no backup folder available")
            return nil
        }

        do {
            let backupURL = try await performBackup(
                data: data,
                fileName: fileName,
                creationDate: creationDate,
                to: backupFolder
            )
            print("✅ BackupService: Backed up \(fileName) to \(backupURL.path)")
            return backupURL
        } catch {
            print("❌ BackupService: Failed to backup \(fileName) - \(error.localizedDescription)")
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

        // Backup folder is configured - we MUST succeed or throw
        // Source folder is already being accessed at task level - don't access individual files
        // (Calling startAccessingSecurityScopedResource on a file when its parent is already accessed returns false)

        let data = try Data(contentsOf: url)
        let backupURL = try await performBackup(
            data: data,
            fileName: url.lastPathComponent,
            creationDate: creationDate,
            to: backupFolder
        )

        // Backup succeeded - return the URL
        return backupURL
    }

    /// Backup a video file before optimization
    /// Returns backup URL on success, nil on failure (doesn't throw - failures are logged)
    /// Note: Assumes backupFolder is already being accessed (via AppState.init())
    func backupVideo(at url: URL, creationDate: Date?) async -> URL? {
        guard let backupFolder = await getBackupFolder() else {
            print("⏭️ BackupService: Skipping backup for \(url.lastPathComponent) - no backup folder available")
            return nil
        }

        do {
            // Backup folder is already being accessed in AppState - don't call start/stop again

            // Create date-based folder structure
            let dateFolder = try createDateFolder(in: backupFolder, for: creationDate)

            // Generate unique filename if needed
            let destinationURL = generateUniqueURL(
                in: dateFolder,
                fileName: url.lastPathComponent
            )

            // Copy the video file
            try FileManager.default.copyItem(at: url, to: destinationURL)

            print("✅ BackupService: Backed up \(url.lastPathComponent) to \(destinationURL.path)")
            return destinationURL
        } catch {
            print("❌ BackupService: Failed to backup \(url.lastPathComponent) - \(error.localizedDescription)")
            // Don't throw - backup failure shouldn't stop optimization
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
        // Backup folder is already being accessed in AppState - don't call start/stop again
        // Calling startAccessingSecurityScopedResource() twice on the same URL returns false

        // Create date-based folder structure: YYYY/MM/DD
        let dateFolder = try createDateFolder(in: backupFolder, for: creationDate)

        // Generate unique filename if needed
        let destinationURL = generateUniqueURL(in: dateFolder, fileName: fileName)

        // Write the data
        try data.write(to: destinationURL)

        return destinationURL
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
            attributes: nil
        )

        return dayFolder
    }

    /// Generate a unique filename if one already exists
    private func generateUniqueURL(in folder: URL, fileName: String) -> URL {
        var destinationURL = folder.appendingPathComponent(fileName)

        if FileManager.default.fileExists(atPath: destinationURL.path) {
            let baseName = destinationURL.deletingPathExtension().lastPathComponent
            let ext = destinationURL.pathExtension

            var counter = 1
            repeat {
                let newName = "\(baseName)_\(counter).\(ext)"
                destinationURL = folder.appendingPathComponent(newName)
                counter += 1
            } while FileManager.default.fileExists(atPath: destinationURL.path)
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
        }
    }
}
