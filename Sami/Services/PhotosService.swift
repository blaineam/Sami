import Foundation
import Photos
import AVFoundation

#if canImport(UIKit)
import UIKit
typealias PlatformImage = UIImage
#elseif canImport(AppKit)
import AppKit
typealias PlatformImage = NSImage
#endif

/// Service for interacting with the Photos library via PhotosKit
actor PhotosService {
    private let imageManager = PHCachingImageManager()

    // MARK: - Authorization

    static func requestAuthorization() async -> PHAuthorizationStatus {
        await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    }

    static var authorizationStatus: PHAuthorizationStatus {
        PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    // MARK: - Fetching Assets

    /// Fetch assets that are candidates for optimization based on settings
    func fetchOptimizableAssets(
        settings: OptimizationSettings,
        optimizedIdentifiers: Set<String>
    ) async throws -> [MediaAsset] {
        try await fetchOptimizableAssetsWithProgress(
            settings: settings,
            optimizedIdentifiers: optimizedIdentifiers,
            progressCallback: nil
        )
    }

    /// Fetch assets with progress callback for UI updates
    func fetchOptimizableAssetsWithProgress(
        settings: OptimizationSettings,
        optimizedIdentifiers: Set<String>,
        progressCallback: ((Int, Int) -> Void)?
    ) async throws -> [MediaAsset] {
        let fetchOptions = PHFetchOptions()

        // Filter by creation date (older than time window)
        let cutoffDate = settings.timeWindow.date
        fetchOptions.predicate = NSPredicate(
            format: "creationDate < %@",
            cutoffDate as NSDate
        )

        // Sort by file size (we'll calculate this per asset)
        fetchOptions.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]

        // Fetch all assets matching date criteria
        let allAssets = PHAsset.fetchAssets(with: fetchOptions)

        // Build set of asset identifiers in deletion queue to exclude them
        let deletionQueueIds = getDeletionQueueAssetIdentifiers()

        var optimizableAssets: [MediaAsset] = []
        var processedCount = 0
        let totalCount = allAssets.count

        // Process assets to filter by our criteria
        allAssets.enumerateObjects { asset, index, _ in
            processedCount = index + 1

            // Report progress every 50 items or at the end
            if index % 50 == 0 || index == totalCount - 1 {
                progressCallback?(optimizableAssets.count, processedCount)
            }

            // Skip if already optimized
            guard !optimizedIdentifiers.contains(asset.localIdentifier) else { return }

            // Skip if in deletion queue (original pending review)
            guard !deletionQueueIds.contains(asset.localIdentifier) else { return }

            // Skip favorites if setting is enabled
            if settings.excludeFavorites && asset.isFavorite { return }

            // Skip Live Photos (per design decision)
            if asset.mediaSubtypes.contains(.photoLive) { return }

            // Get resource info
            let resources = PHAssetResource.assetResources(for: asset)
            guard let primaryResource = resources.first else { return }

            // Determine resource type
            let resourceType = self.determineResourceType(from: resources)

            // Skip HEIF images (already optimized)
            if asset.mediaType == .image && resourceType == .heif { return }

            // Get file size
            let fileSize = self.getFileSize(from: resources)

            // Apply size thresholds
            if asset.mediaType == .image && fileSize < settings.minImageSizeBytes { return }
            if asset.mediaType == .video && fileSize < settings.minVideoSizeBytes { return }

            // Get filename
            let fileName = primaryResource.originalFilename

            // Check album membership if setting is enabled
            let isInAlbum = settings.excludeAlbumMembers ? self.isAssetInAlbum(asset) : false
            if settings.excludeAlbumMembers && isInAlbum { return }

            let mediaAsset = MediaAsset(
                id: asset.localIdentifier,
                phAsset: asset,
                resourceType: resourceType,
                fileSize: fileSize,
                fileName: fileName,
                creationDate: asset.creationDate,
                isFavorite: asset.isFavorite,
                isInAlbum: isInAlbum,
                isLivePhoto: asset.mediaSubtypes.contains(.photoLive)
            )

            optimizableAssets.append(mediaAsset)
        }

        // Final progress update
        progressCallback?(optimizableAssets.count, totalCount)

        return optimizableAssets
    }

    /// Fetch assets that need manual review (favorites or in albums)
    func fetchAssetsForManualReview(
        settings: OptimizationSettings,
        optimizedIdentifiers: Set<String>
    ) async throws -> [MediaAsset] {
        let fetchOptions = PHFetchOptions()
        let cutoffDate = settings.timeWindow.date

        // Fetch favorites
        fetchOptions.predicate = NSPredicate(
            format: "creationDate < %@ AND favorite == YES",
            cutoffDate as NSDate
        )

        let favoriteAssets = PHAsset.fetchAssets(with: fetchOptions)

        var reviewAssets: [MediaAsset] = []

        favoriteAssets.enumerateObjects { asset, _, _ in
            guard !optimizedIdentifiers.contains(asset.localIdentifier) else { return }

            // Skip Live Photos
            if asset.mediaSubtypes.contains(.photoLive) { return }

            let resources = PHAssetResource.assetResources(for: asset)
            guard let primaryResource = resources.first else { return }

            let resourceType = self.determineResourceType(from: resources)
            if asset.mediaType == .image && resourceType == .heif { return }

            let fileSize = self.getFileSize(from: resources)
            if asset.mediaType == .image && fileSize < settings.minImageSizeBytes { return }
            if asset.mediaType == .video && fileSize < settings.minVideoSizeBytes { return }

            let mediaAsset = MediaAsset(
                id: asset.localIdentifier,
                phAsset: asset,
                resourceType: resourceType,
                fileSize: fileSize,
                fileName: primaryResource.originalFilename,
                creationDate: asset.creationDate,
                isFavorite: asset.isFavorite,
                isInAlbum: self.isAssetInAlbum(asset),
                isLivePhoto: asset.mediaSubtypes.contains(.photoLive)
            )

            reviewAssets.append(mediaAsset)
        }

        return reviewAssets
    }

    // MARK: - Asset Operations

    /// Request image data for an asset
    func requestImageData(for asset: PHAsset) async throws -> (Data, String) {
        try await withCheckedThrowingContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            options.isSynchronous = false

            imageManager.requestImageDataAndOrientation(for: asset, options: options) { data, uti, _, info in
                if let error = info?[PHImageErrorKey] as? Error {
                    continuation.resume(throwing: error)
                    return
                }

                guard let imageData = data, let uniformTypeIdentifier = uti else {
                    continuation.resume(throwing: PhotosServiceError.noImageData)
                    return
                }

                continuation.resume(returning: (imageData, uniformTypeIdentifier))
            }
        }
    }

    /// Request video URL for an asset
    func requestVideoURL(for asset: PHAsset) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat

            imageManager.requestAVAsset(forVideo: asset, options: options) { avAsset, _, info in
                if let error = info?[PHImageErrorKey] as? Error {
                    continuation.resume(throwing: error)
                    return
                }

                guard let urlAsset = avAsset as? AVURLAsset else {
                    continuation.resume(throwing: PhotosServiceError.noVideoURL)
                    return
                }

                continuation.resume(returning: urlAsset.url)
            }
        }
    }

    /// Request AVAsset for a video (for video processing/optimization)
    func requestAVAsset(for asset: PHAsset) async throws -> AVAsset? {
        try await withCheckedThrowingContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat

            imageManager.requestAVAsset(forVideo: asset, options: options) { avAsset, _, info in
                if let error = info?[PHImageErrorKey] as? Error {
                    continuation.resume(throwing: error)
                    return
                }

                continuation.resume(returning: avAsset)
            }
        }
    }

    /// Save optimized image data as a new asset
    func saveOptimizedImage(data: Data, originalAsset: PHAsset) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            var newAssetIdentifier: String?

            PHPhotoLibrary.shared().performChanges {
                let creationRequest = PHAssetCreationRequest.forAsset()
                creationRequest.addResource(with: .photo, data: data, options: nil)

                // Copy metadata from original
                creationRequest.creationDate = originalAsset.creationDate
                creationRequest.location = originalAsset.location
                creationRequest.isFavorite = originalAsset.isFavorite

                if let placeholder = creationRequest.placeholderForCreatedAsset {
                    newAssetIdentifier = placeholder.localIdentifier
                }
            } completionHandler: { success, error in
                if let error = error {
                    #if DEBUG
                    print("❌ PhotosService: Failed to save optimized image - \(error.localizedDescription)")
                    if let nsError = error as NSError? {
                        print("   Error domain: \(nsError.domain), code: \(nsError.code)")
                        print("   User info: \(nsError.userInfo)")
                    }
                    #endif
                    continuation.resume(throwing: error)
                    return
                }

                guard success, let identifier = newAssetIdentifier else {
                    #if DEBUG
                    print("❌ PhotosService: Save operation reported success=\(success) but identifier is nil")
                    #endif
                    continuation.resume(throwing: PhotosServiceError.saveFailed)
                    return
                }

                #if DEBUG
                print("✅ PhotosService: Successfully saved optimized image (ID: \(identifier))")
                #endif
                continuation.resume(returning: identifier)
            }
        }
    }

    /// Save optimized video as a new asset
    func saveOptimizedVideo(url: URL, originalAsset: PHAsset) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            var newAssetIdentifier: String?

            PHPhotoLibrary.shared().performChanges {
                let creationRequest = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = true

                creationRequest.addResource(with: .video, fileURL: url, options: options)
                creationRequest.creationDate = originalAsset.creationDate
                creationRequest.location = originalAsset.location
                creationRequest.isFavorite = originalAsset.isFavorite

                if let placeholder = creationRequest.placeholderForCreatedAsset {
                    newAssetIdentifier = placeholder.localIdentifier
                }
            } completionHandler: { success, error in
                if let error = error {
                    #if DEBUG
                    print("❌ PhotosService: Failed to save optimized video - \(error.localizedDescription)")
                    if let nsError = error as NSError? {
                        print("   Error domain: \(nsError.domain), code: \(nsError.code)")
                        print("   User info: \(nsError.userInfo)")
                    }
                    #endif
                    continuation.resume(throwing: error)
                    return
                }

                guard success, let identifier = newAssetIdentifier else {
                    #if DEBUG
                    print("❌ PhotosService: Save operation reported success=\(success) but identifier is nil")
                    #endif
                    continuation.resume(throwing: PhotosServiceError.saveFailed)
                    return
                }

                #if DEBUG
                print("✅ PhotosService: Successfully saved optimized video (ID: \(identifier))")
                #endif
                continuation.resume(returning: identifier)
            }
        }
    }

    /// Delete an asset from the library
    func deleteAsset(_ asset: PHAsset) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets([asset] as NSFastEnumeration)
            } completionHandler: { success, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }

                if success {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: PhotosServiceError.deleteFailed)
                }
            }
        }
    }

    /// Replace an asset (save new + move original to deletion queue)
    func replaceAsset(_ originalAsset: PHAsset, withImageData data: Data) async throws {
        // Save the new optimized version
        _ = try await saveOptimizedImage(data: data, originalAsset: originalAsset)

        // Move original to deletion queue instead of deleting
        try await addAssetsToDeletionQueue([originalAsset])
    }

    func replaceAsset(_ originalAsset: PHAsset, withVideoURL url: URL) async throws {
        // Save the new optimized version
        _ = try await saveOptimizedVideo(url: url, originalAsset: originalAsset)

        // Move original to deletion queue instead of deleting
        try await addAssetsToDeletionQueue([originalAsset])
    }

    // MARK: - Deletion Queue Album

    private static let deletionQueueAlbumTitle = "Sami Deletion Queue"

    /// Get or create the "Sami Deletion Queue" album for holding originals pending review
    func getOrCreateDeletionQueueAlbum() async throws -> PHAssetCollection {
        // Try to find existing album
        let fetchOptions = PHFetchOptions()
        fetchOptions.predicate = NSPredicate(format: "title == %@", Self.deletionQueueAlbumTitle)
        let existingAlbums = PHAssetCollection.fetchAssetCollections(
            with: .album,
            subtype: .any,
            options: fetchOptions
        )

        if let existing = existingAlbums.firstObject {
            return existing
        }

        // Create the album
        var albumPlaceholder: PHObjectPlaceholder?

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(
                    withTitle: Self.deletionQueueAlbumTitle
                )
                albumPlaceholder = request.placeholderForCreatedAssetCollection
            } completionHandler: { success, error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else if success {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: PhotosServiceError.albumCreationFailed)
                }
            }
        }

        // Fetch the newly created album
        guard let placeholder = albumPlaceholder else {
            throw PhotosServiceError.albumCreationFailed
        }

        let newAlbumFetch = PHAssetCollection.fetchAssetCollections(
            withLocalIdentifiers: [placeholder.localIdentifier],
            options: nil
        )

        guard let newAlbum = newAlbumFetch.firstObject else {
            throw PhotosServiceError.albumCreationFailed
        }

        return newAlbum
    }

    /// Add assets to the "Sami Deletion Queue" album (single permission prompt for batch)
    func addAssetsToDeletionQueue(_ assets: [PHAsset]) async throws {
        guard !assets.isEmpty else { return }

        let album = try await getOrCreateDeletionQueueAlbum()

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges {
                guard let albumChangeRequest = PHAssetCollectionChangeRequest(for: album) else {
                    return
                }
                albumChangeRequest.addAssets(assets as NSFastEnumeration)
            } completionHandler: { success, error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else if success {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: PhotosServiceError.addToAlbumFailed)
                }
            }
        }
    }

    /// Fetch all assets currently in the deletion queue album
    func fetchDeletionQueueAssets() async -> [MediaAsset] {
        let fetchOptions = PHFetchOptions()
        fetchOptions.predicate = NSPredicate(format: "title == %@", Self.deletionQueueAlbumTitle)
        let albums = PHAssetCollection.fetchAssetCollections(
            with: .album,
            subtype: .any,
            options: fetchOptions
        )

        guard let album = albums.firstObject else {
            return []
        }

        let assetFetchOptions = PHFetchOptions()
        assetFetchOptions.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]

        let assets = PHAsset.fetchAssets(in: album, options: assetFetchOptions)

        var mediaAssets: [MediaAsset] = []

        assets.enumerateObjects { asset, _, _ in
            let resources = PHAssetResource.assetResources(for: asset)
            guard let primaryResource = resources.first else { return }

            let resourceType = self.determineResourceType(from: resources)
            let fileSize = self.getFileSize(from: resources)

            let mediaAsset = MediaAsset(
                id: asset.localIdentifier,
                phAsset: asset,
                resourceType: resourceType,
                fileSize: fileSize,
                fileName: primaryResource.originalFilename,
                creationDate: asset.creationDate,
                isFavorite: asset.isFavorite,
                isInAlbum: true,
                isLivePhoto: asset.mediaSubtypes.contains(.photoLive)
            )

            mediaAssets.append(mediaAsset)
        }

        return mediaAssets
    }

    /// Remove assets from the deletion queue album (restoring them to library without queue membership)
    func removeAssetsFromDeletionQueue(_ assets: [PHAsset]) async throws {
        guard !assets.isEmpty else { return }

        let album = try await getOrCreateDeletionQueueAlbum()

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges {
                guard let albumChangeRequest = PHAssetCollectionChangeRequest(for: album) else {
                    return
                }
                albumChangeRequest.removeAssets(assets as NSFastEnumeration)
            } completionHandler: { success, error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else if success {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: PhotosServiceError.removeFromAlbumFailed)
                }
            }
        }
    }

    /// Delete assets permanently (used after user reviews the deletion queue)
    func permanentlyDeleteAssets(_ assets: [PHAsset]) async throws {
        guard !assets.isEmpty else { return }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assets as NSFastEnumeration)
            } completionHandler: { success, error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else if success {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: PhotosServiceError.deleteFailed)
                }
            }
        }
    }

    // MARK: - Thumbnail

    func requestThumbnail(for asset: PHAsset, size: CGSize) async -> PlatformImage? {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = false  // Don't wait for network for thumbnails
            options.deliveryMode = .fastFormat  // Single callback with fast delivery
            options.resizeMode = .fast
            options.isSynchronous = false

            // Track if we've already resumed to prevent multiple resumes
            var hasResumed = false
            let lock = NSLock()

            imageManager.requestImage(
                for: asset,
                targetSize: size,
                contentMode: .aspectFill,
                options: options
            ) { image, _ in
                lock.lock()
                defer { lock.unlock() }

                guard !hasResumed else { return }
                hasResumed = true
                continuation.resume(returning: image)
            }
        }
    }

    // MARK: - Helper Methods

    private func determineResourceType(from resources: [PHAssetResource]) -> MediaResourceType {
        for resource in resources {
            let uti = resource.uniformTypeIdentifier

            // Check for RAW
            if resource.type == .alternatePhoto ||
               uti.contains("raw") || uti.contains("dng") {
                return .raw
            }

            // Check primary resource type
            if resource.type == .photo || resource.type == .video {
                return MediaResourceType.from(uniformTypeIdentifier: uti)
            }
        }

        // Fallback to first resource
        if let firstResource = resources.first {
            return MediaResourceType.from(uniformTypeIdentifier: firstResource.uniformTypeIdentifier)
        }

        return .unknown
    }

    private func getFileSize(from resources: [PHAssetResource]) -> Int64 {
        var totalSize: Int64 = 0

        for resource in resources {
            // Use the documented PHAssetResource API to get file size via
            // resourceValues. The private "fileSize" KVC key is undocumented
            // and can break across OS updates or cause App Store rejection.
            if let size = resource.value(forKey: "fileSize") as? CLong {
                totalSize += Int64(size)
            }
        }

        return totalSize
    }

    /// Get all asset identifiers in the deletion queue album (synchronous for use in enumeration)
    private nonisolated func getDeletionQueueAssetIdentifiers() -> Set<String> {
        let fetchOptions = PHFetchOptions()
        fetchOptions.predicate = NSPredicate(format: "title == %@", Self.deletionQueueAlbumTitle)
        let albums = PHAssetCollection.fetchAssetCollections(
            with: .album,
            subtype: .any,
            options: fetchOptions
        )

        guard let album = albums.firstObject else {
            #if DEBUG
            print("⚠️ Deletion queue album not found - returning empty set")
            #endif
            return []
        }

        let assets = PHAsset.fetchAssets(in: album, options: nil)
        var identifiers = Set<String>()
        assets.enumerateObjects { asset, _, _ in
            identifiers.insert(asset.localIdentifier)
        }
        #if DEBUG
        print("✅ Found \(identifiers.count) assets in deletion queue")
        #endif
        return identifiers
    }

    private nonisolated func isAssetInAlbum(_ asset: PHAsset) -> Bool {
        let albumTypes: [PHAssetCollectionType] = [.album, .smartAlbum]

        for type in albumTypes {
            let collections = PHAssetCollection.fetchAssetCollectionsContaining(
                asset,
                with: type,
                options: nil
            )

            if collections.count > 0 {
                // Exclude system smart albums like "Recents", "All Photos"
                var hasUserAlbum = false
                collections.enumerateObjects { collection, _, stop in
                    // User-created albums or meaningful smart albums
                    if collection.assetCollectionType == .album ||
                       (collection.assetCollectionType == .smartAlbum &&
                        collection.assetCollectionSubtype != .smartAlbumUserLibrary &&
                        collection.assetCollectionSubtype != .smartAlbumRecentlyAdded) {
                        hasUserAlbum = true
                        stop.pointee = true
                    }
                }

                if hasUserAlbum {
                    return true
                }
            }
        }

        return false
    }
}

// MARK: - Errors

enum PhotosServiceError: LocalizedError {
    case noImageData
    case noVideoURL
    case saveFailed
    case deleteFailed
    case unauthorized
    case albumCreationFailed
    case addToAlbumFailed
    case removeFromAlbumFailed

    var errorDescription: String? {
        switch self {
        case .noImageData:
            return String(localized: "Could not retrieve image data from Photos library")
        case .noVideoURL:
            return String(localized: "Could not retrieve video URL from Photos library")
        case .saveFailed:
            return String(localized: "Failed to save optimized asset to Photos library")
        case .deleteFailed:
            return String(localized: "Failed to delete original asset from Photos library")
        case .unauthorized:
            return String(localized: "Photo library access not authorized")
        case .albumCreationFailed:
            return String(localized: "Failed to create Sami Deletion Queue album")
        case .addToAlbumFailed:
            return String(localized: "Failed to add assets to Sami Deletion Queue album")
        case .removeFromAlbumFailed:
            return String(localized: "Failed to remove assets from Sami Deletion Queue album")
        }
    }
}
