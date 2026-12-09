//
//  ShareIntakeTests.swift
//  SamiTests
//
//  Media shared into Sami, from the share sheet's inbox to a saved result.
//

import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Sami

private func scratch() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("share-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// A noisy still, which re-encodes much smaller from a lossless container.
private func writeStill(_ url: URL, type: UTType, side: Int = 256) throws {
    let context = try #require(CGContext(
        data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    for x in 0..<side {
        context.setFillColor(red: CGFloat(x) / CGFloat(side), green: 0.4, blue: 0.6, alpha: 1)
        context.fill(CGRect(x: x, y: 0, width: 1, height: side))
    }
    let destination = try #require(CGImageDestinationCreateWithURL(
        url as CFURL, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    #expect(CGImageDestinationFinalize(destination))
}

private let rawFixture = ProcessInfo.processInfo.environment["SAMI_RAW_FIXTURE"]

@Suite("Quick optimizer")
struct QuickOptimizerTests {

    @Test("every accepted extension has a pipeline or says why not", arguments: MediaTypes.acceptedExtensions.sorted())
    func everyAcceptedTypeIsClassified(ext: String) {
        #expect(QuickOptimizer.kind(of: URL(fileURLWithPath: "/tmp/file.\(ext)")) != .unsupported)
    }

    @Test("camera RAW files are RAW, whatever their case",
          arguments: ["cr3", "CR3", "dng", "DNG", "nef", "arw", "raf", "pef", "srw", "3fr"])
    func rawIsRecognised(ext: String) {
        let url = URL(fileURLWithPath: "/tmp/IMG_1.\(ext)")
        #expect(QuickOptimizer.kind(of: url) == .raw)
        #expect(MediaTypes.isAccepted(url))
    }

    @Test("an unreadable RAW fails out loud and is left in place")
    func brokenRAWThrows() async throws {
        let file = try scratch().appendingPathComponent("broken.cr3")
        try Data(repeating: 7, count: 4096).write(to: file)
        await #expect(throws: (any Error).self) {
            _ = try await QuickOptimizer.optimize(file, settings: OptimizationSettings())
        }
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("audio in an optimize run says to use Convert")
    func audioSaysWhy() async throws {
        let file = try scratch().appendingPathComponent("song.wav")
        try Data(count: 128).write(to: file)
        await #expect(throws: QuickOptimizer.Failure.audioNeedsConvert) {
            _ = try await QuickOptimizer.optimize(file, settings: OptimizationSettings())
        }
    }

    @Test("a renamed result exists at the URL returned, and never lands on another file")
    func renamedOutputsDoNotCollide() async throws {
        let directory = try scratch()
        let tiff = directory.appendingPathComponent("shot.tiff")
        try writeStill(tiff, type: .tiff)
        let neighbour = directory.appendingPathComponent("shot.heic")
        try Data("someone else's".utf8).write(to: neighbour)

        let outcome = try await QuickOptimizer.optimize(tiff, settings: OptimizationSettings())

        guard case .optimized(let output, let originalSize, let newSize) = outcome else {
            Issue.record("expected a smaller file, got \(outcome)")
            return
        }
        #expect(output.lastPathComponent == "shot 2.heic")
        #expect(newSize < originalSize)
        #expect(FileManager.default.fileExists(atPath: output.path))
        #expect(!FileManager.default.fileExists(atPath: tiff.path))
        #expect(try Data(contentsOf: neighbour) == Data("someone else's".utf8))
    }

    /// The report this suite exists for: a camera RAW was accepted, then
    /// dropped without a word. Needs a real one:
    /// `TEST_RUNNER_SAMI_RAW_FIXTURE=/path/to/IMG.cr3 xcodebuild test …`
    @Test("a real camera RAW comes out smaller, full size, in the chosen format",
          .enabled(if: rawFixture != nil), arguments: [OutputFormat.heifMax, .jpeg])
    func realRAWIsCompressed(format: OutputFormat) async throws {
        let source = URL(fileURLWithPath: try #require(rawFixture))
        let file = try scratch().appendingPathComponent(source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: file)
        var settings = OptimizationSettings()
        settings.rawOutputFormat = format

        let outcome = try await QuickOptimizer.optimize(file, settings: settings)

        guard case .optimized(let output, let originalSize, let newSize) = outcome else {
            Issue.record("RAW was not compressed: \(outcome)")
            return
        }
        #expect(output.pathExtension == format.fileExtension)
        #expect(newSize < originalSize / 2)
        let image = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any])
        let width = try #require(properties[kCGImagePropertyPixelWidth] as? Int)
        #expect(width > 3000, "a preview-sized result would mean the RAW was not developed")
        let exif = try #require(properties[kCGImagePropertyExifDictionary] as? [CFString: Any])
        #expect(exif[kCGImagePropertyExifDateTimeOriginal] != nil)
    }
}

@Suite("Share inbox")
struct ShareInboxTests {

    @Test("a batch appears only once finished, with same-named files kept apart")
    func roundTrip() throws {
        let inbox = ShareInbox(root: try scratch())
        let source = try scratch().appendingPathComponent("IMG_1.dng")
        try Data("raw".utf8).write(to: source)
        let batch = try inbox.makeBatchDirectory()
        let first = try ShareInbox.add(source, named: "IMG_1.dng", to: batch)
        let second = try ShareInbox.add(source, named: "IMG_1.dng", to: batch)
        #expect(inbox.pendingBatches().isEmpty)

        try inbox.finish(batch, files: [first, second])

        let pending = inbox.pendingBatches()
        #expect(pending.count == 1)
        #expect(pending[0].files.map(\.lastPathComponent) == ["IMG_1.dng", "IMG_1 2.dng"])
        inbox.remove(pending[0])
        #expect(inbox.pendingBatches().isEmpty)
    }

    @Test("names cannot leave the batch or hide in it")
    func namesAreContained() throws {
        let inbox = ShareInbox(root: try scratch())
        let source = try scratch().appendingPathComponent("a")
        try Data("a".utf8).write(to: source)
        let batch = try inbox.makeBatchDirectory()
        #expect(try ShareInbox.add(source, named: "../../.escape.jpg", to: batch) == "escape.jpg")
        try inbox.finish(batch, files: ["escape.jpg", "../outside", "..", ".", "", "link.jpg"])
        try FileManager.default.createSymbolicLink(
            at: batch.appendingPathComponent("link.jpg"), withDestinationURL: source)
        #expect(inbox.pendingBatches()[0].files.map(\.lastPathComponent) == ["escape.jpg"])
    }

    @Test("an unfinished batch is cleared only once it is old")
    func abandonedBatches() throws {
        let inbox = ShareInbox(root: try scratch())
        let batch = try inbox.makeBatchDirectory()
        _ = inbox.pendingBatches()
        #expect(FileManager.default.fileExists(atPath: batch.path))
        _ = inbox.pendingBatches(now: Date().addingTimeInterval(2 * 24 * 60 * 60))
        #expect(!FileManager.default.fileExists(atPath: batch.path))
    }

    @MainActor
    @Test("shared files open a quick task and leave the inbox")
    func importOpensQuickTask() throws {
        let inbox = ShareInbox(root: try scratch())
        let source = try scratch().appendingPathComponent("IMG_1.CR3")
        try Data("raw".utf8).write(to: source)
        let batch = try inbox.makeBatchDirectory()
        try inbox.finish(batch, files: [try ShareInbox.add(source, named: "IMG_1.CR3", to: batch)])
        let state = AppState()

        state.importSharedItems(from: inbox)

        #expect(state.showingQuickTask)
        #expect(state.temporaryFiles.map(\.lastPathComponent) == ["IMG_1.CR3"])
        #expect(inbox.pendingBatches().isEmpty)
    }

    @MainActor
    @Test("an open quick task is not replaced; the share waits")
    func importWaitsForOpenTask() throws {
        let inbox = ShareInbox(root: try scratch())
        let batch = try inbox.makeBatchDirectory()
        try inbox.finish(batch, files: [])
        let state = AppState()
        state.showingQuickTask = true

        state.importSharedItems(from: inbox)

        #expect(inbox.pendingBatches().count == 1)
    }
}

#if os(iOS)
@Suite("Share extension's choice of representation")
struct SharedItemTypeTests {
    @Test("a RAW is taken over the JPEG offered beside it")
    func rawWins() {
        #expect(SharedItem.preferredType(among: ["public.jpeg", "com.canon.cr3-raw-image"])
                == "com.canon.cr3-raw-image")
        #expect(SharedItem.preferredType(among: ["public.heic", "com.adobe.raw-image"])
                == "com.adobe.raw-image")
    }

    @Test("movies, Live Photos, audio, PDFs and plain files each get a form")
    func otherForms() {
        #expect(SharedItem.preferredType(among: ["public.file-url", "com.apple.quicktime-movie"])
                == "com.apple.quicktime-movie")
        #expect(SharedItem.preferredType(
            among: ["com.apple.live-photo", "public.heic", "com.apple.quicktime-movie"]) == "public.heic")
        #expect(SharedItem.preferredType(among: ["public.mp3"]) == "public.mp3")
        #expect(SharedItem.preferredType(among: ["com.adobe.pdf"]) == "com.adobe.pdf")
        #expect(SharedItem.preferredType(among: ["public.data"]) == "public.data")
        #expect(SharedItem.preferredType(among: ["public.file-url"]) == nil)
    }

    @Test("a lent file without an extension gets one from its type")
    func filenames() {
        #expect(SharedItem.filename(lent: "IMG.CR3", suggested: "x", typeIdentifier: "public.jpeg") == "IMG.CR3")
        #expect(SharedItem.filename(lent: "abc", suggested: "Screenshot", typeIdentifier: "public.png")
                == "Screenshot.png")
    }
}
#endif

@Suite("Save destinations")
struct QuickSaveTests {

    @Test("Photos gets pictures and videos it can hold, not documents or sound")
    func photosEligibility() {
        for name in ["a.heic", "a.jpg", "a.avif", "a.webp", "a.cr3", "a.mov", "a.mp4"] {
            #expect(QuickSave.canAddToPhotos(URL(fileURLWithPath: "/tmp/\(name)")), "\(name)")
        }
        for name in ["a.pdf", "a.m4a", "a.mkv", "a.txt"] {
            #expect(!QuickSave.canAddToPhotos(URL(fileURLWithPath: "/tmp/\(name)")), "\(name)")
        }
    }

    @Test("saving into a folder never overwrites what is there")
    func folderCopyKeepsExisting() throws {
        let source = try scratch().appendingPathComponent("a.heic")
        try Data("new".utf8).write(to: source)
        let folder = try scratch()
        try Data("old".utf8).write(to: folder.appendingPathComponent("a.heic"))

        #expect(QuickSave.copy([source], into: folder) == 1)

        #expect(try Data(contentsOf: folder.appendingPathComponent("a.heic")) == Data("old".utf8))
        #expect(try Data(contentsOf: folder.appendingPathComponent("a 2.heic")) == Data("new".utf8))
    }
}
