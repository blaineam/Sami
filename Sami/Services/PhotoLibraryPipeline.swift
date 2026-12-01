import Foundation
import Photos
import AVFoundation
import UniformTypeIdentifiers

/// One library asset through compression, backup and replacement, in the
/// order that keeps the original safe at every step:
///
/// 1. **Compress** into temporary files. Nothing in the library or on the
///    backup destination is touched, and a result that is not smaller ends
///    the asset here.
/// 2. **Back up and verify** the originals, when the task backs up. If the
///    destination cannot be reached or a checksum does not match, this throws
///    and the original is left exactly as it was.
/// 3. **Add the compressed copy** in one change, with the original's date,
///    place, favourite and hidden state, in the same albums.
/// 4. **Queue the original** in the Deletion Queue and record which copy
///    replaced it. Deleting it is a separate, later step.
///
/// A task that backs up never gets past step 2 without a verified backup —
/// there is no "carry on without one".
struct PhotoLibraryPipeline {
    let settings: OptimizationSettings
    let livePhotoHandling: LivePhotoHandling
    /// Nil when the task does not back up.
    let archive: PhotoArchive?
    let photosService: PhotosService
    let imageOptimizer: ImageOptimizer
    let videoOptimizer: VideoOptimizer
    let store: OptimizedAssetStore
    /// False in an iPhone background run, where video encoding is cut off as
    /// soon as it starts. Those items wait for a run with Sami open.
    let allowsVideoEncoding: Bool

    typealias Progress = @MainActor @Sendable (ProcessingPhase, Double) -> Void

    struct Outcome {
        let result: OptimizationResult
        /// The original now waiting in the Deletion Queue, when it was replaced.
        let queuedOriginal: String?
        /// Its originals are on the backup destination and were verified.
        let backupVerified: Bool
    }

    enum PipelineError: LocalizedError {
        /// Left for a run with Sami open. Not a failure, and not recorded.
        case deferredToForeground
        case stillOnlyNeedsBackup

        var errorDescription: String? {
            switch self {
            case .deferredToForeground:
                return String(localized: "Videos and Live Photos are compressed while Sami is open.")
            case .stillOnlyNeedsBackup:
                return String(localized: "Keeping only the still of a Live Photo needs a backup destination, so the Live Photo was left alone.")
            }
        }
    }

    func process(_ asset: MediaAsset, progress: @escaping Progress) async throws -> Outcome {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("SamiPipeline-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        // 1. Compress.
        progress(.loading, 0.05)
        let compressed: Compressed?
        if asset.isLivePhoto {
            compressed = try await compressLivePhoto(asset, work: work, progress: progress)
        } else if asset.isVideo {
            compressed = try await compressVideo(asset, work: work, progress: progress)
        } else if asset.isImage {
            compressed = try await compressStill(asset, work: work, progress: progress)
        } else {
            throw NSError(domain: "Sami", code: -1, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "Unsupported asset type")
            ])
        }

        guard let compressed, compressed.size < asset.fileSize else {
            // Not smaller, or nothing to do. Recorded so the next run skips it.
            try await store.recordOptimization(
                assetIdentifier: asset.id, originalSize: asset.fileSize,
                optimizedSize: asset.fileSize, compressionType: asset.resourceType)
            return Outcome(
                result: OptimizationResult(
                    assetIdentifier: asset.id, fileName: asset.fileName,
                    resourceType: asset.resourceType, originalSize: asset.fileSize,
                    optimizedSize: asset.fileSize, backupPath: nil),
                queuedOriginal: nil, backupVerified: false)
        }

        // 2. Back up and verify. Throws — and stops here — on any failure.
        var archived: ArchivedAsset?
        if let archive {
            progress(.verifying, 0.75)
            archived = try await archive.archive(asset.phAsset) { status in
                switch status {
                case .pending, .uploading: Task { @MainActor in progress(.verifying, 0.8) }
                default: break
                }
            }
        }

        // 3 + 4. Add the copy in the original's albums, queue the original.
        progress(.saving, 0.9)
        let replacementID = try await photosService.replace(
            asset.phAsset, with: compressed.resources)

        try await store.recordOptimization(
            assetIdentifier: asset.id,
            originalSize: asset.fileSize,
            optimizedSize: compressed.size,
            compressionType: asset.resourceType,
            backupPath: archived?.manifestURL.path,
            replacementIdentifier: replacementID,
            backupVerified: archived != nil
        )

        if let archive, let archived {
            _ = await archive.recordReplacement(
                ArchiveManifest.Replacement(
                    localIdentifier: replacementID,
                    cloudIdentifier: CloudIdentifiers.cloudIdentifier(for: replacementID),
                    replacedAt: Date(),
                    size: compressed.size,
                    kind: compressed.kind),
                in: archived)
        }

        return Outcome(
            result: OptimizationResult(
                assetIdentifier: asset.id, fileName: asset.fileName,
                resourceType: asset.resourceType, originalSize: asset.fileSize,
                optimizedSize: compressed.size, backupPath: archived?.manifestURL.path),
            queuedOriginal: asset.id,
            backupVerified: archived != nil)
    }

    // MARK: - Compressing

    /// Files ready to become the replacement, and what they add up to.
    private struct Compressed {
        var resources: [PhotosService.NewResource]
        var size: Int64
        var kind: ArchiveManifest.Kind
    }

    private func compressStill(
        _ asset: MediaAsset, work: URL, progress: @escaping Progress
    ) async throws -> Compressed? {
        let (data, _) = try await photosService.requestImageData(for: asset.phAsset)
        progress(.compressing, 0.3)
        // Coerced, because this replaces an asset in the photo library
        // rather than writing a file: see `forPhotosLibrary`.
        let output = try await imageOptimizer.optimize(
            data: data, sourceType: asset.resourceType, settings: settings.forPhotosLibrary)
        let url = work.appendingPathComponent(
            Self.stem(of: asset) + "." + output.fileExtension)
        try output.data.write(to: url)
        return Compressed(
            resources: [.init(type: .photo, url: url, originalFilename: url.lastPathComponent)],
            size: Int64(output.data.count), kind: .photo)
    }

    private func compressVideo(
        _ asset: MediaAsset, work: URL, progress: @escaping Progress
    ) async throws -> Compressed? {
        guard allowsVideoEncoding else { throw PipelineError.deferredToForeground }
        // The current version — an edited video's edits are part of what is
        // kept — and an AVAsset rather than a URL, because an edited video has
        // no single file to point at.
        guard let source = try await photosService.requestAVAsset(for: asset.phAsset) else {
            throw PhotosServiceError.noVideoURL
        }
        // With a verified backup the original survives whatever the copy
        // leaves out. Without one, the copy is all that remains.
        if archive == nil {
            try await VideoReplacementCheck.requireEncodable(source, codec: settings.videoCodec)
        }
        progress(.encoding, 0.2)
        let reporter: @Sendable (Double) -> Void = { fraction in
            Task { @MainActor in progress(.encoding, 0.2 + fraction * 0.5) }
        }
        let encoded = try await videoOptimizer.optimizeVideo(
            asset: source, settings: settings, outputDirectory: work,
            progressCallback: reporter)
        let size = Self.fileSize(encoded)
        // A result that isn't smaller is discarded, so there is nothing to check.
        if archive == nil, size < asset.fileSize {
            try await VideoReplacementCheck.verify(encoded, replaces: source)
        }
        let named = work.appendingPathComponent(
            Self.stem(of: asset) + "." + encoded.pathExtension)
        try FileManager.default.moveItem(at: encoded, to: named)
        return Compressed(
            resources: [.init(type: .video, url: named, originalFilename: named.lastPathComponent)],
            size: size, kind: .video)
    }

    private func compressLivePhoto(
        _ asset: MediaAsset, work: URL, progress: @escaping Progress
    ) async throws -> Compressed? {
        switch livePhotoHandling {
        case .skip:
            return nil
        case .stillOnly where archive == nil:
            throw PipelineError.stillOnlyNeedsBackup
        case .keepLive where !allowsVideoEncoding:
            throw PipelineError.deferredToForeground
        default:
            break
        }

        // An edited Live Photo's edits live in rendered files that are not
        // guaranteed to carry the pairing identifiers. Compressing the
        // unedited halves would quietly undo the edit, so it is left alone.
        let resources = PHAssetResource.assetResources(for: asset.phAsset)
        if resources.contains(where: { $0.type == .adjustmentData || $0.type == .fullSizePhoto }) {
            return nil
        }

        let pair = try await LivePhotoService.exportComponents(
            of: asset.phAsset, into: work.appendingPathComponent("original", isDirectory: true))
        progress(.compressing, 0.25)

        let stillData = try Data(contentsOf: pair.still)
        let stillType = MediaResourceType.from(
            uniformTypeIdentifier: UTType(filenameExtension: pair.still.pathExtension)?.identifier ?? "")
        let stillOutput = try await imageOptimizer.optimize(
            data: stillData,
            sourceType: stillType == .unknown ? .heif : stillType,
            settings: settings.forPhotosLibrary)
        let stillURL = work.appendingPathComponent("still." + stillOutput.fileExtension)
        // A still that did not get smaller keeps its original bytes.
        if stillOutput.data.count < stillData.count {
            try stillOutput.data.write(to: stillURL)
        } else {
            try FileManager.default.copyItem(at: pair.still, to: stillURL)
        }

        if livePhotoHandling == .stillOnly {
            let named = work.appendingPathComponent(
                Self.stem(of: asset) + "." + stillURL.pathExtension)
            try FileManager.default.moveItem(at: stillURL, to: named)
            return Compressed(
                resources: [.init(type: .photo, url: named, originalFilename: named.lastPathComponent)],
                size: Self.fileSize(named), kind: .photo)
        }

        // A Live Photo's video has to stay QuickTime HEVC or H.264.
        var videoSettings = settings
        if videoSettings.videoCodec == .av1 { videoSettings.videoCodec = .hevc }
        progress(.encoding, 0.35)
        let reporter: @Sendable (Double) -> Void = { fraction in
            Task { @MainActor in progress(.encoding, 0.35 + fraction * 0.3) }
        }
        let encodedVideo = try await videoOptimizer.optimizeVideo(
            at: pair.video, settings: videoSettings,
            outputDirectory: work, progressCallback: reporter)
        let videoURL = Self.fileSize(encodedVideo) < Self.fileSize(pair.video)
            ? encodedVideo : pair.video

        // Re-pair with the original identifier and still moment, then ask the
        // system whether it is really a Live Photo before it goes anywhere
        // near the library.
        let stillTime = await LivePhotoService.stillImageTime(of: pair.video) ?? .zero
        let repaired = try await LivePhotoService.makePair(
            still: stillURL, video: videoURL,
            into: work.appendingPathComponent("paired", isDirectory: true),
            identifier: pair.identifier, stillImageTime: stillTime)
        guard await LivePhotoService.isValidPair(repaired) else {
            throw LivePhotoService.Failure.notAPair
        }

        let stem = Self.stem(of: asset)
        return Compressed(
            resources: [
                .init(type: .photo, url: repaired.still,
                      originalFilename: stem + "." + repaired.still.pathExtension),
                .init(type: .pairedVideo, url: repaired.video,
                      originalFilename: stem + "." + repaired.video.pathExtension),
            ],
            size: Self.fileSize(repaired.still) + Self.fileSize(repaired.video),
            kind: .livePhoto)
    }

    // MARK: - Helpers

    /// The original's name without its extension, so the copy keeps it.
    private static func stem(of asset: MediaAsset) -> String {
        PhotoArchive.sanitize((asset.fileName as NSString).deletingPathExtension)
    }

    private static func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
}
