//
//  PhotoArchiveTests.swift
//  SamiTests
//
//  Backing up library originals before they are replaced, and putting them
//  back. Two halves:
//
//  * Files only — verified copies, manifests, finding items in a backup,
//    the schedule, and old task data still decoding.
//  * Against the photo library — the whole pipeline on real assets: a
//    destination that can't be reached changes nothing, a reachable one gets
//    every original with matching checksums before the copy goes in, the copy
//    keeps date / place / favourite / albums, a Live Photo stays live, and an
//    original comes back out of the backup. These need Photos access, which a
//    simulator grants with `xcrun simctl privacy <device> grant photos
//    com.blainemiller.Sami`; without it they are skipped, not passed.
//

import AVFoundation
import CoreGraphics
import CoreLocation
import CryptoKit
import Foundation
import ImageIO
import Photos
import SwiftData
import Testing
import UniformTypeIdentifiers

@testable import Sami

// MARK: - Files

@Suite("Photo archive — files")
struct PhotoArchiveFileTests {

    private static func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("archive-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    @Test("A verified copy matches its source and reports its checksum")
    func verifiedCopy() async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = Data((0..<(9 * 1024 * 1024)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let source = directory.appendingPathComponent("source.bin")
        try data.write(to: source)

        let destination = directory.appendingPathComponent("copy.bin")
        let (digest, size) = try await VerifiedCopy.copy(from: source, to: destination)

        #expect(digest == Self.sha256(data))
        #expect(size == Int64(data.count))
        #expect(try Data(contentsOf: destination) == data)
        // No working file left behind.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasSuffix("sami-partial") }
        #expect(leftovers.isEmpty)
    }

    @Test("A large verified copy to the backup destination, and its reachability probe")
    func verifiedCopyToDestination() async throws {
        // A real network share when SAMI_QA_ARCHIVE_ROOT names one.
        let shared = ProcessInfo.processInfo.environment["SAMI_QA_ARCHIVE_ROOT"]
            .flatMap { $0.isEmpty ? nil : $0 }
        let base = shared.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory
        let destination = base.appendingPathComponent("copy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: destination) }
        try PhotoArchive(root: destination).checkReachable(needingBytes: 1)

        let local = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: local) }
        var data = Data(count: 48 * 1024 * 1024)
        data.withUnsafeMutableBytes { raw in
            for i in stride(from: 0, to: raw.count, by: 4096) { raw[i] = UInt8(truncatingIfNeeded: i / 4096) }
        }
        let source = local.appendingPathComponent("clip.mov")
        try data.write(to: source)

        let target = destination.appendingPathComponent("clip.mov")
        let (digest, size) = try await VerifiedCopy.copy(from: source, to: target)
        #expect(size == Int64(data.count))
        #expect(digest == Self.sha256(data))
        #expect(try VerifiedCopy.sha256(of: target).0 == digest)
        // Writing it again over itself replaces it cleanly.
        _ = try await VerifiedCopy.copy(from: source, to: target)
        let names = try FileManager.default.contentsOfDirectory(atPath: destination.path)
        #expect(names == ["clip.mov"])
    }

    @Test("A source that no longer matches its recorded checksum is refused")
    func rottedSourceIsRefused() async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("photo.jpg")
        try Data("original bytes".utf8).write(to: source)
        let recorded = Self.sha256(Data("different bytes".utf8))

        let destination = directory.appendingPathComponent("restored.jpg")
        await #expect(throws: ArchiveError.self) {
            try await VerifiedCopy.copy(from: source, to: destination, expectedSHA256: recorded)
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test("A destination that isn't there is unreachable, before anything is written")
    func missingDestinationIsUnreachable() throws {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("not-mounted-\(UUID().uuidString)", isDirectory: true)
        #expect(throws: ArchiveError.destinationUnavailable(missing.lastPathComponent)) {
            try PhotoArchive(root: missing).checkReachable()
        }
        #expect(!FileManager.default.fileExists(atPath: missing.path))
    }

    @Test("A reachable destination is left as it was found")
    func reachabilityProbeCleansUp() throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try PhotoArchive(root: directory).checkReachable()
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test("A manifest survives a round trip, with dates")
    func manifestRoundTrip() throws {
        let json = """
        {"version":1,"archivedAt":"2026-10-04T12:00:00Z","original":{"localIdentifier":"A/L0/001"},
         "kind":"livePhoto","creationDate":"2021-06-01T08:30:00Z","isFavorite":true,"isHidden":false,
         "pixelWidth":4032,"pixelHeight":3024,"duration":0,"albums":[{"localIdentifier":"X","title":"Trip"}],
         "files":[{"role":"photo","name":"IMG_1.HEIC","originalFilename":"IMG_1.HEIC",
                   "uniformTypeIdentifier":"public.heic","size":10,"sha256":"ab"},
                  {"role":"pairedVideo","name":"IMG_1.MOV","originalFilename":"IMG_1.MOV",
                   "uniformTypeIdentifier":"com.apple.quicktime-movie","size":20,"sha256":"cd"}]}
        """
        let manifest = try ArchiveManifest.decoder.decode(ArchiveManifest.self, from: Data(json.utf8))
        #expect(manifest.kind == .livePhoto)
        #expect(manifest.file(.pairedVideo)?.name == "IMG_1.MOV")
        #expect(manifest.totalSize == 30)
        #expect(!manifest.hasEdits)
        let again = try ArchiveManifest.decoder.decode(
            ArchiveManifest.self, from: ArchiveManifest.encoder.encode(manifest))
        #expect(again == manifest)
    }

    @Test("A backup folder lists manifest items, loose files and loose Live Photo pairs")
    func catalogFindsEverything() throws {
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let day = root.appendingPathComponent("2019/07/14", isDirectory: true)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)

        // An archived asset: a manifest and the two files it names.
        try Data("still".utf8).write(to: day.appendingPathComponent("IMG_1.HEIC"))
        try Data("motion".utf8).write(to: day.appendingPathComponent("IMG_1.MOV"))
        let manifest = """
        {"version":1,"archivedAt":"2026-10-04T12:00:00Z","original":{"localIdentifier":"A"},
         "kind":"livePhoto","creationDate":"2019-07-14T10:00:00Z","isFavorite":false,"isHidden":false,
         "pixelWidth":10,"pixelHeight":10,"duration":0,"albums":[],
         "files":[{"role":"photo","name":"IMG_1.HEIC","originalFilename":"IMG_1.HEIC",
                   "uniformTypeIdentifier":"public.heic","size":5,"sha256":"x"},
                  {"role":"pairedVideo","name":"IMG_1.MOV","originalFilename":"IMG_1.MOV",
                   "uniformTypeIdentifier":"com.apple.quicktime-movie","size":6,"sha256":"y"}]}
        """
        try Data(manifest.utf8).write(to: day.appendingPathComponent("IMG_1.sami.json"))

        // Loose files from an older backup: a photo, and a camera Live pair.
        try Data("old".utf8).write(to: day.appendingPathComponent("DSC_9.JPG"))
        try Data("p".utf8).write(to: day.appendingPathComponent("IMG_2.HEIC"))
        try Data("v".utf8).write(to: day.appendingPathComponent("IMG_2.MOV"))
        // Not media: ignored.
        try Data("notes".utf8).write(to: day.appendingPathComponent("readme.txt"))

        let items = try ArchiveCatalog.scan(root: root)
        #expect(items.count == 3)

        let archived = try #require(items.first { $0.manifest != nil })
        #expect(archived.kind == .livePhoto)
        #expect(archived.videoURL?.lastPathComponent == "IMG_1.MOV")

        let pair = try #require(items.first { $0.displayName == "IMG_2.HEIC" })
        #expect(pair.kind == .livePhoto)
        #expect(pair.videoURL?.lastPathComponent == "IMG_2.MOV")

        let loose = try #require(items.first { $0.displayName == "DSC_9.JPG" })
        #expect(loose.kind == .photo)
        // Dated by the YYYY/MM/DD folder, not by when the file was written.
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: try #require(loose.date))
        #expect(parts.year == 2019 && parts.month == 7 && parts.day == 14)
    }

    @Test("A manifest that names a file outside its folder is never followed")
    func catalogRefusesEscapingManifestNames() throws {
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let day = root.appendingPathComponent("2019/07/14", isDirectory: true)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        // Something readable that is not part of this backup folder.
        try Data("secret".utf8).write(to: root.appendingPathComponent("secret.HEIC"))
        try Data("still".utf8).write(to: day.appendingPathComponent("IMG_1.HEIC"))

        func manifest(photo: String, thumbnail: String?) -> Data {
            let thumb = thumbnail.map { #","thumbnail":"\#($0)""# } ?? ""
            return Data("""
            {"version":1,"archivedAt":"2026-10-04T12:00:00Z","original":{"localIdentifier":"A"},
             "kind":"photo","isFavorite":false,"isHidden":false,
             "pixelWidth":10,"pixelHeight":10,"duration":0,"albums":[]\(thumb),
             "files":[{"role":"photo","name":"\(photo)","originalFilename":"IMG_1.HEIC",
                       "uniformTypeIdentifier":"public.heic","size":5,"sha256":"x"}]}
            """.utf8)
        }

        // Control: plain names are listed, so the checks below are about the names.
        try manifest(photo: "IMG_1.HEIC", thumbnail: nil).write(to: day.appendingPathComponent("ok.sami.json"))
        #expect(try ArchiveCatalog.scan(root: root).filter { $0.manifest != nil }.count == 1)

        for (index, bad) in ["../../secret.HEIC", "/etc/hosts", "sub/IMG_1.HEIC", "..", "a\\\\b.HEIC"].enumerated() {
            let file = day.appendingPathComponent("bad\(index).sami.json")
            try manifest(photo: bad, thumbnail: nil).write(to: file)
            try manifest(photo: "IMG_1.HEIC", thumbnail: "../../secret.HEIC")
                .write(to: day.appendingPathComponent("thumb\(index).sami.json"))
        }
        let listed = try ArchiveCatalog.scan(root: root).filter { $0.manifest != nil }
        #expect(listed.count == 1)
        #expect(listed.allSatisfy { $0.primaryURL.deletingLastPathComponent().standardizedFileURL == day.standardizedFileURL })
    }

    @Test("Only a single plain file name is one a manifest may list")
    func plainFileNames() {
        for good in ["IMG_1.HEIC", "a b (2).mov", "..hidden", "x.sami.jpg"] {
            #expect(ArchiveManifest.isPlainFileName(good), "\(good)")
        }
        for bad in ["", ".", "..", "../x", "a/b", "/abs", "a\\b", "a\u{0}b"] {
            #expect(!ArchiveManifest.isPlainFileName(bad), "\(bad)")
        }
    }

    @Test("A task saved before these settings existed still decodes, with safe defaults")
    @MainActor
    func oldTaskConfigDecodes() throws {
        let json = """
        {"rawOutputFormat":"\(OutputFormat.heifMax.rawValue)","imageQuality":0.85,"preserveImageHDR":true,
         "videoCodec":"\(VideoCodec.hevc.rawValue)","maxVideoResolution":"1080p","maxFrameRate":"\(MaxFrameRate.unlimited.rawValue)",
         "autoVideoQuality":true,"videoQuality":0.7,"preserveVideoHDR":true,"pdfImageQuality":0.8,
         "createBackup":true}
        """
        let config = try JSONDecoder().decode(TaskOptimizationConfig.self, from: Data(json.utf8))
        #expect(config.createBackup)
        #expect(config.deleteVerifiedOriginals == false)
        #expect(config.livePhotoHandling == .skip)
    }
}

// MARK: - Schedule

@Suite("Automation schedule")
@MainActor
struct AutomationScheduleTests {

    private func scheduledTask(_ interval: ScheduleInterval?, lastRun: Date?) -> TaskDefinition {
        var task = TaskDefinition(name: "Scheduled")
        var rules = AutomationRules()
        rules.isAutomated = true
        rules.scheduleInterval = interval
        task.automationRules = rules
        task.lastRunDate = lastRun
        return task
    }

    @Test("A daily task is due a day after it last ran, not before")
    func dailyDue() {
        let now = Date()
        let ranRecently = scheduledTask(.daily, lastRun: now.addingTimeInterval(-3600))
        let ranYesterday = scheduledTask(.daily, lastRun: now.addingTimeInterval(-25 * 3600))
        let neverRan = scheduledTask(.daily, lastRun: nil)
        let due = AutomationScheduler.dueTasks(in: [ranRecently, ranYesterday, neverRan], now: now)
        #expect(Set(due.map(\.id)) == [ranYesterday.id, neverRan.id])
    }

    @Test("No schedule, automation off, or a disabled task is never due")
    func notScheduled() {
        var disabled = scheduledTask(.daily, lastRun: nil)
        disabled.isEnabled = false
        var manual = scheduledTask(.daily, lastRun: nil)
        manual.automationRules?.isAutomated = false
        let noInterval = scheduledTask(nil, lastRun: nil)
        #expect(AutomationScheduler.dueTasks(in: [disabled, manual, noInterval], now: Date()).isEmpty)
    }

    @Test("A failed attempt waits an hour before it is tried again")
    func retryBackoff() {
        let now = Date()
        let task = scheduledTask(.daily, lastRun: nil)
        AutomationScheduler.noteAttempted(task.id, at: now.addingTimeInterval(-600))
        defer { UserDefaults.standard.removeObject(forKey: "com.sami.automation.attempted.\(task.id.uuidString)") }
        #expect(AutomationScheduler.dueTasks(in: [task], now: now).isEmpty)
        #expect(AutomationScheduler.dueTasks(in: [task], now: now.addingTimeInterval(3600)).count == 1)
    }

    @Test("Work a background run left is due as soon as Sami is open, despite that run's attempt")
    func deferredWorkRunsInForeground() {
        let now = Date()
        let task = scheduledTask(.daily, lastRun: now.addingTimeInterval(-600))
        let id = task.id.uuidString
        defer {
            for key in ["attempted", "foreground", "foreground-attempted"] {
                UserDefaults.standard.removeObject(forKey: "com.sami.automation.\(key).\(id)")
            }
        }
        AutomationScheduler.noteAttempted(task.id, at: now.addingTimeInterval(-300))
        AutomationScheduler.setForegroundWork(true, for: task.id)
        // Not due by schedule, and a background attempt five minutes ago —
        // but Sami is open and there is work only it can do.
        #expect(AutomationScheduler.dueTasks(in: [task], now: now).isEmpty)
        #expect(AutomationScheduler.dueTasks(in: [task], now: now, inForeground: true).count == 1)
        // A foreground attempt that just happened (and failed) waits the hour.
        AutomationScheduler.noteForegroundAttempted(task.id, at: now.addingTimeInterval(-60))
        #expect(AutomationScheduler.dueTasks(in: [task], now: now, inForeground: true).isEmpty)
    }

    @Test("A run that found nothing counts as done until the next interval")
    func emptyRunCounts() {
        let now = Date()
        let task = scheduledTask(.weekly, lastRun: nil)
        AutomationScheduler.noteChecked(task.id, at: now.addingTimeInterval(-86400))
        defer { UserDefaults.standard.removeObject(forKey: "com.sami.automation.checked.\(task.id.uuidString)") }
        #expect(AutomationScheduler.dueTasks(in: [task], now: now).isEmpty)
        #expect(AutomationScheduler.dueTasks(in: [task], now: now.addingTimeInterval(7 * 86400)).count == 1)
    }
}

// MARK: - Photo library

/// Asked rather than read: the status reads as undetermined in a fresh
/// process until it has been asked once, even when access was granted. With
/// access granted ahead of time the request returns at once, without a prompt.
private func libraryAuthorized() async -> Bool {
    await PHPhotoLibrary.requestAuthorization(for: .readWrite) == .authorized
}

@Suite("Photo archive — library", .serialized, .enabled { await libraryAuthorized() })
@MainActor
struct PhotoArchiveLibraryTests {

    // MARK: Fixtures

    /// Detailed enough that a re-encode at ordinary quality is smaller.
    private static func noisyImage(width: Int, height: Int, seed: UInt32) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        var state = seed
        for y in stride(from: 0, to: height, by: 4) {
            for x in stride(from: 0, to: width, by: 4) {
                state = state &* 1_664_525 &+ 1_013_904_223
                let r = CGFloat(state & 0xFF) / 255
                let g = CGFloat((state >> 8) & 0xFF) / 255
                let b = CGFloat((state >> 16) & 0xFF) / 255
                context.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
                context.fill(CGRect(x: x, y: y, width: 4, height: 4))
            }
        }
        return context.makeImage()
    }

    private static func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("archive-lib-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Where backups go: a temporary folder, or — when `SAMI_QA_ARCHIVE_ROOT`
    /// names one (passed as `TEST_RUNNER_SAMI_QA_ARCHIVE_ROOT`) — a fresh folder
    /// on that destination, so the same tests run against a real network share.
    private static func archiveRoot() throws -> URL {
        guard let shared = ProcessInfo.processInfo.environment["SAMI_QA_ARCHIVE_ROOT"],
              !shared.isEmpty else { return try temporaryDirectory() }
        let url = URL(fileURLWithPath: shared, isDirectory: true)
            .appendingPathComponent("run-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func album(titled title: String) async throws -> PHAssetCollection {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title == %@", title)
        if let existing = PHAssetCollection.fetchAssetCollections(
            with: .album, subtype: .albumRegular, options: options).firstObject {
            return existing
        }
        var placeholder: PHObjectPlaceholder?
        try await PHPhotoLibrary.shared().performChanges {
            placeholder = PHAssetCollectionChangeRequest
                .creationRequestForAssetCollection(withTitle: title)
                .placeholderForCreatedAssetCollection
        }
        let id = try #require(placeholder?.localIdentifier)
        return try #require(PHAssetCollection.fetchAssetCollections(
            withLocalIdentifiers: [id], options: nil).firstObject)
    }

    private static let takenAt = Date(timeIntervalSince1970: 1_600_000_000)  // 2020-09-13
    private static let takenWhere = CLLocation(latitude: 46.2044, longitude: 6.1432)

    /// A large JPEG in the library: favourite, placed, dated, in an album.
    private static func addJPEG(
        in album: PHAssetCollection?, favorite: Bool = true
    ) async throws -> PHAsset {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("QA_\(UUID().uuidString.prefix(6)).JPG")
        let image = try #require(noisyImage(width: 2400, height: 1800, seed: 7))
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))

        let id = try await PhotosService().createAsset(
            resources: [.init(type: .photo, url: url, originalFilename: url.lastPathComponent)],
            metadata: .init(creationDate: takenAt, location: takenWhere, isFavorite: favorite, isHidden: false),
            albums: album.map { [$0] } ?? [], moveFiles: false)
        return try #require(PhotosService.assets(withIdentifiers: [id]).first)
    }

    /// A genuine Live Photo, checked by the system before it is saved.
    private static func addLivePhoto(in album: PHAssetCollection) async throws -> PHAsset {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let identifier = UUID().uuidString
        let frames = try (0..<24).map { index in
            AnimatedImage.Frame(
                image: try #require(noisyImage(width: 1920, height: 1440, seed: UInt32(index + 1))),
                delay: 1.0 / 12)
        }
        let still = directory.appendingPathComponent("still.heic")
        let video = directory.appendingPathComponent("motion.mov")
        try LivePhotoService.writeStill(frames[12].image, to: still, identifier: identifier)
        try await LivePhotoService.writeVideo(
            frames: frames, to: video, identifier: identifier, stillFrameIndex: 12)
        let pair = LivePhotoService.Pair(still: still, video: video, identifier: identifier)
        #expect(await LivePhotoService.isValidPair(pair))

        let id = try await PhotosService().createAsset(
            resources: [
                .init(type: .photo, url: still, originalFilename: "QA_LIVE.HEIC"),
                .init(type: .pairedVideo, url: video, originalFilename: "QA_LIVE.MOV"),
            ],
            metadata: .init(creationDate: takenAt, location: takenWhere, isFavorite: false, isHidden: false),
            albums: [album], moveFiles: false)
        let asset = try #require(PhotosService.assets(withIdentifiers: [id]).first)
        #expect(asset.mediaSubtypes.contains(.photoLive))
        return asset
    }

    private static func mediaAsset(_ asset: PHAsset, type: MediaResourceType) -> MediaAsset {
        let resources = PHAssetResource.assetResources(for: asset)
        return MediaAsset(
            id: asset.localIdentifier,
            phAsset: asset,
            resourceType: type,
            fileSize: resources.reduce(0) { $0 + PhotoArchive.size(of: $1) },
            fileName: resources.first?.originalFilename ?? "asset",
            creationDate: asset.creationDate,
            isFavorite: asset.isFavorite,
            isInAlbum: true,
            isLivePhoto: asset.mediaSubtypes.contains(.photoLive))
    }

    private static func store() throws -> OptimizedAssetStore {
        let schema = Schema([OptimizedAssetRecord.self, TaskRunRecord.self])
        let container = try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
        return OptimizedAssetStore(modelContainer: container)
    }

    private static func pipeline(
        archive: PhotoArchive?, store: OptimizedAssetStore, live: LivePhotoHandling = .keepLive
    ) -> PhotoLibraryPipeline {
        var settings = OptimizationSettings()
        settings.imageQuality = 0.6
        settings.maxVideoResolution = .hd720
        settings.visuallyLosslessImagesStored = false
        settings.visuallyLosslessVideoStored = false
        return PhotoLibraryPipeline(
            settings: settings, livePhotoHandling: live, archive: archive,
            photosService: PhotosService(), imageOptimizer: ImageOptimizer(),
            videoOptimizer: VideoOptimizer(), store: store, allowsVideoEncoding: true)
    }

    private static func queuedIDs() async -> Set<String> {
        Set(await PhotosService().fetchDeletionQueueAssets().map(\.id))
    }

    private static func albumIDs(of asset: PHAsset) -> Set<String> {
        Set(AlbumSnapshot.albums(containing: asset).map(\.localIdentifier))
    }

    // MARK: Seeding for UI checks

    /// Fills a simulator library for driving the real UI by hand: two JPEGs,
    /// a Live Photo and a video, dated 2020, favourited, in "Sami QA". Runs
    /// only when SAMI_QA_SEED is set (as TEST_RUNNER_SAMI_QA_SEED).
    @Test("Seed the library for a UI walkthrough",
          .enabled(if: ProcessInfo.processInfo.environment["SAMI_QA_SEED"] != nil))
    func seedForUIWalkthrough() async throws {
        let album = try await Self.album(titled: "Sami QA")
        _ = try await Self.addJPEG(in: album)
        _ = try await Self.addJPEG(in: album)
        _ = try await Self.addLivePhoto(in: album)

        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let frames = try (0..<90).map { index in
            AnimatedImage.Frame(
                image: try #require(Self.noisyImage(width: 1920, height: 1080, seed: UInt32(index + 100))),
                delay: 1.0 / 30)
        }
        let video = directory.appendingPathComponent("QA_CLIP.MOV")
        try await LivePhotoService.writeVideo(frames: frames, to: video, identifier: UUID().uuidString)
        _ = try await PhotosService().createAsset(
            resources: [.init(type: .video, url: video, originalFilename: "QA_CLIP.MOV")],
            metadata: .init(creationDate: Self.takenAt, location: Self.takenWhere, isFavorite: true, isHidden: false),
            albums: [album], moveFiles: false)
    }

    // MARK: Tests

    @Test("An unreachable destination stops the asset with nothing changed")
    func unreachableDestinationChangesNothing() async throws {
        let album = try await Self.album(titled: "Sami QA")
        let original = try await Self.addJPEG(in: album)
        let before = PHAsset.fetchAssets(with: nil).count
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("unplugged-\(UUID().uuidString)", isDirectory: true)

        let pipeline = Self.pipeline(archive: PhotoArchive(root: missing), store: try Self.store())
        await #expect(throws: ArchiveError.self) {
            _ = try await pipeline.process(Self.mediaAsset(original, type: .jpeg)) { _, _ in }
        }

        #expect(PHAsset.fetchAssets(with: nil).count == before, "no copy was added")
        #expect(!(await Self.queuedIDs()).contains(original.localIdentifier), "original not queued")
        #expect(PhotosService.assets(withIdentifiers: [original.localIdentifier]).count == 1)
    }

    @Test("A backup whose upload is pending or failed never queues the original")
    func unconfirmedUploadChangesNothing() async throws {
        let album = try await Self.album(titled: "Sami QA")
        let original = try await Self.addJPEG(in: album)
        let before = PHAsset.fetchAssets(with: nil).count

        for script in [[UploadStatus.pending], [.pending, .failed("offline")]] {
            let root = try Self.archiveRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            let archive = PhotoArchive(root: root, confirmation: .fake(ScriptedUploads(script)))
            await #expect(throws: ArchiveError.self) {
                _ = try await Self.pipeline(archive: archive, store: try Self.store())
                    .process(Self.mediaAsset(original, type: .jpeg)) { _, _ in }
            }
            #expect(PHAsset.fetchAssets(with: nil).count == before, "no copy was added")
            #expect(!(await Self.queuedIDs()).contains(original.localIdentifier), "original not queued")
        }
    }

    @Test("A backup whose upload completes is verified and queues the original")
    func confirmedUploadQueuesOriginal() async throws {
        let album = try await Self.album(titled: "Sami QA")
        let original = try await Self.addJPEG(in: album)
        let root = try Self.archiveRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = PhotoArchive(
            root: root, confirmation: .fake(ScriptedUploads([.pending, .uploaded]), timeout: 5))

        let outcome = try await Self.pipeline(archive: archive, store: try Self.store())
            .process(Self.mediaAsset(original, type: .jpeg)) { _, _ in }
        #expect(outcome.backupVerified)
        #expect(outcome.queuedOriginal == original.localIdentifier)
    }

    @Test("A task whose backup folder can't be resolved refuses to run")
    func unresolvableBackupRefusesToRun() async throws {
        let album = try await Self.album(titled: "Sami QA")
        let original = try await Self.addJPEG(in: album)

        var task = TaskDefinition(name: "QA backup missing")
        task.optimizationConfig.createBackup = true
        task.optimizationConfig.backupFolderBookmark = Data("task.backup.does-not-exist".utf8)
        let appState = AppState()
        let schema = Schema([OptimizedAssetRecord.self, TaskRunRecord.self])
        let container = try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
        let executor = TaskExecutor(appState: appState, modelContainer: container)

        await executor.runToCompletion(
            task, preSelection: .photos([Self.mediaAsset(original, type: .jpeg)]), origin: .user)

        guard case .failed = appState.taskStatus(for: task.id) else {
            Issue.record("expected the run to fail, got \(appState.taskStatus(for: task.id))")
            return
        }
        #expect(!(await Self.queuedIDs()).contains(original.localIdentifier))
    }

    @Test("A photo is backed up and verified, then replaced with its date, place, favourite and albums")
    func photoArchivedThenReplaced() async throws {
        let album = try await Self.album(titled: "Sami QA")
        let original = try await Self.addJPEG(in: album)
        let root = try Self.archiveRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try Self.store()

        let outcome = try await Self.pipeline(archive: PhotoArchive(root: root), store: store)
            .process(Self.mediaAsset(original, type: .jpeg)) { _, _ in }

        #expect(outcome.backupVerified)
        #expect(outcome.queuedOriginal == original.localIdentifier)
        #expect(outcome.result.optimizedSize < outcome.result.originalSize)

        // The backup: a manifest whose checksums match the files beside it.
        let manifestPath = try #require(outcome.result.backupPath)
        let manifest = try ArchiveManifest.decoder.decode(
            ArchiveManifest.self, from: Data(contentsOf: URL(fileURLWithPath: manifestPath)))
        let folder = URL(fileURLWithPath: manifestPath).deletingLastPathComponent()
        #expect(manifest.original.localIdentifier == original.localIdentifier)
        #expect(manifest.isFavorite)
        #expect(manifest.albums.map(\.localIdentifier).contains(album.localIdentifier))
        let photo = try #require(manifest.file(.photo))
        let (digest, size) = try VerifiedCopy.sha256(of: folder.appendingPathComponent(photo.name))
        #expect(digest == photo.sha256)
        #expect(size == photo.size)
        #expect(folder.path.hasSuffix("2020/09/13") || folder.path.hasSuffix("2020/09/14"))

        // The copy: in the library with everything the original had.
        let replacementID = try #require(manifest.replacement?.localIdentifier)
        let copy = try #require(PhotosService.assets(withIdentifiers: [replacementID]).first)
        #expect(copy.isFavorite)
        #expect(abs((copy.creationDate ?? .distantPast).timeIntervalSince(Self.takenAt)) < 1)
        #expect((copy.location?.distance(from: Self.takenWhere) ?? .infinity) < 10)
        #expect(Self.albumIDs(of: copy).contains(album.localIdentifier))

        // The original: still there, waiting in the Deletion Queue.
        #expect((await Self.queuedIDs()).contains(original.localIdentifier))

        // Linked in the store, so the copy is never compressed again.
        let record = try #require(try await store.getOptimizationRecord(for: original.localIdentifier))
        #expect(record.replacementLocalIdentifier == replacementID)
        #expect(record.backupVerified)
        #expect(try await store.getOptimizedIdentifiers().contains(replacementID))
    }

    @Test("A Live Photo is backed up whole and stays a Live Photo")
    func livePhotoStaysLive() async throws {
        let album = try await Self.album(titled: "Sami QA")
        let original = try await Self.addLivePhoto(in: album)
        let root = try Self.archiveRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let outcome = try await Self.pipeline(archive: PhotoArchive(root: root), store: try Self.store())
            .process(Self.mediaAsset(original, type: .heif)) { _, _ in }

        let manifestPath = try #require(outcome.result.backupPath, "the Live Photo should have been replaced")
        let manifest = try ArchiveManifest.decoder.decode(
            ArchiveManifest.self, from: Data(contentsOf: URL(fileURLWithPath: manifestPath)))
        #expect(manifest.kind == .livePhoto)
        #expect(manifest.file(.photo) != nil)
        #expect(manifest.file(.pairedVideo) != nil)

        let replacementID = try #require(manifest.replacement?.localIdentifier)
        let copy = try #require(PhotosService.assets(withIdentifiers: [replacementID]).first)
        #expect(copy.mediaSubtypes.contains(.photoLive), "the copy must still be a Live Photo")
        #expect(Self.albumIDs(of: copy).contains(album.localIdentifier))
    }

    @Test("An original comes back out of the backup with its date, place and albums")
    func restoreFromBackup() async throws {
        let album = try await Self.album(titled: "Sami QA")
        let original = try await Self.addJPEG(in: album)
        let root = try Self.archiveRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await Self.pipeline(archive: PhotoArchive(root: root), store: try Self.store())
            .process(Self.mediaAsset(original, type: .jpeg)) { _, _ in }

        let items = try ArchiveCatalog.scan(root: root)
        let item = try #require(items.first { $0.manifest?.original.localIdentifier == original.localIdentifier })
        #expect(ArchiveRestorer.originalInLibrary(for: item)?.localIdentifier == original.localIdentifier)
        #expect(ArchiveRestorer.replacementInLibrary(for: item) != nil)

        let result = try await ArchiveRestorer.restore(item, includeEdits: true)
        let restored = try #require(PhotosService.assets(withIdentifiers: [result.localIdentifier]).first)
        #expect(restored.isFavorite)
        #expect(abs((restored.creationDate ?? .distantPast).timeIntervalSince(Self.takenAt)) < 1)
        #expect((restored.location?.distance(from: Self.takenWhere) ?? .infinity) < 10)
        #expect(Self.albumIDs(of: restored).contains(album.localIdentifier))

        // Byte for byte the original that was backed up.
        let resource = try #require(PHAssetResource.assetResources(for: restored).first { $0.type == .photo })
        let out = try Self.temporaryDirectory().appendingPathComponent("restored.jpg")
        try await PHAssetResourceManager.default().writeData(for: resource, toFile: out, options: nil)
        #expect(try VerifiedCopy.sha256(of: out).0 == item.manifest?.file(.photo)?.sha256)
    }

    // MARK: Deletion Queue, layout, loose restore, scan filters

    @Test("Keep Originals takes an original back out of the Deletion Queue, still in the library")
    func keepOriginalLeavesTheQueue() async throws {
        let album = try await Self.album(titled: "Sami QA")
        let original = try await Self.addJPEG(in: album)
        let root = try Self.archiveRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let outcome = try await Self.pipeline(archive: PhotoArchive(root: root), store: try Self.store())
            .process(Self.mediaAsset(original, type: .jpeg)) { _, _ in }
        #expect(outcome.queuedOriginal == original.localIdentifier)
        #expect((await Self.queuedIDs()).contains(original.localIdentifier))

        try await PhotosService().removeAssetsFromDeletionQueue([original])

        #expect(!(await Self.queuedIDs()).contains(original.localIdentifier))
        #expect(PhotosService.assets(withIdentifiers: [original.localIdentifier]).count == 1)
        #expect(Self.albumIDs(of: original).contains(album.localIdentifier), "its own albums are untouched")
    }

    @Test("A backup is filed under the photo's date, with a browsable preview beside the manifest")
    func backupLayoutAndPreview() async throws {
        let album = try await Self.album(titled: "Sami QA")
        let original = try await Self.addJPEG(in: album)
        let root = try Self.archiveRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let outcome = try await Self.pipeline(archive: PhotoArchive(root: root), store: try Self.store())
            .process(Self.mediaAsset(original, type: .jpeg)) { _, _ in }

        let manifestURL = URL(fileURLWithPath: try #require(outcome.result.backupPath))
        let manifest = try ArchiveManifest.decoder.decode(ArchiveManifest.self, from: Data(contentsOf: manifestURL))
        let folder = manifestURL.deletingLastPathComponent()
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: Self.takenAt)
        #expect(folder.path.hasSuffix(String(format: "%04d/%02d/%02d", parts.year!, parts.month!, parts.day!)))
        #expect(manifestURL.lastPathComponent.hasSuffix(ArchiveManifest.fileSuffix))

        let thumbnail = try #require(manifest.thumbnail, "a photo's backup carries a preview")
        #expect(thumbnail.hasSuffix(ArchiveManifest.thumbnailSuffix))
        let preview = folder.appendingPathComponent(thumbnail)
        let source = try #require(CGImageSourceCreateWithURL(preview as CFURL, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let width = try #require(properties[kCGImagePropertyPixelWidth] as? Int)
        let height = try #require(properties[kCGImagePropertyPixelHeight] as? Int)
        #expect(max(width, height) <= 512, "a preview, not a second copy")

        // The browser lists it once, with the preview as its thumbnail.
        let items = try ArchiveCatalog.scan(root: root)
        #expect(items.count == 1)
        #expect(items.first?.thumbnailURL == preview)
    }

    @Test("A photo with no manifest, from an older backup, goes back into the library")
    func restoreLooseFile() async throws {
        let root = try Self.archiveRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let day = root.appendingPathComponent("2019/05/01", isDirectory: true)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let url = day.appendingPathComponent("OLD_\(UUID().uuidString.prefix(6)).JPG")
        let image = try #require(Self.noisyImage(width: 800, height: 600, seed: 31))
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        let item = try #require(try ArchiveCatalog.scan(root: root).first)
        #expect(item.manifest == nil)

        let result = try await ArchiveRestorer.restore(item, includeEdits: true)

        let restored = try #require(PhotosService.assets(withIdentifiers: [result.localIdentifier]).first)
        #expect(!result.editsDropped)
        let resource = try #require(PHAssetResource.assetResources(for: restored).first { $0.type == .photo })
        #expect(resource.originalFilename == url.lastPathComponent)
        let out = try Self.temporaryDirectory().appendingPathComponent("loose.jpg")
        try await PHAssetResourceManager.default().writeData(for: resource, toFile: out, options: nil)
        #expect(try VerifiedCopy.sha256(of: out).0 == (try VerifiedCopy.sha256(of: url).0), "byte for byte")
    }

    @Test("A library scan honours the task's favourite and album filters; smart albums don't count")
    func scanHonoursTaskFilters() async throws {
        let album = try await Self.album(titled: "Sami QA")
        let favouriteInAlbum = try await Self.addJPEG(in: album, favorite: true)
        let favouriteLoose = try await Self.addJPEG(in: nil, favorite: true)
        let plainLoose = try await Self.addJPEG(in: nil, favorite: false)
        let plainInAlbum = try await Self.addJPEG(in: album, favorite: false)
        let seeded = Set([favouriteInAlbum, favouriteLoose, plainLoose, plainInAlbum].map(\.localIdentifier))

        func found(
            _ favorites: FavoriteFilter, _ albums: AlbumMembershipFilter, optimized: Set<String> = []
        ) async throws -> Set<String> {
            var task = TaskDefinition(name: "Scan")
            task.mediaTypeFilter.favoriteFilter = favorites
            task.mediaTypeFilter.albumMembershipFilter = albums
            task.mediaTypeFilter.olderThan = .oneMonth
            task.mediaTypeFilter.minFileSize = 0
            let assets = try await PhotosService().fetchOptimizableAssets(
                settings: task.photosScanSettings, optimizedIdentifiers: optimized,
                needsAlbumMembership: task.scanNeedsAlbumMembership)
            return Set(assets.filter { task.mediaTypeFilter.matches($0) }.map(\.id)).intersection(seeded)
        }

        #expect(try await found(.all, .all) == seeded, "an 'All' task finds favourites and album members")
        #expect(try await found(.unfavoritedOnly, .all)
                == [plainLoose.localIdentifier, plainInAlbum.localIdentifier])
        #expect(try await found(.favoritedOnly, .all)
                == [favouriteInAlbum.localIdentifier, favouriteLoose.localIdentifier])
        // A loose favourite sits in the Favorites smart album; that is not an album.
        #expect(try await found(.all, .notInAlbumOnly)
                == [favouriteLoose.localIdentifier, plainLoose.localIdentifier])
        #expect(try await found(.all, .inAlbumOnly)
                == [favouriteInAlbum.localIdentifier, plainInAlbum.localIdentifier])
        // Already-optimized identifiers (and the copies that replaced them) are skipped.
        #expect(try await found(.all, .all, optimized: [plainLoose.localIdentifier])
                == seeded.subtracting([plainLoose.localIdentifier]))
    }
}
