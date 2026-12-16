import Foundation
@preconcurrency import AVFoundation
import Lathe
import LatheAV1
import LatheCore
import CoreMedia
import CoreVideo
import VideoToolbox

/// Service for optimizing videos with configurable codec, bitrate, resolution, and frame rate control
/// Uses AVAssetWriter + AVAssetReader for fine-grained encoding parameters
actor VideoOptimizer {

    // MARK: - Main Optimization Entry Point

    /// Optimize a video from PhotosKit asset
    func optimizeVideo(
        asset: AVAsset,
        settings: OptimizationSettings,
        outputDirectory: URL,
        progressCallback: (@Sendable (Double) -> Void)? = nil,
        containerExtension: String? = nil
    ) async throws -> URL {
        let fileExtension = containerExtension ?? Self.defaultExtension(for: settings.videoCodec)
        let outputURL = outputDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(fileExtension)

        // Check if video needs processing
        let videoInfo = try await getVideoInfo(from: asset)

        // Determine target resolution
        let targetResolution = calculateTargetResolution(
            source: videoInfo.resolution,
            maxResolution: settings.maxVideoResolution
        )

        // Determine target frame rate
        let targetFrameRate = calculateTargetFrameRate(
            source: videoInfo.frameRate,
            maxFrameRate: settings.maxFrameRate
        )

        // Calculate target bitrate
        var targetBitrate = calculateTargetBitrate(
            sourceResolution: videoInfo.resolution,
            targetResolution: targetResolution,
            sourceFrameRate: videoInfo.frameRate,
            targetFrameRate: targetFrameRate,
            sourceBitrate: videoInfo.bitrate,
            maxResolution: settings.maxVideoResolution,
            quality: settings.autoVideoQuality ? nil : settings.videoQuality,
            codec: settings.videoCodec
        )

        // Determine HDR status
        let preserveHDR = settings.preserveVideoHDR && videoInfo.isHDR
        var encodeProgress = progressCallback

        if settings.visuallyLosslessVideo {
            // The search is about a third of the work; the full encode the rest.
            let ceiling = visuallyLosslessCeiling(
                info: videoInfo, targetResolution: targetResolution,
                targetFrameRate: targetFrameRate, fallback: targetBitrate, codec: settings.videoCodec)
            let searchProgress = ProgressHandle(sink: progressCallback.map { report in
                ObservingProgressSink { update in
                    if let fraction = update.fraction { report(fraction * 0.3) }
                }
            })
            let outcome = try await VideoQualitySearch(
                search: QualitySearch(range: 0...1, maximumAttempts: 6)
            ).run(
                asset: asset, outputExtension: fileExtension,
                scratchDirectory: outputDirectory, progress: searchProgress
            ) { sample, value, output in
                try await self.encode(
                    asset: AVURLAsset(url: sample), to: output, settings: settings,
                    resolution: targetResolution, frameRate: targetFrameRate,
                    bitrate: Self.bitrate(for: value, ceiling: ceiling), preserveHDR: preserveHDR,
                    progressCallback: nil)
            }
            guard let value = outcome.value else {
                // Nothing looked the same. An unchanged copy is "not smaller",
                // which every caller already answers by keeping the original.
                return try unchangedCopy(of: asset, at: outputURL)
            }
            targetBitrate = Self.bitrate(for: value, ceiling: ceiling)
            encodeProgress = progressCallback.map { report in { @Sendable fraction in report(0.3 + fraction * 0.7) } }
        }

        try await encode(
            asset: asset, to: outputURL, settings: settings,
            resolution: targetResolution, frameRate: targetFrameRate,
            bitrate: targetBitrate, preserveHDR: preserveHDR,
            progressCallback: encodeProgress)

        return outputURL
    }

    // MARK: - Containers

    /// AV1 has a standard home in MP4 and none in QuickTime.
    nonisolated static func defaultExtension(for codec: VideoCodec) -> String {
        codec == .hevc ? "mov" : "mp4"
    }

    /// The container for a result that takes over a file's name: the file's
    /// own when it can hold the codec, so the name stays true, and otherwise
    /// the codec's usual one.
    nonisolated static func replacementExtension(for original: String, codec: VideoCodec) -> String {
        let original = original.lowercased()
        let usable: Set<String> = codec == .av1 ? ["mp4"] : ["mp4", "m4v", "mov"]
        return usable.contains(original) ? original : defaultExtension(for: codec)
    }

    /// One encode at a fixed bitrate: SVT-AV1 through Lathe (no Apple device
    /// encodes AV1 in hardware), AVAssetWriter for the rest.
    private func encode(
        asset: AVAsset,
        to outputURL: URL,
        settings: OptimizationSettings,
        resolution: CGSize,
        frameRate: Float,
        bitrate: Int,
        preserveHDR: Bool,
        progressCallback: (@Sendable (Double) -> Void)?
    ) async throws {
        if settings.videoCodec == .av1 {
            // AV1 video is a Miller Suite feature; every AV1 encode goes through here.
            try await SamiSuite.requireEntitled(.av1Video)
            // Straight from the asset: exporting it first only to read it back
            // would be a full extra encode.
            let options = AV1EncodeOptions(
                resize: .fit(PixelSize(width: Int(resolution.width), height: Int(resolution.height))),
                frameRate: frameRate > 0 ? Double(frameRate) : nil,
                bitrate: bitrate)
            let progress = ProgressHandle(sink: progressCallback.map { report in
                ObservingProgressSink { update in
                    if let fraction = update.fraction { report(fraction) }
                }
            })
            try await AV1Encoder().encode(
                asset: asset, to: outputURL, options: options, progress: progress)
        } else {
            try await transcodeVideo(
                asset: asset,
                to: outputURL,
                codec: settings.videoCodec,
                resolution: resolution,
                frameRate: frameRate,
                bitrate: bitrate,
                preserveHDR: preserveHDR,
                sourceInfo: try await getVideoInfo(from: asset),
                progressCallback: progressCallback
            )
        }
    }

    // MARK: - Visually Lossless

    /// The most a visually lossless encode may spend: what the source itself
    /// spends per pixel and per frame, at the output's size and rate.
    private nonisolated func visuallyLosslessCeiling(
        info: VideoInfo, targetResolution: CGSize, targetFrameRate: Float,
        fallback: Int, codec: VideoCodec
    ) -> Int {
        guard info.bitrate > 0, info.resolution.width > 0, info.resolution.height > 0 else {
            return max(fallback * 2, 1_000_000)
        }
        let pixels = Double(targetResolution.width * targetResolution.height)
            / Double(info.resolution.width * info.resolution.height)
        let rate = info.frameRate > 0 && targetFrameRate > 0
            ? min(1, Double(targetFrameRate) / Double(info.frameRate)) : 1
        return max(Int(Double(info.bitrate) * min(pixels, 1) * max(rate, 0.6)), 500_000)
    }

    /// Maps a search value in `0...1` onto a bitrate, logarithmically: from
    /// 5% of the ceiling up to all of it. Bits matter in ratios, not steps.
    static func bitrate(for value: Double, ceiling: Int) -> Int {
        let floor = max(Double(ceiling) * 0.05, 300_000)
        guard Double(ceiling) > floor else { return ceiling }
        let clamped = min(max(value, 0), 1)
        return Int(floor * pow(Double(ceiling) / floor, clamped))
    }

    /// A copy of the source at `outputURL`, for when nothing smaller looked the
    /// same. A clone on the same volume, so it costs no space.
    private func unchangedCopy(of asset: AVAsset, at outputURL: URL) throws -> URL {
        guard let source = (asset as? AVURLAsset)?.url else {
            throw VideoOptimizerError.notVisuallyLossless
        }
        try? FileManager.default.removeItem(at: outputURL)
        try FileManager.default.copyItem(at: source, to: outputURL)
        return outputURL
    }

    /// Optimize a video file directly
    func optimizeVideo(
        at url: URL,
        settings: OptimizationSettings,
        outputDirectory: URL,
        progressCallback: (@Sendable (Double) -> Void)? = nil,
        containerExtension: String? = nil
    ) async throws -> URL {
        let asset = AVURLAsset(url: url)
        return try await optimizeVideo(
            asset: asset,
            settings: settings,
            outputDirectory: outputDirectory,
            progressCallback: progressCallback,
            containerExtension: containerExtension
        )
    }

    // MARK: - Video Information

    struct VideoInfo {
        let resolution: CGSize
        let duration: CMTime
        let frameRate: Float
        let isHDR: Bool
        let hasAudio: Bool
        let bitrate: Int
        let transform: CGAffineTransform
    }

    /// Get information about a video asset
    func getVideoInfo(from asset: AVAsset) async throws -> VideoInfo {
        let tracks = try await asset.loadTracks(withMediaType: .video)

        guard let videoTrack = tracks.first else {
            throw VideoOptimizerError.noVideoTrack
        }

        let naturalSize = try await videoTrack.load(.naturalSize)
        let transform = try await videoTrack.load(.preferredTransform)
        let duration = try await asset.load(.duration)
        let nominalFrameRate = try await videoTrack.load(.nominalFrameRate)
        let estimatedDataRate = try await videoTrack.load(.estimatedDataRate)

        // Apply transform to get actual dimensions
        let transformedSize = naturalSize.applying(transform)
        let resolution = CGSize(
            width: abs(transformedSize.width),
            height: abs(transformedSize.height)
        )

        // Check for HDR
        let isHDR = try await checkForHDR(videoTrack: videoTrack)

        // Check for audio
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let hasAudio = !audioTracks.isEmpty

        return VideoInfo(
            resolution: resolution,
            duration: duration,
            frameRate: nominalFrameRate,
            isHDR: isHDR,
            hasAudio: hasAudio,
            bitrate: Int(estimatedDataRate),
            transform: transform
        )
    }

    /// Check if video track contains HDR content
    private func checkForHDR(videoTrack: AVAssetTrack) async throws -> Bool {
        let formatDescriptions = try await videoTrack.load(.formatDescriptions)

        for formatDescription in formatDescriptions {
            let desc = formatDescription as CMFormatDescription

            if let extensions = CMFormatDescriptionGetExtensions(desc) as? [String: Any] {
                if extensions["DolbyVisionMetadata"] != nil {
                    return true
                }

                if let transferFunction = extensions["TransferFunction"] as? String {
                    if transferFunction.contains("2084") || transferFunction.contains("PQ") ||
                       transferFunction.contains("HLG") || transferFunction.contains("2100") {
                        return true
                    }
                }

                if let colorPrimaries = extensions["ColorPrimaries"] as? String {
                    if colorPrimaries.contains("2020") {
                        return true
                    }
                }
            }
        }

        return false
    }

    // MARK: - Transcoding with AVAssetWriter

    /// Transcode video using AVAssetReader + AVAssetWriter for full control
    private func transcodeVideo(
        asset: AVAsset,
        to outputURL: URL,
        codec: VideoCodec,
        resolution: CGSize,
        frameRate: Float,
        bitrate: Int,
        preserveHDR: Bool,
        sourceInfo: VideoInfo,
        progressCallback: (@Sendable (Double) -> Void)?
    ) async throws {
        // Remove existing file
        try? FileManager.default.removeItem(at: outputURL)

        // Set up reader
        let reader = try AVAssetReader(asset: asset)

        // Video track setup
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let videoTrack = videoTracks.first else {
            throw VideoOptimizerError.noVideoTrack
        }

        // Reader output settings - decompress to raw pixels
        let readerVideoSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ]

        let videoReaderOutput = AVAssetReaderTrackOutput(
            track: videoTrack,
            outputSettings: readerVideoSettings
        )
        videoReaderOutput.alwaysCopiesSampleData = false

        guard reader.canAdd(videoReaderOutput) else {
            throw VideoOptimizerError.readerConfigurationFailed
        }
        reader.add(videoReaderOutput)

        // Audio track setup (if present)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        var audioReaderOutput: AVAssetReaderTrackOutput?

        if let audioTrack = audioTracks.first {
            let readerAudioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsNonInterleaved: false
            ]

            let audioOutput = AVAssetReaderTrackOutput(
                track: audioTrack,
                outputSettings: readerAudioSettings
            )
            audioOutput.alwaysCopiesSampleData = false

            if reader.canAdd(audioOutput) {
                reader.add(audioOutput)
                audioReaderOutput = audioOutput
            }
        }

        // Set up writer
        let fileType: AVFileType
        switch outputURL.pathExtension.lowercased() {
        case "mp4": fileType = .mp4
        case "m4v": fileType = .m4v
        default: fileType = .mov
        }
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: fileType)
        // The recording's own metadata goes with it: when and where it was
        // shot. Without it, a folder video re-encoded in place was dated by
        // the day it was compressed.
        writer.metadata = (try? await asset.load(.metadata)) ?? []

        // Video writer input settings
        let codecType: AVVideoCodecType = codec == .h264 ? .h264 : .hevc
        let naturalSize = try await videoTrack.load(.naturalSize)

        // Determine actual render size accounting for transform
        let renderWidth: Int
        let renderHeight: Int

        // Check if the video is rotated 90/270 degrees
        let isRotated = abs(sourceInfo.transform.b) == 1.0 && abs(sourceInfo.transform.c) == 1.0
        if isRotated {
            // For rotated videos, we need the dimensions in their natural (pre-transform) orientation
            // but scale based on the displayed resolution
            let scaleX = resolution.width / sourceInfo.resolution.width
            let scaleY = resolution.height / sourceInfo.resolution.height
            let scale = min(scaleX, scaleY, 1.0)
            renderWidth = Int(round(naturalSize.width * scale))
            renderHeight = Int(round(naturalSize.height * scale))
        } else {
            renderWidth = Int(round(resolution.width))
            renderHeight = Int(round(resolution.height))
        }

        // Ensure dimensions are even (required for video encoding)
        let evenWidth = renderWidth % 2 == 0 ? renderWidth : renderWidth - 1
        let evenHeight = renderHeight % 2 == 0 ? renderHeight : renderHeight - 1

        var compressionProps: [String: Any] = [
            AVVideoAverageBitRateKey: bitrate,
            AVVideoExpectedSourceFrameRateKey: frameRate
        ]

        // Set profile level based on codec
        if codec == .h264 {
            compressionProps[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        } else {
            // HEVC profile - use Main10 for HDR, Main for SDR
            compressionProps[AVVideoProfileLevelKey] = preserveHDR
                ? kVTProfileLevel_HEVC_Main10_AutoLevel as String
                : kVTProfileLevel_HEVC_Main_AutoLevel as String
        }

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: codecType,
            AVVideoWidthKey: evenWidth,
            AVVideoHeightKey: evenHeight,
            AVVideoCompressionPropertiesKey: compressionProps
        ]

        let videoWriterInput = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: videoSettings
        )
        videoWriterInput.expectsMediaDataInRealTime = false

        // Apply transform to maintain orientation
        videoWriterInput.transform = sourceInfo.transform

        guard writer.canAdd(videoWriterInput) else {
            throw VideoOptimizerError.writerConfigurationFailed
        }
        writer.add(videoWriterInput)

        // Audio writer input (if audio present)
        var audioWriterInput: AVAssetWriterInput?
        if audioReaderOutput != nil {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: 2,
                AVSampleRateKey: 44100,
                AVEncoderBitRateKey: 128_000
            ]

            let audioInput = AVAssetWriterInput(
                mediaType: .audio,
                outputSettings: audioSettings
            )
            audioInput.expectsMediaDataInRealTime = false

            if writer.canAdd(audioInput) {
                writer.add(audioInput)
                audioWriterInput = audioInput
            }
        }

        // Frame rate control via video composition
        let needsFrameRateChange = frameRate < sourceInfo.frameRate

        if needsFrameRateChange {
            // We handle frame rate reduction by dropping frames during sample processing
            // The writer's compression properties already specify the expected frame rate
        }

        // Start reading and writing
        guard reader.startReading() else {
            throw reader.error ?? VideoOptimizerError.readerConfigurationFailed
        }

        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        let totalDuration = CMTimeGetSeconds(sourceInfo.duration)
        let sourceFrameRate = sourceInfo.frameRate
        let targetFrameRate = frameRate

        // Wrap non-Sendable AV types for use in @Sendable closures
        // These are safe because each is only used on its dedicated serial queue
        nonisolated(unsafe) let videoInput = videoWriterInput
        nonisolated(unsafe) let videoOutput = videoReaderOutput
        nonisolated(unsafe) let assetReader = reader
        nonisolated(unsafe) let assetWriter = writer
        nonisolated(unsafe) let audioOutput = audioReaderOutput
        nonisolated(unsafe) let audioInput = audioWriterInput

        // Process video samples
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let dispatchGroup = DispatchGroup()

            // Video processing
            dispatchGroup.enter()
            let videoQueue = DispatchQueue(label: "com.sami.videoWriter.video")

            var frameIndex: Int = 0
            let frameSkipRatio = needsFrameRateChange ? Double(sourceFrameRate) / Double(targetFrameRate) : 1.0

            videoInput.requestMediaDataWhenReady(on: videoQueue) {
                while videoInput.isReadyForMoreMediaData {
                    guard assetReader.status == .reading else {
                        videoInput.markAsFinished()
                        dispatchGroup.leave()
                        return
                    }

                    guard let sampleBuffer = videoOutput.copyNextSampleBuffer() else {
                        videoInput.markAsFinished()
                        dispatchGroup.leave()
                        return
                    }

                    // Frame rate reduction: skip frames that don't align with target rate
                    if needsFrameRateChange {
                        let expectedFrame = Int(Double(frameIndex) / frameSkipRatio)
                        let nextExpectedFrame = Int(Double(frameIndex + 1) / frameSkipRatio)
                        frameIndex += 1

                        if expectedFrame == nextExpectedFrame {
                            // Skip this frame (duplicate at target rate)
                            continue
                        }
                    } else {
                        frameIndex += 1
                    }

                    videoInput.append(sampleBuffer)

                    // Report progress
                    let presentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                    let currentTime = CMTimeGetSeconds(presentationTime)
                    if totalDuration > 0 {
                        let videoProgress = min(currentTime / totalDuration, 1.0)
                        // Video is ~80% of work, audio is ~20%
                        progressCallback?(videoProgress * 0.8)
                    }
                }
            }

            // Audio processing
            if let audioOut = audioOutput, let audioIn = audioInput {
                dispatchGroup.enter()
                let audioQueue = DispatchQueue(label: "com.sami.videoWriter.audio")

                // Capture for @Sendable closure (AVFoundation types are thread-safe despite not being Sendable)
                nonisolated(unsafe) let capturedAudioIn = audioIn
                nonisolated(unsafe) let capturedAudioOut = audioOut

                capturedAudioIn.requestMediaDataWhenReady(on: audioQueue) {
                    while capturedAudioIn.isReadyForMoreMediaData {
                        guard assetReader.status == .reading else {
                            capturedAudioIn.markAsFinished()
                            dispatchGroup.leave()
                            return
                        }

                        guard let sampleBuffer = capturedAudioOut.copyNextSampleBuffer() else {
                            capturedAudioIn.markAsFinished()
                            dispatchGroup.leave()
                            return
                        }

                        capturedAudioIn.append(sampleBuffer)
                    }
                }
            }

            // Wait for completion
            dispatchGroup.notify(queue: .global()) {
                // A reader that fails partway just stops handing out samples,
                // and the writer would finish a cut-off file without complaint.
                guard assetReader.status != .failed, assetReader.status != .cancelled else {
                    assetWriter.cancelWriting()
                    continuation.resume(throwing: assetReader.error ?? VideoOptimizerError.exportFailed)
                    return
                }
                progressCallback?(0.95)

                assetWriter.finishWriting {
                    if assetWriter.status == .completed {
                        continuation.resume()
                    } else {
                        continuation.resume(throwing: assetWriter.error ?? VideoOptimizerError.exportFailed)
                    }
                }
            }
        }

        progressCallback?(1.0)

        // Verify output
        guard FileManager.default.fileExists(atPath: outputURL.path) else {
            throw VideoOptimizerError.exportFailed
        }
    }

    // MARK: - Helper Methods

    /// Calculate target resolution based on source and max setting
    nonisolated func calculateTargetResolution(
        source: CGSize,
        maxResolution: VideoResolution
    ) -> CGSize {
        let maxWidth = CGFloat(maxResolution.width)
        let maxHeight = CGFloat(maxResolution.height)

        // If source is smaller than max, keep original
        if source.width <= maxWidth && source.height <= maxHeight {
            return source
        }

        // Calculate scale to fit within max dimensions
        let scaleX = maxWidth / source.width
        let scaleY = maxHeight / source.height
        let scale = min(scaleX, scaleY)

        return CGSize(
            width: round(source.width * scale),
            height: round(source.height * scale)
        )
    }

    /// Calculate target frame rate based on source and max setting
    private nonisolated func calculateTargetFrameRate(
        source: Float,
        maxFrameRate: MaxFrameRate
    ) -> Float {
        guard let maxFps = maxFrameRate.value else {
            return source // unlimited
        }
        return min(source, maxFps)
    }

    /// Calculate target bitrate with codec/resolution/quality considerations
    private nonisolated func calculateTargetBitrate(
        sourceResolution: CGSize,
        targetResolution: CGSize,
        sourceFrameRate: Float,
        targetFrameRate: Float,
        sourceBitrate: Int,
        maxResolution: VideoResolution,
        quality: Double?,
        codec: VideoCodec
    ) -> Int {
        // Start with auto bitrate for target resolution
        var baseBitrate = maxResolution.autoBitrate

        // If source is smaller than max resolution, scale bitrate proportionally
        let targetPixels = targetResolution.width * targetResolution.height
        let maxPixels = CGFloat(maxResolution.width * maxResolution.height)

        if targetPixels < maxPixels {
            baseBitrate = Int(Double(baseBitrate) * Double(targetPixels) / Double(maxPixels))
        }

        // Adjust for frame rate reduction
        if targetFrameRate < sourceFrameRate {
            let frameRateRatio = Double(targetFrameRate) / Double(sourceFrameRate)
            // Frame rate reduction doesn't linearly reduce bitrate - less movement per frame
            baseBitrate = Int(Double(baseBitrate) * max(0.6, frameRateRatio))
        }

        // H.264 needs ~40% more bitrate than HEVC for equivalent quality, and
        // AV1 roughly 30% less.
        switch codec {
        case .h264: baseBitrate = Int(Double(baseBitrate) * 1.4)
        case .av1: baseBitrate = Int(Double(baseBitrate) * 0.7)
        case .hevc: break
        }

        // Apply manual quality factor if not auto
        if let quality = quality {
            baseBitrate = Int(Double(baseBitrate) * quality)
        }

        // Don't exceed source bitrate (no point in upscaling bitrate)
        if sourceBitrate > 0 {
            baseBitrate = min(baseBitrate, sourceBitrate)
        }

        // Ensure minimum viable bitrate
        return max(baseBitrate, 500_000)
    }

    // MARK: - Estimation

    /// Estimate the size of an optimized video
    nonisolated func estimateOptimizedSize(
        originalSize: Int64,
        sourceResolution: CGSize,
        duration: TimeInterval,
        sourceFrameRate: Float,
        settings: OptimizationSettings
    ) -> Int64 {
        let targetResolution = calculateTargetResolution(
            source: sourceResolution,
            maxResolution: settings.maxVideoResolution
        )

        let targetFrameRate = calculateTargetFrameRate(
            source: sourceFrameRate,
            maxFrameRate: settings.maxFrameRate
        )

        let sourceBitrate = duration > 0 ? Int(Double(originalSize * 8) / duration) : 0

        let targetBitrate = calculateTargetBitrate(
            sourceResolution: sourceResolution,
            targetResolution: targetResolution,
            sourceFrameRate: sourceFrameRate,
            targetFrameRate: targetFrameRate,
            sourceBitrate: sourceBitrate,
            maxResolution: settings.maxVideoResolution,
            quality: settings.autoVideoQuality ? nil : settings.videoQuality,
            codec: settings.videoCodec
        )

        // Estimate: bitrate * duration / 8 (bits to bytes) + audio overhead
        let videoBytesEstimate = Int64(Double(targetBitrate) * duration / 8.0)
        let audioOverhead: Int64 = Int64(128_000 / 8 * Int(duration)) // 128kbps AAC
        let containerOverhead: Int64 = 1024 * 10 // ~10KB

        return videoBytesEstimate + audioOverhead + containerOverhead
    }

    /// Legacy estimation interface for backwards compatibility
    nonisolated func estimateOptimizedSize(
        originalSize: Int64,
        sourceResolution: CGSize,
        settings: OptimizationSettings
    ) -> Int64 {
        // Rough estimate when duration/framerate unknown
        let targetResolution = calculateTargetResolution(
            source: sourceResolution,
            maxResolution: settings.maxVideoResolution
        )

        let sourcePixels = sourceResolution.width * sourceResolution.height
        let targetPixels = targetResolution.width * targetResolution.height
        let resolutionRatio = sourcePixels > 0 ? targetPixels / sourcePixels : 1.0

        // HEVC is ~40-50% more efficient than H.264
        let codecEfficiency: Double
        switch settings.videoCodec {
        case .h264: codecEfficiency = 0.85
        case .hevc: codecEfficiency = 0.6
        case .av1: codecEfficiency = 0.45
        }

        let qualityFactor = settings.autoVideoQuality ? 1.0 : settings.videoQuality

        // Frame rate factor
        let frameRateFactor: Double
        if let maxFps = settings.maxFrameRate.value {
            // Assume source is 30fps if unknown
            frameRateFactor = max(0.6, Double(min(maxFps, 30.0)) / 30.0)
        } else {
            frameRateFactor = 1.0
        }

        let estimatedRatio = Double(resolutionRatio) * codecEfficiency * qualityFactor * frameRateFactor

        return Int64(Double(originalSize) * max(0.1, min(1.0, estimatedRatio)))
    }
}

// MARK: - Errors

enum VideoOptimizerError: LocalizedError {
    case noVideoTrack
    case exportSessionCreationFailed
    case exportFailed
    case exportCancelled
    case unsupportedFormat
    case readerConfigurationFailed
    case writerConfigurationFailed
    case encodingFailed(String)
    case notVisuallyLossless

    var errorDescription: String? {
        switch self {
        case .noVideoTrack:
            return String(localized: "Video asset does not contain a video track")
        case .exportSessionCreationFailed:
            return String(localized: "Failed to create video export session")
        case .exportFailed:
            return String(localized: "Video export failed")
        case .exportCancelled:
            return String(localized: "Video export was cancelled")
        case .unsupportedFormat:
            return String(localized: "Video format is not supported")
        case .readerConfigurationFailed:
            return String(localized: "Failed to configure video reader")
        case .writerConfigurationFailed:
            return String(localized: "Failed to configure video writer")
        case .encodingFailed(let details):
            return String(localized: "Video encoding failed: \(details)")
        case .notVisuallyLossless:
            return String(localized: "No smaller version of this video looked the same, so the original was kept.")
        }
    }
}
