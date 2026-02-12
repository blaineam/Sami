import Foundation
import UniformTypeIdentifiers

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Service for scanning and optimizing files in user-selected folders
actor FolderService {
    private static let supportedImageTypes: Set<UTType> = [
        .jpeg, .png, .gif, .heic, .rawImage, .tiff, .bmp
    ]

    private static let supportedVideoTypes: Set<UTType> = [
        .mpeg4Movie, .quickTimeMovie, .movie, .video, .avi
    ]

    private static let supportedDocumentTypes: Set<UTType> = [
        .pdf
    ]

    // MARK: - Bookmark Management

    /// Save a security-scoped bookmark for a folder URL
    @MainActor static func saveBookmark(for url: URL, key: String) throws {
        print("📁 FolderService: saveBookmark called with key: \(key)")
        print("   URL: \(url.path)")
        print("   URL exists: \(FileManager.default.fileExists(atPath: url.path))")

        // Validate that the URL is a directory
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)

        print("   File exists: \(exists), isDirectory: \(isDirectory.boolValue)")

        guard exists, isDirectory.boolValue else {
            print("❌ FolderService: Cannot save bookmark - URL is not a directory: \(url.path)")
            throw NSError(domain: "FolderService", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The selected item must be a folder, not a file"
            ])
        }

        print("   Creating bookmark data...")
        #if os(macOS)
        let bookmarkData = try url.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        print("   Bookmark data created (macOS): \(bookmarkData.count) bytes")
        #else
        // On iOS, use empty options to create a proper security-scoped bookmark
        // when the URL comes from UIDocumentPickerViewController.
        // The document picker grants temporary access, and we need to create
        // the bookmark while we have that access (caller should call
        // startAccessingSecurityScopedResource() before calling this function)
        let bookmarkData = try url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        print("   Bookmark data created (iOS): \(bookmarkData.count) bytes")
        #endif

        print("   Saving to UserDefaults with key: \(key)")
        UserDefaults.standard.set(bookmarkData, forKey: key)
        UserDefaults.standard.synchronize()  // Force immediate save

        // Verify it was saved
        if let savedData = UserDefaults.standard.data(forKey: key) {
            print("✅ FolderService: Bookmark saved and verified (\(savedData.count) bytes)")
        } else {
            print("❌ FolderService: Bookmark save FAILED - data not in UserDefaults!")
        }
    }

    /// Restore a security-scoped bookmark and return the URL
    @MainActor static func restoreBookmark(for key: String) throws -> URL? {
        guard let bookmarkData = UserDefaults.standard.data(forKey: key) else {
            return nil
        }

        var isStale = false

        #if os(macOS)
        let url = try URL(
            resolvingBookmarkData: bookmarkData,
            options: .withSecurityScope,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
        #else
        let url = try URL(
            resolvingBookmarkData: bookmarkData,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
        #endif

        if isStale {
            // Re-save the bookmark
            try saveBookmark(for: url, key: key)
        }

        return url
    }

    /// Delete a saved bookmark
    @MainActor static func deleteBookmark(for key: String) {
        UserDefaults.standard.removeObject(forKey: key)
    }

    // MARK: - Folder Scanning

    /// Scan a folder for optimizable files
    func scanFolder(
        at url: URL,
        settings: OptimizationSettings,
        optimizedPaths: Set<String>
    ) async throws -> [FileAsset] {
        print("🔍 FolderService: Scanning folder: \(url.path)")

        // Start accessing security-scoped resource
        guard url.startAccessingSecurityScopedResource() else {
            print("❌ FolderService: Failed to access folder (security scope)")
            throw FolderServiceError.accessDenied
        }

        defer {
            url.stopAccessingSecurityScopedResource()
        }

        var assets: [FileAsset] = []
        var totalFiles = 0
        var unsupportedTypes = 0
        var alreadyOptimized = 0
        var tooSmall = 0
        var alreadyHEIF = 0

        let fileManager = FileManager.default
        let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: [
                .fileSizeKey,
                .creationDateKey,
                .typeIdentifierKey,
                .isDirectoryKey
            ],
            options: [.skipsHiddenFiles]
        )

        guard let directoryEnumerator = enumerator else {
            print("❌ FolderService: Failed to create directory enumerator")
            throw FolderServiceError.scanFailed
        }

        while let nextObject = directoryEnumerator.nextObject() {
            guard let fileURL = nextObject as? URL else { continue }

            // Skip directories
            let resourceValues = try? fileURL.resourceValues(forKeys: [.isDirectoryKey])
            if resourceValues?.isDirectory == true {
                continue
            }

            totalFiles += 1

            // Skip already optimized files
            if optimizedPaths.contains(fileURL.path) {
                alreadyOptimized += 1
                continue
            }

            // Check if file type is supported
            guard let typeIdentifier = try? fileURL.resourceValues(forKeys: [.typeIdentifierKey]).typeIdentifier,
                  let utType = UTType(typeIdentifier),
                  isSupportedType(utType) else {
                unsupportedTypes += 1
                continue
            }

            do {
                let asset = try FileAsset(url: fileURL)

                // Apply size thresholds
                if asset.resourceType.isImage && asset.fileSize < settings.minImageSizeBytes {
                    tooSmall += 1
                    continue
                }
                if asset.resourceType == .video && asset.fileSize < settings.minVideoSizeBytes {
                    tooSmall += 1
                    continue
                }

                // Skip already optimized HEIF
                if asset.resourceType == .heif {
                    alreadyHEIF += 1
                    continue
                }

                assets.append(asset)
            } catch {
                // Skip files we can't read
                continue
            }
        }

        print("   📈 Scan complete:")
        print("      Total files: \(totalFiles)")
        print("      Supported & optimizable: \(assets.count)")
        if unsupportedTypes > 0 { print("      ⏭️  Unsupported type: \(unsupportedTypes)") }
        if alreadyOptimized > 0 { print("      ✅ Already optimized: \(alreadyOptimized)") }
        if tooSmall > 0 { print("      📏 Too small: \(tooSmall)") }
        if alreadyHEIF > 0 { print("      🎨 Already HEIF: \(alreadyHEIF)") }

        return assets.sorted { $0.fileSize > $1.fileSize }
    }

    /// Optimize a file in place, returning the new file size
    /// - Parameter parentFolderAccessed: Set to true if the parent folder's security scope is already active
    func optimizeFileInPlace(
        at url: URL,
        settings: OptimizationSettings,
        imageOptimizer: ImageOptimizer,
        videoOptimizer: VideoOptimizer,
        pdfOptimizer: PDFOptimizer,
        backupService: BackupService?,
        parentFolderAccessed: Bool = false
    ) async throws -> OptimizationResult {
        // Only start accessing if parent folder scope is not already active
        let needsAccess = !parentFolderAccessed
        if needsAccess {
            guard url.startAccessingSecurityScopedResource() else {
                throw FolderServiceError.accessDenied
            }
        }

        defer {
            if needsAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let fileAsset = try FileAsset(url: url)
        let originalSize = fileAsset.fileSize

        // Create backup if requested
        var backupPath: String? = nil
        print("🔍 Backup check: backupService=\(backupService != nil), settings.createBackup=\(settings.createBackup)")
        if let backupService = backupService, settings.createBackup {
            print("💾 Attempting to backup file: \(url.lastPathComponent)")
            // Backup is configured - we MUST succeed or fail the entire optimization
            let backupURL = try await backupService.backupFile(at: url, creationDate: fileAsset.creationDate)
            backupPath = backupURL?.path
            if let backupURL = backupURL {
                print("✅ Backup created: \(backupURL.path)")
            } else {
                // backupFile returns nil only if no backup folder is configured
                // Since createBackup is true, this shouldn't happen, but handle it
                print("⚠️ Backup returned nil despite createBackup=true")
            }
        } else {
            print("⏭️  Backup skipped (disabled or no backup service)")
        }

        // Optimize based on type
        let optimizedURL: URL
        let optimizedType: MediaResourceType

        switch fileAsset.resourceType {
        case .raw, .jpeg, .png:
            let data = try Data(contentsOf: url)
            let optimizedData = try await imageOptimizer.optimizeImage(
                data: data,
                sourceType: fileAsset.resourceType,
                settings: settings
            )

            // Only proceed if optimized version is smaller
            guard Int64(optimizedData.count) < originalSize else {
                print("⚠️ Optimized image size >= original, keeping original")
                return OptimizationResult(
                    assetIdentifier: url.path,
                    fileName: fileAsset.fileName,
                    resourceType: fileAsset.resourceType,
                    originalSize: originalSize,
                    optimizedSize: originalSize,
                    success: true,
                    backupPath: nil
                )
            }

            // Write back to same location (with potentially different extension)
            let newURL = url.deletingPathExtension().appendingPathExtension("heic")
            try optimizedData.write(to: newURL)

            // Delete original if different file
            if newURL != url {
                try FileManager.default.removeItem(at: url)
            }

            optimizedURL = newURL
            optimizedType = .heif

        case .gif:
            let optimizedData = try await imageOptimizer.optimizeGIF(at: url, settings: settings)

            // Only proceed if optimized version is smaller
            guard Int64(optimizedData.count) < originalSize else {
                print("⚠️ Optimized GIF size >= original, keeping original")
                return OptimizationResult(
                    assetIdentifier: url.path,
                    fileName: fileAsset.fileName,
                    resourceType: .gif,
                    originalSize: originalSize,
                    optimizedSize: originalSize,
                    success: true,
                    backupPath: nil
                )
            }

            try optimizedData.write(to: url)
            optimizedURL = url
            optimizedType = .gif

        case .video:
            let tempOptimizedURL = try await videoOptimizer.optimizeVideo(
                at: url,
                settings: settings,
                outputDirectory: url.deletingLastPathComponent()
            )

            let optimizedSize = try tempOptimizedURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0

            // Only replace if optimized version is smaller
            guard Int64(optimizedSize) < originalSize else {
                print("⚠️ Optimized video size >= original, keeping original")
                // Clean up temp file if it's different
                if tempOptimizedURL != url {
                    try? FileManager.default.removeItem(at: tempOptimizedURL)
                }
                return OptimizationResult(
                    assetIdentifier: url.path,
                    fileName: fileAsset.fileName,
                    resourceType: .video,
                    originalSize: originalSize,
                    optimizedSize: originalSize,
                    success: true,
                    backupPath: nil
                )
            }

            // Replace original if different file
            if tempOptimizedURL != url {
                try FileManager.default.removeItem(at: url)
                try FileManager.default.moveItem(at: tempOptimizedURL, to: url)
            }

            optimizedURL = url
            optimizedType = .video

        case .pdf:
            let data = try Data(contentsOf: url)
            let optimizedData = try await pdfOptimizer.optimizePDF(data: data, quality: settings.pdfImageQuality)

            // Only proceed if optimized version is smaller
            guard Int64(optimizedData.count) < originalSize else {
                print("⚠️ Optimized PDF size >= original, keeping original")
                return OptimizationResult(
                    assetIdentifier: url.path,
                    fileName: fileAsset.fileName,
                    resourceType: .pdf,
                    originalSize: originalSize,
                    optimizedSize: originalSize,
                    success: true,
                    backupPath: nil
                )
            }

            try optimizedData.write(to: url)
            optimizedURL = url
            optimizedType = .pdf

        default:
            throw FolderServiceError.unsupportedType
        }

        let optimizedSize = try optimizedURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0

        return OptimizationResult(
            assetIdentifier: url.path,
            fileName: fileAsset.fileName,
            resourceType: optimizedType,
            originalSize: originalSize,
            optimizedSize: Int64(optimizedSize),
            success: true,
            backupPath: backupPath
        )
    }

    // MARK: - Analysis

    /// Analyze a folder to estimate potential savings (dry run)
    func analyzeFolder(
        at url: URL,
        settings: OptimizationSettings,
        optimizedPaths: Set<String>
    ) async throws -> AnalysisResults {
        let assets = try await scanFolder(at: url, settings: settings, optimizedPaths: optimizedPaths)

        var byType: [MediaResourceType: [FileAsset]] = [:]
        var totalCurrentSize: Int64 = 0
        var totalEstimatedSize: Int64 = 0

        for asset in assets {
            byType[asset.resourceType, default: []].append(asset)
            totalCurrentSize += asset.fileSize
            totalEstimatedSize += estimateOptimizedSize(for: asset, settings: settings)
        }

        let typeAnalyses = byType.map { type, assets in
            let currentSize = assets.reduce(0) { $0 + $1.fileSize }
            let estimatedSize = assets.reduce(0) { $0 + estimateOptimizedSize(for: $1, settings: settings) }

            return TypeAnalysis(
                name: type.rawValue,
                icon: type.icon,
                count: assets.count,
                currentSize: currentSize,
                estimatedSize: estimatedSize,
                assets: [] // Convert FileAssets to MediaAssets if needed
            )
        }.sorted { $0.currentSize > $1.currentSize }

        return AnalysisResults(
            totalCount: assets.count,
            currentSize: totalCurrentSize,
            estimatedSize: totalEstimatedSize,
            byType: typeAnalyses
        )
    }

    // MARK: - Private Helpers

    private func isSupportedType(_ utType: UTType) -> Bool {
        for supported in Self.supportedImageTypes {
            if utType.conforms(to: supported) { return true }
        }
        for supported in Self.supportedVideoTypes {
            if utType.conforms(to: supported) { return true }
        }
        for supported in Self.supportedDocumentTypes {
            if utType.conforms(to: supported) { return true }
        }
        return false
    }

    private func estimateOptimizedSize(for asset: FileAsset, settings: OptimizationSettings) -> Int64 {
        switch asset.resourceType {
        case .raw:
            // RAW to HEIF typically reduces to 10-20% of original
            return Int64(Double(asset.fileSize) * 0.15)
        case .jpeg:
            // JPEG re-encoding typically saves 20-40%
            return Int64(Double(asset.fileSize) * (1.0 - (1.0 - settings.imageQuality) * 0.5))
        case .png:
            // PNG to lossy can save 50-70%
            return Int64(Double(asset.fileSize) * 0.4)
        case .gif:
            // GIF optimization typically saves 30-50%
            return Int64(Double(asset.fileSize) * 0.6)
        case .video:
            // Video compression varies widely based on resolution change
            let resolutionFactor = Double(settings.maxVideoResolution.width * settings.maxVideoResolution.height) /
                                   Double(3840 * 2160) // Assume 4K source
            return Int64(Double(asset.fileSize) * max(0.3, resolutionFactor))
        case .pdf:
            // PDF compression typically saves 30-50%
            return Int64(Double(asset.fileSize) * 0.6)
        default:
            return asset.fileSize
        }
    }
}

// MARK: - MediaResourceType Extension

extension MediaResourceType {
    nonisolated var isImage: Bool {
        switch self {
        case .raw, .heif, .jpeg, .png, .gif:
            return true
        default:
            return false
        }
    }
}

// MARK: - Errors

enum FolderServiceError: LocalizedError {
    case accessDenied
    case scanFailed
    case unsupportedType
    case optimizationFailed

    var errorDescription: String? {
        switch self {
        case .accessDenied:
            return "Cannot access the selected folder. Please grant permission."
        case .scanFailed:
            return "Failed to scan the folder contents."
        case .unsupportedType:
            return "File type is not supported for optimization."
        case .optimizationFailed:
            return "Failed to optimize the file."
        }
    }
}

// MARK: - Bookmark Keys

enum BookmarkKeys {
    static let backupFolder = "com.sami.backupFolderBookmark"
    static let compressionFolder = "com.sami.compressionFolderBookmark"
}
