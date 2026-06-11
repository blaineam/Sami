//
//  CoreLogicTests.swift
//  SamiTests
//
//  Hermetic tests for pure app logic: media filter matching, UTI → resource
//  type mapping, per-task optimization config mapping, TaskDefinition
//  backwards-compatible decoding, and optimization result math.
//  No Photos library access, no encoders, no UserDefaults, no Keychain.
//

import Foundation
import Photos
import Testing
@testable import Sami

// MARK: - PHAsset stub

/// PHAsset is never fetched in these tests — MediaTypeFilter only reads
/// `mediaType` and `duration` through MediaAsset, so a local subclass with
/// overridden accessors is enough to drive the filter hermetically.
private nonisolated final class StubPHAsset: PHAsset, @unchecked Sendable {
    private let stubMediaType: PHAssetMediaType
    private let stubDuration: TimeInterval

    init(mediaType: PHAssetMediaType, duration: TimeInterval = 0) {
        self.stubMediaType = mediaType
        self.stubDuration = duration
        super.init()
    }

    override var mediaType: PHAssetMediaType { stubMediaType }
    override var duration: TimeInterval { stubDuration }
}

@MainActor
@Suite("Core logic")
struct CoreLogicTests {

    private func makeAsset(
        mediaType: PHAssetMediaType = .image,
        resourceType: MediaResourceType = .jpeg,
        fileSize: Int64 = 10 * 1024 * 1024,
        duration: TimeInterval = 0,
        creationDate: Date? = Date(timeIntervalSinceNow: -90 * 86_400),
        isFavorite: Bool = false,
        isInAlbum: Bool = false,
        isLivePhoto: Bool = false
    ) -> MediaAsset {
        MediaAsset(
            id: UUID().uuidString,
            phAsset: StubPHAsset(mediaType: mediaType, duration: duration),
            resourceType: resourceType,
            fileSize: fileSize,
            fileName: "test-asset",
            creationDate: creationDate,
            isFavorite: isFavorite,
            isInAlbum: isInAlbum,
            isLivePhoto: isLivePhoto
        )
    }

    // MARK: - MediaTypeFilter.matches

    @Test func mediaTypeFilterMatching() {
        var filter = MediaTypeFilter()
        filter.olderThan = .oneMonth

        // Baseline: a 90-day-old, 10 MB, unfavorited JPEG passes the defaults.
        #expect(filter.matches(makeAsset()))

        // Media type gates.
        var noPhotos = filter
        noPhotos.includePhotos = false
        #expect(!noPhotos.matches(makeAsset()))
        var noVideos = filter
        noVideos.includeVideos = false
        #expect(!noVideos.matches(makeAsset(mediaType: .video, resourceType: .video)))

        // Photo sub-type gates (HEIF is excluded by default — already optimized).
        #expect(!filter.matches(makeAsset(resourceType: .heif)))
        var noRAW = filter
        noRAW.includeRAW = false
        #expect(!noRAW.matches(makeAsset(resourceType: .raw)))
        var noPNG = filter
        noPNG.includePNG = false
        #expect(!noPNG.matches(makeAsset(resourceType: .png)))
        var noGIF = filter
        noGIF.includeGIF = false
        #expect(!noGIF.matches(makeAsset(resourceType: .gif)))

        // File size bounds (default minimum is 5 MB).
        #expect(!filter.matches(makeAsset(fileSize: 1024)))
        var capped = filter
        capped.maxFileSize = 8 * 1024 * 1024
        #expect(!capped.matches(makeAsset(fileSize: 10 * 1024 * 1024)))
        #expect(capped.matches(makeAsset(fileSize: 6 * 1024 * 1024)))

        // Video duration bounds.
        var durations = filter
        durations.minVideoDuration = 10
        durations.maxVideoDuration = 60
        #expect(!durations.matches(makeAsset(mediaType: .video, resourceType: .video, duration: 5)))
        #expect(!durations.matches(makeAsset(mediaType: .video, resourceType: .video, duration: 120)))
        #expect(durations.matches(makeAsset(mediaType: .video, resourceType: .video, duration: 30)))

        // Date window: newer than the cutoff fails; nil creation date skips the check.
        #expect(!filter.matches(makeAsset(creationDate: Date(timeIntervalSinceNow: -86_400))))
        #expect(filter.matches(makeAsset(creationDate: nil)))
        var bounded = filter
        bounded.newerThan = Date(timeIntervalSinceNow: -180 * 86_400)
        #expect(bounded.matches(makeAsset()))
        #expect(!bounded.matches(makeAsset(creationDate: Date(timeIntervalSinceNow: -365 * 86_400))))
        var immediate = filter
        immediate.olderThan = .immediately
        #expect(immediate.matches(makeAsset(creationDate: Date())))

        // Favorites (default excludes favorited assets).
        #expect(!filter.matches(makeAsset(isFavorite: true)))
        #expect(filter.excludeFavorites)
        var favoritesOnly = filter
        favoritesOnly.favoriteFilter = .favoritedOnly
        #expect(!favoritesOnly.matches(makeAsset()))
        #expect(favoritesOnly.matches(makeAsset(isFavorite: true)))
        #expect(!favoritesOnly.excludeFavorites)

        // Album membership.
        var inAlbum = filter
        inAlbum.albumMembershipFilter = .inAlbumOnly
        #expect(!inAlbum.matches(makeAsset()))
        #expect(inAlbum.matches(makeAsset(isInAlbum: true)))
        var notInAlbum = filter
        notInAlbum.albumMembershipFilter = .notInAlbumOnly
        #expect(!notInAlbum.matches(makeAsset(isInAlbum: true)))

        // Live Photos are excluded by default.
        #expect(!filter.matches(makeAsset(isLivePhoto: true)))
        var liveOK = filter
        liveOK.excludeLivePhotos = false
        #expect(liveOK.matches(makeAsset(isLivePhoto: true)))
    }

    // MARK: - MediaResourceType.from(uniformTypeIdentifier:)

    @Test func mediaResourceTypeFromUTI() {
        // UTType-conformance path.
        #expect(MediaResourceType.from(uniformTypeIdentifier: "public.jpeg") == .jpeg)
        #expect(MediaResourceType.from(uniformTypeIdentifier: "public.png") == .png)
        #expect(MediaResourceType.from(uniformTypeIdentifier: "public.heic") == .heif)
        #expect(MediaResourceType.from(uniformTypeIdentifier: "com.adobe.raw-image") == .raw)
        #expect(MediaResourceType.from(uniformTypeIdentifier: "com.compuserve.gif") == .gif)
        #expect(MediaResourceType.from(uniformTypeIdentifier: "com.adobe.pdf") == .pdf)

        // TIFF/BMP ride the PNG (CoreImage) path; generic images fall back to PNG.
        #expect(MediaResourceType.from(uniformTypeIdentifier: "public.tiff") == .png)
        #expect(MediaResourceType.from(uniformTypeIdentifier: "com.microsoft.bmp") == .png)
        #expect(MediaResourceType.from(uniformTypeIdentifier: "public.image") == .png)

        // Video: public.mpeg-4 was the reported regression (no "mp4"/"video"
        // substring), it must classify via UTType conformance.
        #expect(MediaResourceType.from(uniformTypeIdentifier: "public.mpeg-4") == .video)
        #expect(MediaResourceType.from(uniformTypeIdentifier: "com.apple.quicktime-movie") == .video)

        // Substring fallback for vendor UTIs UTType can't parse.
        #expect(MediaResourceType.from(uniformTypeIdentifier: "vendor.camera.cr3-raw") == .raw)
        #expect(MediaResourceType.from(uniformTypeIdentifier: "vendor.codec.webm-stream") == .video)

        // Non-media types are unknown.
        #expect(MediaResourceType.from(uniformTypeIdentifier: "public.plain-text") == .unknown)
        #expect(MediaResourceType.from(uniformTypeIdentifier: "public.data") == .unknown)

        // canOptimize: everything but HEIF/unknown is optimizable.
        #expect(MediaResourceType.raw.canOptimize)
        #expect(MediaResourceType.video.canOptimize)
        #expect(!MediaResourceType.heif.canOptimize)
        #expect(!MediaResourceType.unknown.canOptimize)
    }

    // MARK: - TaskOptimizationConfig <-> OptimizationSettings mapping

    @Test func taskOptimizationConfigMapsToAndFromSettings() {
        var settings = OptimizationSettings()
        settings.rawOutputFormat = .jpeg
        settings.imageQuality = 0.62
        settings.preserveImageHDR = false
        settings.videoCodec = .h264
        settings.maxVideoResolution = .hd720
        settings.maxFrameRate = .fps24
        settings.autoVideoQuality = false
        settings.videoQuality = 0.41
        settings.preserveVideoHDR = false
        settings.pdfImageQuality = 0.33
        settings.createBackup = true
        settings.backupFolderBookmark = Data([0x01, 0x02])

        // from(_:) captures every per-task field.
        let config = TaskOptimizationConfig.from(settings)
        #expect(config.rawOutputFormat == .jpeg)
        #expect(config.imageQuality == 0.62)
        #expect(config.preserveImageHDR == false)
        #expect(config.videoCodec == .h264)
        #expect(config.maxVideoResolution == .hd720)
        #expect(config.maxFrameRate == .fps24)
        #expect(config.autoVideoQuality == false)
        #expect(config.videoQuality == 0.41)
        #expect(config.preserveVideoHDR == false)
        #expect(config.pdfImageQuality == 0.33)
        #expect(config.createBackup == true)
        #expect(config.backupFolderBookmark == Data([0x01, 0x02]))

        // Round trip restores the same settings values.
        #expect(config.toOptimizationSettings(baseSettings: OptimizationSettings()) == settings)

        // toOptimizationSettings overrides only per-task fields: base-level
        // knobs (filters, run conditions, …) survive untouched.
        var base = OptimizationSettings()
        base.timeWindow = .oneYear
        base.minImageSizeBytes = 1
        base.skipOnLowPowerMode = false
        base.resourceUsageLevel = .unlimited
        let merged = config.toOptimizationSettings(baseSettings: base)
        #expect(merged.timeWindow == .oneYear)
        #expect(merged.minImageSizeBytes == 1)
        #expect(merged.skipOnLowPowerMode == false)
        #expect(merged.resourceUsageLevel == .unlimited)
        #expect(merged.imageQuality == 0.62)
        #expect(merged.videoCodec == .h264)
    }

    // MARK: - TaskDefinition backwards-compatible decoding

    @Test func taskDefinitionDecodesLegacyPayloads() throws {
        var task = TaskDefinition(name: "Legacy Task")
        task.sourceType = .localFolder(bookmark: Data([0xCA, 0xFE]))
        task.notifyOnSuccess = false
        task.notifyOnFailure = true

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        // Modern round trip preserves everything.
        let modern = try decoder.decode(TaskDefinition.self, from: try encoder.encode(task))
        #expect(modern == task)
        #expect(modern.sourceType.folderBookmark == Data([0xCA, 0xFE]))
        #expect(modern.sourceType.folderOptions == FolderSourceOptions())
        #expect(modern.sourceType.displayName == "Local Folder")

        // Legacy payload: single `sendCompletionNotifications` flag migrates
        // to both notify fields, and `.localFolder` without `options` decodes
        // with default FolderSourceOptions.
        var json = try #require(
            try JSONSerialization.jsonObject(with: encoder.encode(task)) as? [String: Any]
        )
        json.removeValue(forKey: "notifyOnSuccess")
        json.removeValue(forKey: "notifyOnFailure")
        json["sendCompletionNotifications"] = false
        var source = try #require(json["sourceType"] as? [String: Any])
        source.removeValue(forKey: "options")
        json["sourceType"] = source

        let legacyData = try JSONSerialization.data(withJSONObject: json)
        let migrated = try decoder.decode(TaskDefinition.self, from: legacyData)
        #expect(migrated.notifyOnSuccess == false)
        #expect(migrated.notifyOnFailure == false)
        #expect(migrated.sourceType.folderOptions == FolderSourceOptions())
        #expect(migrated.id == task.id)

        // Missing notification keys entirely → defaults to true/true.
        json.removeValue(forKey: "sendCompletionNotifications")
        let bare = try decoder.decode(
            TaskDefinition.self,
            from: try JSONSerialization.data(withJSONObject: json)
        )
        #expect(bare.notifyOnSuccess == true)
        #expect(bare.notifyOnFailure == true)

        // Unknown source type is rejected, not silently coerced.
        json["sourceType"] = ["type": "networkShare"]
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(
                TaskDefinition.self,
                from: try JSONSerialization.data(withJSONObject: json)
            )
        }
    }

    // MARK: - OptimizationResult / OptimizationSummary math

    @Test func optimizationResultAndSummaryMath() {
        let ok = OptimizationResult(
            assetIdentifier: "a1",
            fileName: "big.mov",
            resourceType: .video,
            originalSize: 1_000,
            optimizedSize: 250
        )
        #expect(ok.success)
        #expect(ok.bytesSaved == 750)
        #expect(ok.compressionRatio == 0.25)
        #expect(ok.savingsPercentage == 75.0)

        // Failures never report savings, and failure() pins sizes equal.
        let failed = OptimizationResult.failure(
            assetIdentifier: "a2",
            fileName: "bad.jpg",
            resourceType: .jpeg,
            originalSize: 1_000,
            error: "encoder exploded"
        )
        #expect(!failed.success)
        #expect(failed.optimizedSize == failed.originalSize)
        #expect(failed.bytesSaved == 0)
        #expect(failed.compressionRatio == 0)
        #expect(failed.savingsPercentage == 0)
        #expect(failed.errorMessage == "encoder exploded")

        // Zero-byte originals don't divide by zero.
        let empty = OptimizationResult(
            assetIdentifier: "a3",
            fileName: "empty.png",
            resourceType: .png,
            originalSize: 0,
            optimizedSize: 0
        )
        #expect(empty.compressionRatio == 0)
        #expect(empty.savingsPercentage == 0)

        // Codable bridge round-trips every persisted field.
        let bridged = CodableOptimizationResult(from: ok).toOptimizationResult()
        #expect(bridged.assetIdentifier == ok.assetIdentifier)
        #expect(bridged.fileName == ok.fileName)
        #expect(bridged.resourceType == ok.resourceType)
        #expect(bridged.originalSize == ok.originalSize)
        #expect(bridged.optimizedSize == ok.optimizedSize)
        #expect(bridged.success == ok.success)

        // Summary math.
        let summary = OptimizationSummary(
            totalAssets: 4,
            successfulOptimizations: 3,
            failedOptimizations: 1,
            totalOriginalSize: 2_000,
            totalOptimizedSize: 500,
            duration: 12
        )
        #expect(summary.totalSavings == 1_500)
        #expect(summary.savingsPercentage == 75.0)
        #expect(OptimizationSummary.empty.totalSavings == 0)
        #expect(OptimizationSummary.empty.savingsPercentage == 0)
    }
}
