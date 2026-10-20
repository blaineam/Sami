import Foundation
import Photos
import AVFoundation
import CoreLocation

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

    static func requestAuthorization(for level: PHAccessLevel = .readWrite) async -> PHAuthorizationStatus {
        // A UI-test launch never touches the library: the simulator would
        // put a permission alert over the screen under test.
        guard !isOffLimits else { return .denied }
        return await PHPhotoLibrary.requestAuthorization(for: level)
    }

    /// True in a UI-test launch, where every library read finds nothing.
    nonisolated static var isOffLimits: Bool { SamiUITestMode.isActive }

    static var authorizationStatus: PHAuthorizationStatus {
        PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    // MARK: - Fetching Assets

    /// Fetch assets that are candidates for optimization based on settings
    func fetchOptimizableAssets(
        settings: OptimizationSettings,
        optimizedIdentifiers: Set<String>,
        includeLivePhotos: Bool = false,
        needsAlbumMembership: Bool = false
    ) async throws -> [MediaAsset] {
        try await fetchOptimizableAssetsWithProgress(
            settings: settings,
            optimizedIdentifiers: optimizedIdentifiers,
            includeLivePhotos: includeLivePhotos,
            needsAlbumMembership: needsAlbumMembership,
            progressCallback: nil
        )
    }

    /// Fetch assets with progress callback for UI updates
    ///
    /// - Parameter includeLivePhotos: a task that compresses Live Photos asks
    ///   for them; everything else leaves them out.
    func fetchOptimizableAssetsWithProgress(
        settings: OptimizationSettings,
        optimizedIdentifiers: Set<String>,
        includeLivePhotos: Bool = false,
        needsAlbumMembership: Bool = false,
        progressCallback: ((Int, Int) -> Void)?
    ) async throws -> [MediaAsset] {
        guard !Self.isOffLimits else { return [] }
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

            // Live Photos only when the task says what to do with them
            let isLivePhoto = asset.mediaSubtypes.contains(.photoLive)
            if isLivePhoto && !includeLivePhotos { return }

            // Get resource info
            let resources = PHAssetResource.assetResources(for: asset)
            guard let primaryResource = resources.first else { return }

            // Determine resource type
            let resourceType = self.determineResourceType(from: resources)

            // Skip HEIF images (already optimized). A Live Photo's still is
            // HEIF too, but its video is where the space is.
            if asset.mediaType == .image && resourceType == .heif && !isLivePhoto { return }

            // Get file size
            let fileSize = self.getFileSize(from: resources)

            // Apply size thresholds
            if asset.mediaType == .image && fileSize < settings.minImageSizeBytes { return }
            if asset.mediaType == .video && fileSize < settings.minVideoSizeBytes { return }

            // Get filename
            let fileName = primaryResource.originalFilename

            // Check album membership if setting is enabled
            let isInAlbum = (settings.excludeAlbumMembers || needsAlbumMembership)
                ? self.isAssetInAlbum(asset) : false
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

    // MARK: - Creating Assets

    /// What a new asset should carry over from the one it stands in for.
    nonisolated struct LibraryMetadata: Sendable {
        var creationDate: Date?
        var location: CLLocation?
        var isFavorite: Bool
        var isHidden: Bool

        init(creationDate: Date?, location: CLLocation?, isFavorite: Bool, isHidden: Bool) {
            self.creationDate = creationDate
            self.location = location
            self.isFavorite = isFavorite
            self.isHidden = isHidden
        }

        init(copying asset: PHAsset) {
            self.init(
                creationDate: asset.creationDate, location: asset.location,
                isFavorite: asset.isFavorite, isHidden: asset.isHidden)
        }
    }

    /// One file of a new asset and the part it plays in it.
    nonisolated struct NewResource: Sendable {
        var type: PHAssetResourceType
        var url: URL
        var originalFilename: String?
    }

    /// Adds an asset built from `resources` in a single change: the files, the
    /// metadata, and membership of `albums`.
    ///
    /// One request matters twice over. A Live Photo's still and video, or a
    /// photo and its RAW, only become one asset when they arrive together;
    /// and an asset added to its albums in the same change can never exist
    /// half-filed if the app is stopped between two requests.
    ///
    /// - Parameter moveFiles: the library takes the files instead of copying
    ///   them. Only for temporary files the caller does not need afterwards.
    /// - Returns: the new asset's local identifier.
    func createAsset(
        resources: [NewResource],
        metadata: LibraryMetadata,
        albums: [PHAssetCollection],
        moveFiles: Bool
    ) async throws -> String {
        guard !resources.isEmpty else { throw PhotosServiceError.saveFailed }
        return try await withCheckedThrowingContinuation { continuation in
            var newAssetIdentifier: String?

            PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                for resource in resources {
                    let options = PHAssetResourceCreationOptions()
                    options.shouldMoveFile = moveFiles
                    if let name = resource.originalFilename {
                        options.originalFilename = name
                    }
                    request.addResource(with: resource.type, fileURL: resource.url, options: options)
                }
                // Unset rather than nil: with nothing given, the library reads
                // the date and place from the file itself.
                if let creationDate = metadata.creationDate {
                    request.creationDate = creationDate
                }
                if let location = metadata.location {
                    request.location = location
                }
                request.isFavorite = metadata.isFavorite
                request.isHidden = metadata.isHidden

                guard let placeholder = request.placeholderForCreatedAsset else { return }
                newAssetIdentifier = placeholder.localIdentifier
                for album in albums where album.canPerform(.addContent) {
                    PHAssetCollectionChangeRequest(for: album)?
                        .addAssets([placeholder] as NSFastEnumeration)
                }
            } completionHandler: { success, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if success, let identifier = newAssetIdentifier {
                    continuation.resume(returning: identifier)
                } else {
                    continuation.resume(throwing: PhotosServiceError.saveFailed)
                }
            }
        }
    }

    /// Adds a compressed copy in place of `original`, filed in the same
    /// albums with the same date, place, favourite and hidden state, then puts
    /// the original in the Deletion Queue. The original is not deleted here.
    ///
    /// - Returns: the copy's local identifier.
    func replace(
        _ original: PHAsset, with resources: [NewResource]
    ) async throws -> String {
        let identifier = try await createAsset(
            resources: resources,
            metadata: LibraryMetadata(copying: original),
            albums: AlbumSnapshot.collections(containing: original),
            moveFiles: true
        )
        try await addAssetsToDeletionQueue([original])
        return identifier
    }

    /// Assets by local identifier, skipping any that no longer exist.
    nonisolated static func assets(withIdentifiers identifiers: [String]) -> [PHAsset] {
        guard !identifiers.isEmpty, !isOffLimits else { return [] }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        var result: [PHAsset] = []
        fetched.enumerateObjects { asset, _, _ in result.append(asset) }
        return result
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

    // MARK: - Deletion Queue Album

    nonisolated static let deletionQueueAlbumTitle = "Sami Deletion Queue"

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
        guard !Self.isOffLimits else { return [] }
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

        // With the Sami Delete Helper installed and switched on, it confirms the system's
        // "Allow Sami to delete…" sheet for this one request; otherwise the person answers it.
        try await DeleteConfirmation.cover(count: assets.count) {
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
    }

    // MARK: - Thumbnail

    func requestThumbnail(for asset: PHAsset, size: CGSize) async -> PlatformImage? {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = false  // Don't wait for network for thumbnails
            // Opportunistic, waiting for the final image: `.fastFormat` hands
            // back only what is already cached, which for a photo added
            // moments ago (a compressed copy, a restored original) is nothing,
            // and the grid drew a placeholder for good.
            options.deliveryMode = .opportunistic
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
            ) { image, info in
                lock.lock()
                defer { lock.unlock() }

                let isDegraded = (info?[PHImageResultIsDegradedKey] as? NSNumber)?.boolValue ?? false
                guard !hasResumed, !isDegraded else { return }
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

    /// In one of the person's own albums. Smart albums are the library
    /// sorting by kind ("Videos", "Live Photos", "Favorites", "Selfies"), so
    /// counting them made every video and Live Photo an "album member".
    private nonisolated func isAssetInAlbum(_ asset: PHAsset) -> Bool {
        !AlbumSnapshot.collections(containing: asset).isEmpty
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
