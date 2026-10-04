import Foundation
import UniformTypeIdentifiers

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Service for backing up original files before optimization.
///
/// Stateless per-task: the destination folder is injected at init so different tasks
/// can back up to different destinations. The service does not own the security-scoped
/// resource — the caller is responsible for `startAccessingSecurityScopedResource()` on
/// the URL before handing it in.
actor BackupService {
    let backupFolder: URL

    init(backupFolder: URL) {
        self.backupFolder = backupFolder
    }

    // MARK: - Folder Selection (still used by the task editor to pick a folder)

    #if os(macOS)
    /// Present a folder picker and return the chosen URL. Does not persist — the caller
    /// is responsible for creating and storing a security-scoped bookmark.
    static func pickFolder() async throws -> URL {
        try await MainActor.run {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = false
            panel.canCreateDirectories = true
            panel.title = String(localized: "Select Backup Folder")
            panel.message = String(localized: "Choose a folder to store backup copies of original files")
            panel.prompt = "Select"

            if panel.runModal() == .OK, let selectedURL = panel.url {
                return selectedURL
            }
            throw BackupServiceError.selectionCancelled
        }
    }
    #endif

    // MARK: - Backup Operations

    /// Backup a file from disk before optimization. Throws on failure — optimization
    /// must not proceed without a confirmed backup once the user has opted in.
    ///
    /// The copy is flushed, read back past the cache and checksummed against
    /// the source before this returns (see ``VerifiedCopy``), so a share that
    /// accepted the write but kept different bytes is caught here rather than
    /// discovered on the day the backup is needed.
    func backupFile(at url: URL, creationDate: Date?) async throws -> URL? {
        // Sanity-check the source. Streaming removed the memory cap, so we only reject
        // empty/unreadable files.
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = attrs[.size] as? Int64 ?? 0
        guard fileSize > 0 else {
            throw BackupServiceError.backupFailed("Source file is empty or unreadable")
        }

        let dateFolder = try createDateFolder(in: backupFolder, for: creationDate)
        let destinationURL = generateUniqueURL(in: dateFolder, fileName: url.lastPathComponent)
        let (_, written) = try await VerifiedCopy.copy(from: url, to: destinationURL)
        guard written == fileSize else {
            try? FileManager.default.removeItem(at: destinationURL)
            throw BackupServiceError.backupFailed("The backup of \(url.lastPathComponent) is incomplete")
        }
        return destinationURL
    }

    // MARK: - Private Helpers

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

    private func sanitizeFileName(_ fileName: String) -> String {
        let lastComponent = (fileName as NSString).lastPathComponent
        let sanitized = lastComponent
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "\0", with: "")
        return sanitized.isEmpty ? "unnamed_backup" : sanitized
    }

    private func generateUniqueURL(in folder: URL, fileName: String) -> URL {
        let safeFileName = sanitizeFileName(fileName)
        var destinationURL = folder.appendingPathComponent(safeFileName)

        guard destinationURL.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/") ||
              destinationURL.standardizedFileURL.path == folder.standardizedFileURL.path else {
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
                destinationURL = folder.appendingPathComponent("\(UUID().uuidString).\(ext)")
            }
        }

        return destinationURL
    }

}

// MARK: - Errors

enum BackupServiceError: LocalizedError {
    case selectionCancelled
    case accessDenied
    case writeFailed
    case backupFailed(String)

    var errorDescription: String? {
        switch self {
        case .selectionCancelled:
            return String(localized: "Folder selection was cancelled")
        case .accessDenied:
            return String(localized: "Cannot access the backup folder. Please select the folder again.")
        case .writeFailed:
            return String(localized: "Failed to write backup file")
        case .backupFailed(let details):
            return String(localized: "Backup failed: \(details)")
        }
    }
}
