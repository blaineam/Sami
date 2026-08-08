import Foundation
import AVFoundation
import CoreMedia

/// Service for generating optimized 5-second video samples for preview comparison
/// Uses AVAssetWriter for accurate representation of final optimization settings
actor VideoSampleOptimizer {

    /// Default sample duration for preview (5 seconds for faster processing)
    static let sampleDuration: TimeInterval = 5.0

    private let videoOptimizer = VideoOptimizer()

    struct SampleResult {
        let originalSampleURL: URL
        let optimizedSampleURL: URL
        let estimatedFullSize: Int64
        let compressionRatio: Double
    }

    /// Generate optimized sample from the middle of the video
    func generateOptimizedSample(
        asset: AVAsset,
        settings: TaskOptimizationConfig,
        progressCallback: @escaping @Sendable (Double) -> Void
    ) async throws -> SampleResult {

        progressCallback(0.1)

        // Get video duration
        let duration = try await asset.load(.duration)
        let durationSeconds = CMTimeGetSeconds(duration)

        // Calculate sample time range (middle of video)
        let sampleRange = calculateSampleRange(
            duration: duration,
            sampleDuration: min(Self.sampleDuration, durationSeconds)
        )

        progressCallback(0.2)

        // Extract original sample (passthrough - very fast)
        let originalSampleURL = try await extractSample(
            from: asset,
            timeRange: sampleRange,
            label: "original"
        )

        progressCallback(0.4)

        // Get original sample size
        let originalSampleSize = try FileManager.default.attributesOfItem(
            atPath: originalSampleURL.path
        )[.size] as? Int64 ?? 0

        // Generate optimized sample using the same AVAssetWriter approach as full optimization
        let optimizedSampleURL = try await generateOptimizedSampleWithWriter(
            from: asset,
            timeRange: sampleRange,
            settings: settings,
            progressCallback: { p in progressCallback(0.4 + p * 0.5) }
        )

        progressCallback(0.95)

        // Get optimized sample size
        let optimizedSampleSize = try FileManager.default.attributesOfItem(
            atPath: optimizedSampleURL.path
        )[.size] as? Int64 ?? 0

        // Calculate compression ratio
        let compressionRatio = originalSampleSize > 0
            ? Double(optimizedSampleSize) / Double(originalSampleSize)
            : 0.5

        // Get original full video size for estimation
        let originalFullSize: Int64
        if let urlAsset = asset as? AVURLAsset {
            let attributes = try FileManager.default.attributesOfItem(atPath: urlAsset.url.path)
            originalFullSize = attributes[.size] as? Int64 ?? 0
        } else {
            // Estimate based on track info
            originalFullSize = Int64(originalSampleSize * Int64(durationSeconds / Self.sampleDuration))
        }

        let estimatedFullSize = Int64(Double(originalFullSize) * compressionRatio)

        progressCallback(1.0)

        return SampleResult(
            originalSampleURL: originalSampleURL,
            optimizedSampleURL: optimizedSampleURL,
            estimatedFullSize: estimatedFullSize,
            compressionRatio: compressionRatio
        )
    }

    /// Generate optimized sample using AVAssetWriter for accurate preview
    private func generateOptimizedSampleWithWriter(
        from asset: AVAsset,
        timeRange: CMTimeRange,
        settings: TaskOptimizationConfig,
        progressCallback: @escaping (Double) -> Void
    ) async throws -> URL {
        // First extract the sample segment as a standalone file
        let sampleURL = try await extractSample(
            from: asset,
            timeRange: timeRange,
            label: "toOptimize"
        )

        // Create optimization settings from task config
        let optimizationSettings = settings.toOptimizationSettings()

        let outputDir = FileManager.default.temporaryDirectory
        let sampleAsset = AVURLAsset(url: sampleURL)

        // Use the full VideoOptimizer pipeline for accurate preview
        let optimizedURL = try await videoOptimizer.optimizeVideo(
            asset: sampleAsset,
            settings: optimizationSettings,
            outputDirectory: outputDir,
            progressCallback: { progress in
                progressCallback(progress)
            }
        )

        // Clean up the intermediate sample
        try? FileManager.default.removeItem(at: sampleURL)

        return optimizedURL
    }

    // MARK: - Private Methods

    /// Calculate the time range for the sample (from the middle of the video)
    private func calculateSampleRange(duration: CMTime, sampleDuration: TimeInterval) -> CMTimeRange {
        let durationSeconds = CMTimeGetSeconds(duration)

        // If video is shorter than sample duration, use full video
        if durationSeconds <= sampleDuration {
            return CMTimeRange(start: .zero, duration: duration)
        }

        // Extract from middle of video for representative sample
        let startSeconds = (durationSeconds - sampleDuration) / 2
        let startTime = CMTime(seconds: startSeconds, preferredTimescale: duration.timescale)
        let sampleTime = CMTime(seconds: sampleDuration, preferredTimescale: duration.timescale)

        return CMTimeRange(start: startTime, duration: sampleTime)
    }

    /// Extract a sample from the video without transcoding (passthrough)
    private func extractSample(
        from asset: AVAsset,
        timeRange: CMTimeRange,
        label: String
    ) async throws -> URL {
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sami_sample_\(label)_\(UUID().uuidString)")
            .appendingPathExtension("mov")

        // Remove existing file if present
        try? FileManager.default.removeItem(at: outputURL)

        guard let exportSession = AVAssetExportSession(
            asset: asset,
            presetName: AVAssetExportPresetPassthrough
        ) else {
            throw VideoSampleError.exportSessionCreationFailed
        }

        exportSession.timeRange = timeRange

        do {
            try await exportSession.export(to: outputURL, as: .mov)
        } catch {
            throw VideoSampleError.extractionFailed
        }

        return outputURL
    }

}

// MARK: - Errors

enum VideoSampleError: LocalizedError {
    case exportSessionCreationFailed
    case extractionFailed
    case extractionCancelled
    case optimizationFailed
    case optimizationCancelled
    case noVideoTrack
    case noVideoAsset
    case compositionFailed

    var errorDescription: String? {
        switch self {
        case .exportSessionCreationFailed:
            return String(localized: "Failed to create export session for video sample")
        case .extractionFailed:
            return String(localized: "Failed to extract video sample")
        case .extractionCancelled:
            return String(localized: "Video sample extraction was cancelled")
        case .optimizationFailed:
            return String(localized: "Failed to optimize video sample")
        case .optimizationCancelled:
            return String(localized: "Video sample optimization was cancelled")
        case .noVideoTrack:
            return String(localized: "Video does not contain a video track")
        case .noVideoAsset:
            return String(localized: "Could not load video asset")
        case .compositionFailed:
            return String(localized: "Failed to create video composition")
        }
    }
}
