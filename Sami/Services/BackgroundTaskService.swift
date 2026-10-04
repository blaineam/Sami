import Foundation
import SwiftData

#if os(iOS)
import BackgroundTasks
#endif

/// Service for managing background optimization tasks
final class BackgroundTaskService: Sendable {
    let modelContainer: ModelContainer

    init(modelContainer: ModelContainer) {
        self.modelContainer = modelContainer
    }

    // MARK: - Background Optimization

    /// Perform background optimization (called from BGProcessingTask handler)
    @MainActor
    func performBackgroundOptimization() async throws {
        let settings = OptimizationSettings.load()

        guard settings.enableBackgroundOptimization else {
            return
        }

        // This pass has no backup folder, so it must not replace originals the
        // user asked to have backed up first.
        guard !settings.createBackup else {
            return
        }

        // Create services
        let photosService = PhotosService()
        let imageOptimizer = ImageOptimizer()
        let videoOptimizer = VideoOptimizer()
        let store = OptimizedAssetStore(modelContainer: modelContainer)

        // Get already optimized identifiers
        let optimizedIdentifiers = try await store.getOptimizedIdentifiers()

        // Fetch assets to optimize
        let assets = try await photosService.fetchOptimizableAssets(
            settings: settings,
            optimizedIdentifiers: optimizedIdentifiers
        )

        // Limit number of assets per background run to avoid timeout
        let maxAssetsPerRun = 10
        let assetsToOptimize = Array(assets.prefix(maxAssetsPerRun))

        // Process each asset
        for asset in assetsToOptimize {
            do {
                try await optimizeAsset(
                    asset,
                    settings: settings,
                    photosService: photosService,
                    imageOptimizer: imageOptimizer,
                    videoOptimizer: videoOptimizer,
                    store: store
                )
            } catch {
                // Log error but continue with other assets
                #if DEBUG
                print("Background optimization failed for asset \(asset.id): \(error)")
                #endif
            }
        }
    }

    /// Optimize a single asset
    private func optimizeAsset(
        _ asset: MediaAsset,
        settings: OptimizationSettings,
        photosService: PhotosService,
        imageOptimizer: ImageOptimizer,
        videoOptimizer: VideoOptimizer,
        store: OptimizedAssetStore
    ) async throws {
        let originalSize = asset.fileSize

        if asset.isImage {
            // Get image data
            let (data, _) = try await photosService.requestImageData(for: asset.phAsset)

            // Optimize
            // Coerced, because this replaces an asset in the photo library
            // rather than writing a file: see `forPhotosLibrary`.
            let optimizedData = try await imageOptimizer.optimizeImage(
                data: data,
                sourceType: asset.resourceType,
                settings: settings.forPhotosLibrary
            )

            // Only a smaller result replaces the photo — the same rule every
            // foreground path follows. Unchanged bytes come back when nothing
            // smaller looked the same.
            guard Int64(optimizedData.count) < originalSize else { return }

            // Replace in Photos library
            try await photosService.replaceAsset(asset.phAsset, withImageData: optimizedData)

            // Record optimization
            try await store.recordOptimization(
                assetIdentifier: asset.id,
                originalSize: originalSize,
                optimizedSize: Int64(optimizedData.count),
                compressionType: asset.resourceType
            )

        } else if asset.isVideo {
            // Get video URL
            let videoURL = try await photosService.requestVideoURL(for: asset.phAsset)

            // Optimize
            let outputDirectory = FileManager.default.temporaryDirectory
            let optimizedURL = try await videoOptimizer.optimizeVideo(
                at: videoURL,
                settings: settings,
                outputDirectory: outputDirectory
            )

            // Get optimized size
            let optimizedAttributes = try FileManager.default.attributesOfItem(atPath: optimizedURL.path)
            let optimizedSize = optimizedAttributes[.size] as? Int64 ?? 0

            guard optimizedSize < originalSize else {
                try? FileManager.default.removeItem(at: optimizedURL)
                return
            }

            // Replace in Photos library
            try await photosService.replaceAsset(asset.phAsset, withVideoURL: optimizedURL)

            // Clean up temp file
            try? FileManager.default.removeItem(at: optimizedURL)

            // Record optimization
            try await store.recordOptimization(
                assetIdentifier: asset.id,
                originalSize: originalSize,
                optimizedSize: optimizedSize,
                compressionType: .video
            )
        }
    }

    // MARK: - Scheduling

    #if os(iOS)
    /// Schedule background optimization task
    static func scheduleBackgroundOptimization(requiresExternalPower: Bool = true) {
        let request = BGProcessingTaskRequest(identifier: "com.blainemiller.sami.optimize")
        request.requiresNetworkConnectivity = false
        request.requiresExternalPower = requiresExternalPower

        do {
            try BGTaskScheduler.shared.submit(request)
            #if DEBUG
            print("Background optimization scheduled")
            #endif
        } catch {
            #if DEBUG
            print("Failed to schedule background optimization: \(error)")
            #endif
        }
    }

    /// Schedule app refresh task
    static func scheduleAppRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: "com.blainemiller.sami.refresh")
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60) // 15 minutes

        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            #if DEBUG
            print("Failed to schedule app refresh: \(error)")
            #endif
        }
    }

    /// Cancel all scheduled background tasks
    static func cancelAllTasks() {
        BGTaskScheduler.shared.cancelAllTaskRequests()
    }
    #endif
}

// MARK: - Task Identifiers

enum BackgroundTaskIdentifier {
    static let optimize = "com.blainemiller.sami.optimize"
    static let refresh = "com.blainemiller.sami.refresh"
}
