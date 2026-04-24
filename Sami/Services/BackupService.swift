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
            panel.title = "Select Backup Folder"
            panel.message = "Choose a folder to store backup copies of original files"
            panel.prompt = "Select"

            if panel.runModal() == .OK, let selectedURL = panel.url {
                return selectedURL
            }
            throw BackupServiceError.selectionCancelled
        }
    }
    #endif

    // MARK: - Backup Operations

    /// Backup image data (e.g. from PhotosKit) before optimization.
    /// Returns the backup URL on success, nil on failure.
    func backupImage(
        data: Data,
        fileName: String,
        creationDate: Date?
    ) async -> URL? {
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
            return nil
        }
    }

    /// Backup a file from disk before optimization. Throws on failure — optimization
    /// should not proceed without a confirmed backup once the user has opted in.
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
        try await streamCopy(from: url, to: destinationURL, totalBytes: fileSize)
        return destinationURL
    }

    /// Backup a video file before optimization. Never throws — failures return nil so
    /// video optimization can continue without a backup (matches the prior behavior
    /// contract for the Photos Library pipeline).
    func backupVideo(at url: URL, creationDate: Date?) async -> URL? {
        do {
            let dateFolder = try createDateFolder(in: backupFolder, for: creationDate)
            let destinationURL = generateUniqueURL(in: dateFolder, fileName: url.lastPathComponent)
            let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { Int64($0) } ?? 0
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
    // Single-shot Data.write / FileManager.copyItem saturate network mounts. These
    // helpers chunk writes into ~4 MB pieces and yield between chunks on
    // bandwidth-sensitive destinations.

    private static let streamChunkBytes = 4 * 1024 * 1024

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
        _ = totalBytes
    }

    private func streamWrite(_ data: Data, to destination: URL) async throws {
        let destinationKind = VolumeInfo.classify(destination)
        let yieldNanos = Self.yieldNanoseconds(for: destinationKind)

        if !destinationKind.isBandwidthSensitive {
            try data.write(to: destination, options: .atomic)
            return
        }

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

    private static func yieldNanoseconds(for kind: VolumeKind) -> UInt64 {
        switch kind {
        case .network: return 100_000_000
        case .fileProvider: return 50_000_000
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

    // MARK: - Statistics

    /// Aggregate stats for this backup folder.
    func getBackupStatistics() async throws -> BackupStatistics? {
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

    /// Delete all backups in this folder.
    func clearAllBackups() async throws {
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
