import AVFoundation
import Foundation
import UniformTypeIdentifiers
import Security

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Service for scanning and optimizing files in user-selected folders
actor FolderService {
    private static let supportedImageTypes: Set<UTType> = MediaTypes.scannableImageTypes

    private static let supportedVideoTypes: Set<UTType> = [
        .mpeg4Movie, .quickTimeMovie, .movie, .video, .avi
    ]

    private static let supportedDocumentTypes: Set<UTType> = [
        .pdf
    ]

    // MARK: - Folders the last scan was refused

    /// Directories the most recent `scanFolder` could not read because macOS denied permission.
    ///
    /// Declining a prompt used to be indistinguishable from an empty folder: the subtree was
    /// dropped, the scan reported fewer files, and nothing said why or offered a way back. macOS
    /// remembers a denial, so without this the folder stays invisible forever unless the person
    /// knows to go digging in System Settings. Kept after each scan so a caller can say which
    /// folders were refused and offer to add them explicitly.
    private(set) var lastScanPermissionDenied: [URL] = []

    /// Escaping-closure-safe accumulator for the enumerator's `errorHandler`.
    private final class DeniedPaths: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: [URL] = []
        func add(_ url: URL) {
            lock.lock(); defer { lock.unlock() }
            // The enumerator reports the unreadable directory itself; one entry per folder is
            // plenty, and a deep tree would otherwise report the same refusal repeatedly.
            if !urls.contains(url) { urls.append(url) }
        }
        var all: [URL] {
            lock.lock(); defer { lock.unlock() }
            return urls
        }
    }

    /// Is this the system telling us "no", as opposed to a vanished file or a bad mount?
    ///
    /// Only a genuine refusal should be surfaced as "grant access" — offering that for a
    /// disconnected drive would send the person to the wrong place entirely.
    nonisolated static func isPermissionError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            return ns.code == NSFileReadNoPermissionError || ns.code == NSFileWriteNoPermissionError
        }
        if ns.domain == NSPOSIXErrorDomain {
            return ns.code == Int(EPERM) || ns.code == Int(EACCES)
        }
        return false
    }

    // MARK: - Bookmark Management

    /// Save a security-scoped bookmark for a folder URL
    ///
    /// `service` and `defaults` exist so tests can use their own Keychain
    /// service and defaults suite; production always takes the defaults.
    @MainActor static func saveBookmark(
        for url: URL, key: String,
        service: String = bookmarkKeychainService, defaults: UserDefaults = SamiAppDefaults.store
    ) throws {
        #if DEBUG
        print("📁 FolderService: saveBookmark called with key: \(key)")
        print("   URL: \(url.path)")
        print("   URL exists: \(FileManager.default.fileExists(atPath: url.path))")
        #endif

        // Validate that the URL is a directory
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)

        #if DEBUG
        print("   File exists: \(exists), isDirectory: \(isDirectory.boolValue)")
        #endif

        guard exists, isDirectory.boolValue else {
            #if DEBUG
            print("❌ FolderService: Cannot save bookmark - URL is not a directory: \(url.path)")
            #endif
            throw NSError(domain: "FolderService", code: 1, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "The selected item must be a folder, not a file")
            ])
        }

        #if DEBUG
        print("   Creating bookmark data...")
        #endif
        #if os(macOS)
        let bookmarkData = try url.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        #if DEBUG
        print("   Bookmark data created (macOS): \(bookmarkData.count) bytes")
        #endif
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
        #if DEBUG
        print("   Bookmark data created (iOS): \(bookmarkData.count) bytes")
        #endif
        #endif

        #if DEBUG
        print("   Saving bookmark to Keychain with key: \(key)")
        #endif
        try Self.saveBookmarkToKeychain(bookmarkData, forKey: key, service: service)
        // Remove any legacy UserDefaults entry
        defaults.removeObject(forKey: key)

        #if DEBUG
        if Self.loadBookmarkFromKeychain(forKey: key, service: service) != nil {
            print("✅ FolderService: Bookmark saved and verified in Keychain")
        } else {
            print("❌ FolderService: Bookmark save FAILED - not in Keychain!")
        }
        #endif
    }

    /// Restore a security-scoped bookmark and return the URL
    @MainActor static func restoreBookmark(
        for key: String,
        service: String = bookmarkKeychainService, defaults: UserDefaults = SamiAppDefaults.store
    ) throws -> URL? {
        // Try Keychain first, fall back to UserDefaults for migration
        var bookmarkData = loadBookmarkFromKeychain(forKey: key, service: service)
        if bookmarkData == nil {
            // Migrate from UserDefaults to Keychain
            if let legacyData = defaults.data(forKey: key) {
                bookmarkData = legacyData
                try? saveBookmarkToKeychain(legacyData, forKey: key, service: service)
                defaults.removeObject(forKey: key)
                #if DEBUG
                print("📦 FolderService: Migrated bookmark '\(key)' from UserDefaults to Keychain")
                #endif
            }
        }
        guard let bookmarkData = bookmarkData else {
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
            try saveBookmark(for: url, key: key, service: service, defaults: defaults)
        }

        return url
    }

    /// Delete a saved bookmark
    @MainActor static func deleteBookmark(
        for key: String,
        service: String = bookmarkKeychainService, defaults: UserDefaults = SamiAppDefaults.store
    ) {
        deleteBookmarkFromKeychain(forKey: key, service: service)
        defaults.removeObject(forKey: key)  // Clean up legacy entry
    }

    // MARK: - Keychain Helpers

    /// The Keychain service every folder bookmark is stored under; a unit-test
    /// host uses its own (see `TaskDefinition.keychainService`).
    static let bookmarkKeychainService = SamiTestHost.isActive ? "com.sami.bookmarks.unit-tests"
        : SamiUITestMode.isActive ? "com.sami.bookmarks.ui-tests" : "com.sami.bookmarks"

    /// Save bookmark data securely in the Keychain
    static func saveBookmarkToKeychain(
        _ data: Data, forKey key: String, service: String = bookmarkKeychainService
    ) throws {
        // Delete existing entry first
        deleteBookmarkFromKeychain(forKey: key, service: service)

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecValueData as String: data,
            // A bookmark means nothing on another device, so it is kept out of backups
            // that restore onto one.
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: "FolderService", code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: String(localized: "Failed to save bookmark to Keychain (status: \(status))")
            ])
        }
    }

    /// Load bookmark data from the Keychain
    static func loadBookmarkFromKeychain(
        forKey key: String, service: String = bookmarkKeychainService
    ) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        guard status == errSecSuccess else {
            return nil
        }

        return result as? Data
    }

    /// Delete bookmark data from the Keychain
    static func deleteBookmarkFromKeychain(
        forKey key: String, service: String = bookmarkKeychainService
    ) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
    }

    // MARK: - Folder Scanning

    /// Scan a folder for optimizable files
    func scanFolder(
        at url: URL,
        settings: OptimizationSettings,
        optimizedPaths: Set<String>
    ) async throws -> [FileAsset] {
        #if DEBUG
        print("🔍 FolderService: Scanning folder: \(url.path)")
        #endif

        // Start accessing security-scoped resource
        guard url.startAccessingSecurityScopedResource() else {
            #if DEBUG
            print("❌ FolderService: Failed to access folder (security scope)")
            #endif
            throw FolderServiceError.accessDenied
        }

        defer {
            url.stopAccessingSecurityScopedResource()
        }

        // Folders this walk was refused. Collected in the enumerator's errorHandler (which runs
        // synchronously on this task) and published at the end, so the UI can offer to grant access
        // instead of silently returning a short result. A class box because the handler is an
        // escaping closure that cannot capture a mutating local.
        let deniedDuringWalk = DeniedPaths()
        lastScanPermissionDenied = []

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
            // `.skipsPackageDescendants` keeps the walk out of .app / .photoslibrary / .fcpbundle
            // internals — a package is one opaque thing, not a folder of media to optimize.
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            // A DENIED permission prompt must narrow the scan, never fail it. Scanning Home asks
            // about Desktop / Documents / Downloads (see ProtectedLocations); answering "Don't
            // Allow" to any of them surfaces here as a read error for that subtree. Returning
            // `true` drops that branch and keeps walking everything else, so one refusal costs you
            // that folder and nothing more. Without a handler the enumerator stops at the first
            // refusal and the scan silently comes back short.
            errorHandler: { url, error in
                #if DEBUG
                print("⏭️ FolderService: skipping \(url.path) — \(error.localizedDescription)")
                #endif
                if Self.isPermissionError(error) { deniedDuringWalk.add(url) }
                return true
            }
        )

        guard let directoryEnumerator = enumerator else {
            #if DEBUG
            print("❌ FolderService: Failed to create directory enumerator")
            #endif
            throw FolderServiceError.scanFailed
        }

        while let nextObject = directoryEnumerator.nextObject() {
            guard let fileURL = nextObject as? URL else { continue }

            // Skip directories — and REFUSE TO DESCEND into TCC-protected ones we weren't pointed
            // at. `continue` alone still walks in, which is what made selecting the Home folder fire
            // a permission prompt for Desktop, Documents, and the Apple Music library in turn.
            // `skipDescendants()` means their contents are never listed, so no prompt is raised.
            let resourceValues = try? fileURL.resourceValues(forKeys: [.isDirectoryKey])
            if resourceValues?.isDirectory == true {
                if ProtectedLocations.shouldSkip(fileURL, scanRoot: url) {
                    directoryEnumerator.skipDescendants()
                }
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

        #if DEBUG
        print("   📈 Scan complete:")
        print("      Total files: \(totalFiles)")
        print("      Supported & optimizable: \(assets.count)")
        if unsupportedTypes > 0 { print("      ⏭️  Unsupported type: \(unsupportedTypes)") }
        if alreadyOptimized > 0 { print("      ✅ Already optimized: \(alreadyOptimized)") }
        if tooSmall > 0 { print("      📏 Too small: \(tooSmall)") }
        if alreadyHEIF > 0 { print("      🎨 Already HEIF: \(alreadyHEIF)") }
        #endif

        // Publish the folders macOS refused, so the caller can offer to grant them rather than
        // reporting a short scan with no explanation.
        lastScanPermissionDenied = deniedDuringWalk.all

        return assets.sorted { $0.fileSize > $1.fileSize }
    }

    /// Optimize a file in place, returning the new file size
    /// - Parameters:
    ///   - parentFolderAccessed: Set to true if the parent folder's security scope is already active
    ///   - remoteCoordinator: Optional File Provider coordinator. When set, the file is
    ///     materialized before read and (optionally) evicted after write.
    ///   - evictAfter: When true and the file lives on a File Provider volume, request
    ///     eviction of the local cached copy after a successful optimization.
    ///   - progressCallback: Forwarded to the video optimizer so long encodes report
    ///     incremental progress instead of sitting at 0% for minutes. Other file types
    ///     finish quickly enough that we don't bother wiring fine-grained progress.
    func optimizeFileInPlace(
        at url: URL,
        settings: OptimizationSettings,
        imageOptimizer: ImageOptimizer,
        videoOptimizer: VideoOptimizer,
        pdfOptimizer: PDFOptimizer,
        backupService: BackupService?,
        parentFolderAccessed: Bool = false,
        remoteCoordinator: RemoteFileCoordinator? = nil,
        evictAfter: Bool = false,
        progressCallback: (@Sendable (Double) -> Void)? = nil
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

        // For File Provider-backed files, materialize before we try to read. This
        // surfaces network errors as errors (instead of silent zero-byte reads) and lets
        // the user retry without losing their place.
        if let remoteCoordinator {
            try await remoteCoordinator.materialize(url)
        }

        let fileAsset = try FileAsset(url: url)
        let originalSize = fileAsset.fileSize

        // A video that is bound to lose something is turned away before the
        // backup and the encode, which can each take a long time.
        var videoName: URL?
        if fileAsset.resourceType == .video {
            let container = VideoOptimizer.replacementExtension(
                for: url.pathExtension, codec: settings.videoCodec)
            let name = container == url.pathExtension.lowercased()
                ? url : url.deletingPathExtension().appendingPathExtension(container)
            do {
                if name != url, FileManager.default.fileExists(atPath: name.path) {
                    throw FolderServiceError.nameTaken(name.lastPathComponent)
                }
                try await VideoReplacementCheck.requireEncodable(
                    AVURLAsset(url: url), codec: settings.videoCodec)
            } catch let reason as VideoReplacementCheck.Failure {
                return .failure(
                    assetIdentifier: url.path, fileName: fileAsset.fileName,
                    resourceType: .video, originalSize: originalSize,
                    error: reason.localizedDescription)
            }
            videoName = name
        }

        // Create backup if requested
        var backupPath: String? = nil
        #if DEBUG
        print("🔍 Backup check: backupService=\(backupService != nil), settings.createBackup=\(settings.createBackup)")
        #endif
        if let backupService = backupService, settings.createBackup {
            #if DEBUG
            print("💾 Attempting to backup file: \(url.lastPathComponent)")
            #endif
            // Backup is configured - we MUST succeed or fail the entire optimization
            let backupURL = try await backupService.backupFile(at: url, creationDate: fileAsset.creationDate)
            backupPath = backupURL?.path
            if let backupURL = backupURL {
                #if DEBUG
                print("✅ Backup created: \(backupURL.path)")
                #endif
            } else {
                // backupFile returns nil only if no backup folder is configured
                // Since createBackup is true, this shouldn't happen, but handle it
                #if DEBUG
                print("⚠️ Backup returned nil despite createBackup=true")
                #endif
            }
        } else {
            #if DEBUG
            print("⏭️  Backup skipped (disabled or no backup service)")
            #endif
        }

        // Optimize based on type
        let optimizedURL: URL
        let optimizedType: MediaResourceType

        // Per-type size caps.
        // - Videos: unbounded. AVFoundation streams — the old 2 GB cap was just
        //   gratuitously blocking large movies.
        // - Images / GIFs / PDFs: on iOS, cap at half of physical RAM (no swap, hard
        //   OOM consequences). On macOS, no cap — the system has swap and the kernel's
        //   VM can page a file-backed Data mapping; an arbitrary ceiling just gets in
        //   the user's way.
        if fileAsset.resourceType != .video {
            #if os(iOS)
            let physical = Int64(ProcessInfo.processInfo.physicalMemory)
            let ceiling = physical / 2
            guard originalSize < ceiling else {
                return OptimizationResult(
                    assetIdentifier: url.path,
                    fileName: fileAsset.fileName,
                    resourceType: fileAsset.resourceType,
                    originalSize: originalSize,
                    optimizedSize: originalSize,
                    success: false,
                    errorMessage: String(localized: "File too large for this device's memory (\(ByteCountFormatter.string(fromByteCount: originalSize, countStyle: .file)))"),
                    backupPath: nil
                )
            }
            #endif
            // macOS intentionally has no cap.
        }

        switch fileAsset.resourceType {
        case .raw, .jpeg, .png, .webp:
            // Memory-mapped read: the kernel pages bytes in on demand and evicts under
            // pressure, so the file's raw payload doesn't count against our dirty
            // memory footprint — critical on iOS where there's no swap to fall back on.
            let optimized: ImageOptimizer.Output
            if fileAsset.resourceType == .raw {
                // Developed from the file itself, which takes far less memory.
                optimized = try await imageOptimizer.optimizeRAW(
                    at: url, settings: settings, quality: settings.rawOutputFormat.quality)
            } else {
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                optimized = try await imageOptimizer.optimize(
                    data: data,
                    sourceType: fileAsset.resourceType,
                    settings: settings
                )
            }
            let optimizedData = optimized.data

            // Only proceed if optimized version is smaller
            guard Int64(optimizedData.count) < originalSize else {
                #if DEBUG
                print("⚠️ Optimized image size >= original, keeping original")
                #endif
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

            // Named for what the bytes are, not for what this path used to
            // always produce.
            let newURL = url.deletingPathExtension()
                .appendingPathExtension(optimized.fileExtension)
            try Self.atomicReplace(at: url, finalURL: newURL, writing: optimizedData)
            optimizedURL = newURL
            optimizedType = optimized.fileExtension == "webp" ? .webp : .heif

        case .gif:
            let optimizedData = try await imageOptimizer.optimizeGIF(at: url, settings: settings)

            guard Int64(optimizedData.count) < originalSize else {
                #if DEBUG
                print("⚠️ Optimized GIF size >= original, keeping original")
                #endif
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

            try Self.atomicReplace(at: url, finalURL: url, writing: optimizedData)
            optimizedURL = url
            optimizedType = .gif

        case .video:
            // Encode to a system-managed volume-local temp directory. Writing directly into
            // the source folder hits sandbox/permission issues on some external SSDs.
            let tempDir = try Self.makeReplacementDirectory(near: url)
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let finalURL = videoName ?? url
            let tempOptimizedURL = try await videoOptimizer.optimizeVideo(
                at: url,
                settings: settings,
                outputDirectory: tempDir,
                progressCallback: progressCallback,
                containerExtension: finalURL.pathExtension.lowercased()
            )

            let optimizedSize = try tempOptimizedURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0

            guard Int64(optimizedSize) < originalSize else {
                #if DEBUG
                print("⚠️ Optimized video size >= original, keeping original")
                #endif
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

            do {
                try await VideoReplacementCheck.verify(
                    tempOptimizedURL, replaces: AVURLAsset(url: url))
            } catch let reason as VideoReplacementCheck.Failure {
                return .failure(
                    assetIdentifier: url.path, fileName: fileAsset.fileName,
                    resourceType: .video, originalSize: originalSize,
                    error: reason.localizedDescription)
            }

            try Self.replace(url, with: tempOptimizedURL, at: finalURL)
            optimizedURL = finalURL
            optimizedType = .video

        case .pdf:
            // Same rationale as the image case above — mapped read keeps dirty memory low.
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let optimizedData = try await pdfOptimizer.optimizePDF(data: data, quality: settings.pdfImageQuality)

            guard Int64(optimizedData.count) < originalSize else {
                #if DEBUG
                print("⚠️ Optimized PDF size >= original, keeping original")
                #endif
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

            try Self.atomicReplace(at: url, finalURL: url, writing: optimizedData)
            optimizedURL = url
            optimizedType = .pdf

        case .heif:
            // HEIF is already optimized. Scan normally filters these out, but a file
            // can slip through here via mismatched UTIs on some File Provider volumes —
            // treat it as a no-op success rather than a hard failure.
            return OptimizationResult(
                assetIdentifier: url.path,
                fileName: fileAsset.fileName,
                resourceType: .heif,
                originalSize: originalSize,
                optimizedSize: originalSize,
                success: true,
                errorMessage: String(localized: "Already HEIF — no optimization needed"),
                backupPath: nil
            )

        case .unknown:
            // Format the scan accepted but the classifier couldn't pin down. Surface this
            // as a graceful skip with a clear reason so it doesn't swamp the failure
            // count in the activity feed; users see one benign line per odd file
            // instead of a red error.
            return OptimizationResult(
                assetIdentifier: url.path,
                fileName: fileAsset.fileName,
                resourceType: .unknown,
                originalSize: originalSize,
                optimizedSize: originalSize,
                success: true,
                errorMessage: String(localized: "Unrecognized format — skipped"),
                backupPath: nil
            )
        }

        let optimizedSize = try optimizedURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0

        // Optionally evict the File Provider cache now that the optimized result is persisted.
        // Eviction is best-effort and never fails the optimization.
        if evictAfter, let remoteCoordinator {
            await remoteCoordinator.evictIfPossible(optimizedURL)
        }

        return OptimizationResult(
            assetIdentifier: url.path,
            fileName: fileAsset.fileName,
            resourceType: optimizedType,
            originalSize: originalSize,
            optimizedSize: Int64(optimizedSize),
            success: true,
            backupPath: backupPath,
            renamedPath: fileAsset.resourceType == .video && optimizedURL.path != url.path
                ? optimizedURL.path : nil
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

    // MARK: - Atomic file replacement

    /// Returns a volume-local temporary directory suitable for writing replacement files
    /// in the same filesystem as `url`. Using a volume-local temp avoids cross-device
    /// move failures and sandbox issues that plague writes on external SSDs / network
    /// volumes. The caller is responsible for removing the directory after use.
    static func makeReplacementDirectory(near url: URL) throws -> URL {
        let parent = url.deletingLastPathComponent()
        do {
            return try FileManager.default.url(
                for: .itemReplacementDirectory,
                in: .userDomainMask,
                appropriateFor: parent,
                create: true
            )
        } catch {
            // Fall back to a hidden sibling directory if the system can't provision a
            // replacement dir (some mounted network volumes reject .itemReplacementDirectory).
            let fallback = parent.appendingPathComponent(".sami-tmp-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
            return fallback
        }
    }

    /// Puts the staged file in `original`'s place, under `finalURL`. Under a
    /// new name, it never lands on a file that is already there.
    static func replace(_ original: URL, with staged: URL, at finalURL: URL) throws {
        let fm = FileManager.default
        guard finalURL != original else {
            _ = try fm.replaceItemAt(original, withItemAt: staged)
            return
        }
        guard !fm.fileExists(atPath: finalURL.path) else {
            throw FolderServiceError.nameTaken(finalURL.lastPathComponent)
        }
        try fm.moveItem(at: staged, to: finalURL)
        do {
            try fm.removeItem(at: original)
        } catch {
            try? fm.removeItem(at: finalURL)
            throw error
        }
    }

    /// Atomically replace the file at `finalURL` with the given data, using a volume-local
    /// staging directory so the swap survives cross-device and sandbox constraints.
    ///
    /// - Parameters:
    ///   - originalURL: Existing file that will be removed after a successful rename into
    ///     a new location. Pass the same URL as `finalURL` when rewriting in place.
    ///   - finalURL: Destination path for the optimized data.
    ///   - data: The optimized payload to write.
    static func atomicReplace(at originalURL: URL, finalURL: URL, writing data: Data) throws {
        // "IMG.jpg" becoming "IMG.heic" must not overwrite an "IMG.heic" that
        // is a different file. Names that differ only in case are one file on
        // most volumes, so that is a rewrite in place.
        var finalURL = finalURL
        if originalURL.path.lowercased() == finalURL.path.lowercased() {
            finalURL = originalURL
        } else if FileManager.default.fileExists(atPath: finalURL.path) {
            throw FolderServiceError.nameTaken(finalURL.lastPathComponent)
        }

        let stagingDir = try makeReplacementDirectory(near: finalURL)
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        let stagingURL = stagingDir.appendingPathComponent(finalURL.lastPathComponent)
        try data.write(to: stagingURL, options: .atomic)

        let fm = FileManager.default
        if fm.fileExists(atPath: finalURL.path) {
            _ = try fm.replaceItemAt(finalURL, withItemAt: stagingURL)
        } else {
            try fm.moveItem(at: stagingURL, to: finalURL)
        }

        // If the optimized output has a different extension than the original, remove the
        // stale source now that the replacement succeeded.
        if originalURL != finalURL && fm.fileExists(atPath: originalURL.path) {
            try fm.removeItem(at: originalURL)
        }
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
        case .webp:
            return Int64(Double(asset.fileSize) * 0.8)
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
        case .raw, .heif, .jpeg, .png, .gif, .webp:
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
    case nameTaken(String)
    case writeBlockedByVolume(path: String, underlying: Error)

    var errorDescription: String? {
        switch self {
        case .accessDenied:
            return String(localized: "Cannot access the selected folder. Please grant permission.")
        case .scanFailed:
            return String(localized: "Failed to scan the folder contents.")
        case .unsupportedType:
            return String(localized: "File type is not supported for optimization.")
        case .nameTaken(let name):
            return String(localized: "Original kept. Another file is already named \(name).")
        case .optimizationFailed:
            return String(localized: "Failed to optimize the file.")
        case .writeBlockedByVolume(let path, let underlying):
            return String(localized: "The volume hosting \(path) rejected the write (\(underlying.localizedDescription)). Try re-selecting the folder, or granting Full Disk Access in Settings if the SSD requires it.")
        }
    }
}
