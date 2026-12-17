//
//  OptimizedStoreAndRestoreTests.swift
//  SamiTests
//
//  Three things that keep a library safe across runs, all hermetic:
//
//  * The optimized-asset store: a compressed copy is never compressed again,
//    only originals whose backup was verified are offered for deletion, and
//    run history is kept and trimmed.
//  * The pipeline's Live Photo guards, which decide before anything is read
//    from the library: "keep still only" needs a backup, "leave alone" is
//    the default and changes nothing.
//  * Restoring from a backup: a file that no longer matches the checksum in
//    its manifest, or is missing, is refused before anything reaches Photos;
//    and the catalog's classifiers.
//

import CryptoKit
import Foundation
import Photos
import SwiftData
import Testing

@testable import Sami

private func inMemoryStore() throws -> (OptimizedAssetStore, ModelContainer) {
    let schema = Schema([OptimizedAssetRecord.self, TaskRunRecord.self])
    let container = try ModelContainer(
        for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
    return (OptimizedAssetStore(modelContainer: container), container)
}

// MARK: - Store

@MainActor
@Suite("Optimized asset store", .serialized)
struct OptimizedAssetStoreTests {

    @Test("A recorded original, and the copy that replaced it, both count as already optimized")
    func replacementIsNeverRecompressed() async throws {
        let (store, _) = try inMemoryStore()
        #expect(!(await store.isOptimized(assetIdentifier: "orig/1")))

        try await store.recordOptimization(
            assetIdentifier: "orig/1", originalSize: 10_000, optimizedSize: 4_000,
            compressionType: .jpeg, backupPath: "/backup/IMG.sami.json",
            replacementIdentifier: "copy/1", backupVerified: true)

        #expect(await store.isOptimized(assetIdentifier: "orig/1"))
        let identifiers = try await store.getOptimizedIdentifiers()
        #expect(identifiers == ["orig/1", "copy/1"], "the next scan must skip the copy too")

        let record = try #require(try await store.getOptimizationRecord(for: "orig/1"))
        #expect(record.replacementLocalIdentifier == "copy/1")
        #expect(record.backupVerified)
        #expect(record.backupPath == "/backup/IMG.sami.json")
        #expect(record.compressionType == MediaResourceType.jpeg.rawValue)
        #expect(record.bytesSaved == 6_000)
        #expect(abs(record.compressionRatio - 0.4) < 0.0001)

        let byCopy = try #require(try await store.record(forReplacement: "copy/1"))
        #expect(byCopy.assetLocalIdentifier == "orig/1")
        #expect(try await store.record(forReplacement: "nope") == nil)
    }

    @Test("Recording the same original again replaces its record instead of adding a second")
    func rerecordReplaces() async throws {
        let (store, _) = try inMemoryStore()
        try await store.recordOptimization(
            assetIdentifier: "a", originalSize: 100, optimizedSize: 90, compressionType: .jpeg,
            replacementIdentifier: "a-copy-1", backupVerified: false)
        try await store.recordOptimization(
            assetIdentifier: "a", originalSize: 100, optimizedSize: 50, compressionType: .jpeg,
            replacementIdentifier: "a-copy-2", backupVerified: true)

        #expect(try await store.getAllRecords().count == 1)
        let record = try #require(await store.getRecord(for: "a"))
        #expect(record.optimizedSize == 50)
        #expect(record.replacementLocalIdentifier == "a-copy-2")
        #expect(try await store.getOptimizedIdentifiers() == ["a", "a-copy-2"])
    }

    @Test("Only originals whose backup was verified are offered for deletion")
    func verifiedBackupIdentifiers() async throws {
        let (store, _) = try inMemoryStore()
        try await store.recordOptimization(
            assetIdentifier: "verified", originalSize: 10, optimizedSize: 5, compressionType: .jpeg,
            backupPath: "/b/1.sami.json", replacementIdentifier: "c1", backupVerified: true)
        try await store.recordOptimization(
            assetIdentifier: "no-backup", originalSize: 10, optimizedSize: 5, compressionType: .jpeg,
            replacementIdentifier: "c2", backupVerified: false)
        try await store.recordOptimization(
            assetIdentifier: "not-smaller", originalSize: 10, optimizedSize: 10, compressionType: .heif)

        #expect(try await store.verifiedBackupIdentifiers() == ["verified"])
    }

    @Test("A restored original is kept out of later runs without counting as a saving")
    func markHandled() async throws {
        let (store, _) = try inMemoryStore()
        try await store.recordOptimization(
            assetIdentifier: "x", originalSize: 900, optimizedSize: 300, compressionType: .jpeg,
            replacementIdentifier: "x-copy", backupVerified: true)

        try await store.markHandled(assetIdentifier: "x", size: 900)

        let record = try #require(await store.getRecord(for: "x"))
        #expect(record.bytesSaved == 0)
        #expect(record.compressionType == "Restored")
        #expect(!record.backupVerified, "a restored original is not up for deletion")
        #expect(try await store.verifiedBackupIdentifiers().isEmpty)
        #expect(await store.isOptimized(assetIdentifier: "x"))
    }

    @Test("Removing a record makes the asset eligible again; clearing removes all")
    func deleteAndClear() async throws {
        let (store, _) = try inMemoryStore()
        for id in ["1", "2", "3"] {
            try await store.recordOptimization(
                assetIdentifier: id, originalSize: 10, optimizedSize: 5, compressionType: .png)
        }
        try await store.removeOptimizationRecord(for: "2")
        #expect(!(await store.isOptimized(assetIdentifier: "2")))
        #expect(try await store.getOptimizedIdentifiers() == ["1", "3"])

        try await store.clearAllRecords()
        #expect(try await store.getAllRecords().isEmpty)
    }

    @Test("Run history is kept per task, newest first, and trimmed to the last 100")
    func runHistory() async throws {
        let (store, _) = try inMemoryStore()
        let task = UUID()
        let other = UUID()
        for index in 0..<102 {
            try await store.recordTaskRun(
                taskId: index.isMultiple(of: 2) ? task : other, taskName: "Run \(index)",
                totalAssets: index, successfulOptimizations: index, failedOptimizations: 0,
                totalOriginalSize: 1_000, totalOptimizedSize: 400, duration: 65)
        }

        let all = try await store.getAllRunHistory()
        #expect(all.count == 100)
        #expect(all.map(\.runDate) == all.map(\.runDate).sorted(by: >))
        let mine = try await store.getRunHistory(for: task)
        #expect(mine.allSatisfy { $0.taskId == task })
        #expect(mine.count + (try await store.getRunHistory(for: other)).count == 100)
        let newest = try #require(all.first)
        #expect(newest.totalSavings == 600)
        #expect(newest.formattedDuration.contains("1"))
    }
}

// MARK: - Pipeline Live Photo guards

@MainActor
@Suite("Photos pipeline — Live Photo guards", .serialized)
struct PipelineLivePhotoGuardTests {

    private static func pipeline(
        _ handling: LivePhotoHandling, archive: PhotoArchive?, store: OptimizedAssetStore
    ) -> PhotoLibraryPipeline {
        PhotoLibraryPipeline(
            settings: OptimizationSettings(), livePhotoHandling: handling, archive: archive,
            photosService: PhotosService(), imageOptimizer: ImageOptimizer(),
            videoOptimizer: VideoOptimizer(), store: store, allowsVideoEncoding: true)
    }

    /// A Live Photo as the scan describes it. The guards run before the
    /// library is asked for anything, so a bare PHAsset stands in.
    private static func livePhoto(id: String = "live/\(UUID().uuidString)") -> MediaAsset {
        MediaAsset(
            id: id, phAsset: PHAsset(), resourceType: .heif, fileSize: 4_000_000,
            fileName: "IMG_LIVE.HEIC", creationDate: Date(timeIntervalSince1970: 1_600_000_000),
            isFavorite: false, isInAlbum: false, isLivePhoto: true)
    }

    @Test("A new task leaves Live Photos alone")
    func defaultIsLeaveAlone() {
        #expect(TaskOptimizationConfig().livePhotoHandling == .skip)
        #expect(TaskDefinition(name: "New").optimizationConfig.livePhotoHandling == .skip)
    }

    @Test("Leave alone: nothing is replaced or queued, and the next run skips it")
    func leaveAloneChangesNothing() async throws {
        let (store, _) = try inMemoryStore()
        let asset = Self.livePhoto()

        let outcome = try await Self.pipeline(.skip, archive: nil, store: store).process(asset) { _, _ in }

        #expect(outcome.queuedOriginal == nil)
        #expect(!outcome.backupVerified)
        #expect(outcome.result.optimizedSize == outcome.result.originalSize)
        #expect(outcome.result.backupPath == nil)
        #expect(await store.isOptimized(assetIdentifier: asset.id))
        #expect(try await store.verifiedBackupIdentifiers().isEmpty)
    }

    @Test("Keep still only is refused without a backup, with nothing recorded")
    func stillOnlyNeedsBackup() async throws {
        let (store, _) = try inMemoryStore()
        let asset = Self.livePhoto()

        await #expect {
            _ = try await Self.pipeline(.stillOnly, archive: nil, store: store).process(asset) { _, _ in }
        } throws: { error in
            guard case .stillOnlyNeedsBackup = error as? PhotoLibraryPipeline.PipelineError else { return false }
            return true
        }
        #expect(!(await store.isOptimized(assetIdentifier: asset.id)), "a refusal must not mark it done")
    }

    @Test("A background run defers a Live Photo it would re-encode")
    func backgroundDefersLive() async throws {
        let (store, _) = try inMemoryStore()
        let pipeline = PhotoLibraryPipeline(
            settings: OptimizationSettings(), livePhotoHandling: .keepLive, archive: nil,
            photosService: PhotosService(), imageOptimizer: ImageOptimizer(),
            videoOptimizer: VideoOptimizer(), store: store, allowsVideoEncoding: false)

        await #expect {
            _ = try await pipeline.process(Self.livePhoto()) { _, _ in }
        } throws: { error in
            guard case .deferredToForeground = error as? PhotoLibraryPipeline.PipelineError else { return false }
            return true
        }
    }
}

// MARK: - Restore

@Suite("Archive restore — hermetic")
struct ArchiveRestoreHermeticTests {

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// A one-photo archive: the photo, its preview and a manifest whose
    /// checksum is that of `recorded`.
    private static func archive(photo: Data, recorded: Data) throws -> (root: URL, day: URL) {
        let root = try MediaFixtures.directory("restore")
        let day = root.appendingPathComponent("2020/09/13", isDirectory: true)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        try photo.write(to: day.appendingPathComponent("IMG_7.JPG"))
        try Data("preview".utf8).write(to: day.appendingPathComponent("IMG_7.sami.jpg"))
        let manifest = """
        {"version":1,"archivedAt":"2026-10-04T12:00:00Z","original":{"localIdentifier":"orig-7"},
         "kind":"photo","creationDate":"2020-09-13T12:26:40Z","isFavorite":true,"isHidden":false,
         "pixelWidth":10,"pixelHeight":10,"duration":0,"albums":[],"thumbnail":"IMG_7.sami.jpg",
         "files":[{"role":"photo","name":"IMG_7.JPG","originalFilename":"IMG_7.JPG",
                   "uniformTypeIdentifier":"public.jpeg","size":\(recorded.count),"sha256":"\(sha256(recorded))"}]}
        """
        try Data(manifest.utf8).write(to: day.appendingPathComponent("IMG_7.sami.json"))
        return (root, day)
    }

    @Test("The preview a manifest names is not offered as a photo of its own")
    func previewIsNotAnItem() throws {
        let bytes = Data(repeating: 3, count: 64)
        let (root, _) = try Self.archive(photo: bytes, recorded: bytes)
        defer { try? FileManager.default.removeItem(at: root) }

        let items = try ArchiveCatalog.scan(root: root)

        #expect(items.count == 1)
        let item = try #require(items.first)
        #expect(item.thumbnailURL.lastPathComponent == "IMG_7.sami.jpg")
        #expect(item.primaryURL.lastPathComponent == "IMG_7.JPG")
        #expect(item.size == 64)
        #expect(item.manifest?.isFavorite == true)
        #expect(!item.isRAW)
        #expect(!item.hasEdits)
    }

    @Test("A backup that changed since it was written is refused before anything is restored")
    func tamperedBackupRefused() async throws {
        let original = Data((0..<4096).map { UInt8($0 % 256) })
        var tampered = original
        tampered[100] ^= 0xFF
        let (root, _) = try Self.archive(photo: tampered, recorded: original)
        defer { try? FileManager.default.removeItem(at: root) }
        let item = try #require(try ArchiveCatalog.scan(root: root).first)

        await #expect(throws: ArchiveError.verificationFailed("IMG_7.JPG")) {
            _ = try await ArchiveRestorer.restore(item, includeEdits: true)
        }
    }

    @Test("A backup missing a file it lists is refused")
    func missingFileRefused() async throws {
        let bytes = Data(repeating: 1, count: 32)
        let (root, day) = try Self.archive(photo: bytes, recorded: bytes)
        defer { try? FileManager.default.removeItem(at: root) }
        let item = try #require(try ArchiveCatalog.scan(root: root).first)
        try FileManager.default.removeItem(at: day.appendingPathComponent("IMG_7.JPG"))

        await #expect(throws: ArchiveError.missingFile("IMG_7.JPG")) {
            _ = try await ArchiveRestorer.restore(item, includeEdits: false)
        }
    }

    @Test("Media, video and RAW are told apart by extension")
    func classifiers() {
        let url = { (name: String) in URL(fileURLWithPath: "/b/\(name)") }
        for name in ["a.jpg", "a.JPG", "a.heic", "a.png", "a.dng", "a.cr2", "a.mov", "a.mp4", "a.gif"] {
            #expect(ArchiveCatalog.isMedia(url(name)), "\(name) is media")
        }
        for name in ["a.txt", "a.json", "a.pdf", "a", "a.sami-partial"] {
            #expect(!ArchiveCatalog.isMedia(url(name)), "\(name) is not media")
        }
        #expect(ArchiveCatalog.isVideo(url("a.MOV")))
        #expect(ArchiveCatalog.isVideo(url("a.mp4")))
        #expect(!ArchiveCatalog.isVideo(url("a.heic")))
        #expect(ArchiveCatalog.isRAW(url("a.dng")))
        #expect(ArchiveCatalog.isRAW(url("a.CR2")))
        #expect(!ArchiveCatalog.isRAW(url("a.jpg")))
    }

    @Test("Loose files outside a date folder are dated by the file, and videos are videos")
    func looseOutsideDateFolders() throws {
        let root = try MediaFixtures.directory("restore-loose")
        defer { try? FileManager.default.removeItem(at: root) }
        let other = root.appendingPathComponent("Imported", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("v".utf8).write(to: other.appendingPathComponent("CLIP.MOV"))
        try Data("p".utf8).write(to: other.appendingPathComponent("A.JPG"))
        try Data("p2".utf8).write(to: other.appendingPathComponent("A.PNG"))

        let items = try ArchiveCatalog.scan(root: root)

        #expect(items.count == 3, "two stills sharing a name are not a Live Photo pair")
        let clip = try #require(items.first { $0.displayName == "CLIP.MOV" })
        #expect(clip.kind == .video)
        #expect(clip.videoURL?.lastPathComponent == "CLIP.MOV")
        #expect(items.filter { $0.kind == .photo }.count == 2)
        #expect(items.allSatisfy { $0.date != nil })
    }
}
