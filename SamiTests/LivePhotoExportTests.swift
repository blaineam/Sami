//
//  LivePhotoExportTests.swift
//  SamiTests
//
//  Getting a Live Photo back out, and the screen that drives it.
//
//  `exportComponents(of: PHAsset)` needs a real photo library holding a real
//  Live Photo, which a test process does not have and cannot honestly fake —
//  `PHAsset` and `PHAssetResource` have no public initialisers. So the part
//  that makes the decisions takes resources through a protocol, and these
//  tests hand it files on disk. What is left untested is the wrapper that
//  fetches the asset and calls `PHAssetResourceManager`.
//

import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Sami

/// A resource that is a file on disk.
private struct FileResource: LivePhotoResource {
    var kind: LivePhotoResourceKind
    var originalFilename: String
    var source: URL?

    func write(to url: URL) async throws {
        guard let source else {
            // What an iCloud resource that never downloaded looks like: a
            // write that "succeeds" and leaves nothing useful behind.
            FileManager.default.createFile(atPath: url.path, contents: Data())
            return
        }
        try FileManager.default.copyItem(at: source, to: url)
    }
}

@Suite("Live Photo export")
struct LivePhotoExportTests {

    // MARK: - Fixtures

    private static func image(shade: Double) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: 160, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue))
        context.setFillColor(CGColor(red: shade, green: 1 - shade, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
        return try #require(context.makeImage())
    }

    private static func still(
        named name: String = "still.heic", type: UTType = .heic, shade: Double = 0.3,
        in directory: URL
    ) throws -> URL {
        let url = directory.appendingPathComponent(name)
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try image(shade: shade), nil)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    private static func animation(frames: Int = 6, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent("animation.gif")
        let decoded = try (0..<frames).map {
            AnimatedImage.Frame(image: try image(shade: Double($0) / Double(frames)), delay: 0.1)
        }
        try AnimatedImage.encode(decoded, to: url, format: .gif)
        return url
    }

    /// A genuine pair, the way the library would store one.
    private static func pair(in directory: URL) async throws -> LivePhotoService.Pair {
        let still = try still(in: directory)
        let video = try await MediaFixtures.clip(
            named: "clip.mov", seconds: 1.5, withAudio: false, in: directory)
        return try await LivePhotoService.makePair(
            still: still, video: video,
            into: directory.appendingPathComponent("pair", isDirectory: true))
    }

    private static func resources(for pair: LivePhotoService.Pair) -> [any LivePhotoResource] {
        [
            FileResource(kind: .photo, originalFilename: "IMG_0001.HEIC", source: pair.still),
            FileResource(kind: .pairedVideo, originalFilename: "IMG_0001.MOV", source: pair.video),
        ]
    }

    // MARK: - Pair construction, checked on the files

    @Test("both halves carry the same identifier, and the video the still-image-time track")
    func bothHalvesAreMarked() async throws {
        let directory = try MediaFixtures.temporaryDirectory("live")
        defer { try? FileManager.default.removeItem(at: directory) }

        let pair = try await Self.pair(in: directory)
        #expect(LivePhotoService.contentIdentifier(ofStill: pair.still) == pair.identifier)
        #expect(await LivePhotoService.contentIdentifier(ofVideo: pair.video) == pair.identifier)
        #expect(await LivePhotoService.hasStillImageTimeTrack(pair.video))
        #expect(await LivePhotoService.isValidPair(pair))
    }

    @Test("an ordinary still and clip carry neither mark")
    func plainFilesAreUnmarked() async throws {
        let directory = try MediaFixtures.temporaryDirectory("live")
        defer { try? FileManager.default.removeItem(at: directory) }

        let still = try Self.still(in: directory)
        let video = try await MediaFixtures.clip(named: "plain.mov", seconds: 1, in: directory)
        #expect(LivePhotoService.contentIdentifier(ofStill: still) == nil)
        #expect(await LivePhotoService.contentIdentifier(ofVideo: video) == nil)
        #expect(await !LivePhotoService.hasStillImageTimeTrack(video))
        #expect(await !LivePhotoService.isValidPair(
            .init(still: still, video: video, identifier: "none")))
    }

    @Test("a given identifier is the one written")
    func honoursIdentifier() async throws {
        let directory = try MediaFixtures.temporaryDirectory("live")
        defer { try? FileManager.default.removeItem(at: directory) }

        let still = try Self.still(in: directory)
        let video = try await MediaFixtures.clip(named: "clip.mov", seconds: 1.5, in: directory)
        let identifier = "5A1B2C3D-0000-4000-8000-000000000001"
        let pair = try await LivePhotoService.makePair(
            still: still, video: video,
            into: directory.appendingPathComponent("pair"), identifier: identifier)

        #expect(pair.identifier == identifier)
        #expect(LivePhotoService.contentIdentifier(ofStill: pair.still) == identifier)
        #expect(await LivePhotoService.contentIdentifier(ofVideo: pair.video) == identifier)
        // Sound came across in the remux.
        #expect(try await AVURLAsset(url: pair.video).loadTracks(withMediaType: .audio).count == 1)
    }

    @Test("a JPEG still stays a JPEG, and is named like one")
    func keepsStillFormat() async throws {
        let directory = try MediaFixtures.temporaryDirectory("live")
        defer { try? FileManager.default.removeItem(at: directory) }

        let still = try Self.still(named: "photo.jpg", type: .jpeg, in: directory)
        let video = try await MediaFixtures.clip(named: "clip.mov", seconds: 1.5, in: directory)
        let pair = try await LivePhotoService.makePair(
            still: still, video: video, into: directory.appendingPathComponent("pair"))

        #expect(["jpeg", "jpg"].contains(pair.still.pathExtension))
        let source = try #require(CGImageSourceCreateWithURL(pair.still as CFURL, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
        #expect(await LivePhotoService.isValidPair(pair))
    }

    @Test("an animated pair's video carries the identifier too")
    func animatedPairIsMarked() async throws {
        let directory = try MediaFixtures.temporaryDirectory("live")
        defer { try? FileManager.default.removeItem(at: directory) }

        let pair = try await LivePhotoService.makePair(
            fromAnimated: try Self.animation(in: directory),
            into: directory.appendingPathComponent("pair"))
        #expect(await LivePhotoService.contentIdentifier(ofVideo: pair.video) == pair.identifier)
        #expect(LivePhotoService.contentIdentifier(ofStill: pair.still) == pair.identifier)
    }

    @Test("saving refuses a pair the system does not accept, before touching the library")
    func saveVerifiedRefusesMismatch() async throws {
        let directory = try MediaFixtures.temporaryDirectory("live")
        defer { try? FileManager.default.removeItem(at: directory) }

        let still = try Self.still(in: directory)
        let video = try await MediaFixtures.clip(named: "clip.mov", seconds: 1.5, in: directory)
        let stillOut = directory.appendingPathComponent("a.heic")
        let videoOut = directory.appendingPathComponent("b.mov")
        try LivePhotoService.writeStill(copying: still, to: stillOut, identifier: "one")
        try await LivePhotoService.writeVideo(copying: video, to: videoOut, identifier: "two")

        await #expect(throws: LivePhotoService.Failure.notAPair) {
            try await LivePhotoService.saveVerified(
                .init(still: stillOut, video: videoOut, identifier: "one"))
        }
        #expect(LivePhotoService.Failure.notAPair.errorDescription?.contains("nothing was saved") == true)
    }

    // MARK: - Resources to files

    @Test("a Live Photo's resources come out as a pair the system still accepts")
    func exportsAValidPair() async throws {
        let directory = try MediaFixtures.temporaryDirectory("live")
        defer { try? FileManager.default.removeItem(at: directory) }
        let pair = try await Self.pair(in: directory)
        let out = directory.appendingPathComponent("export", isDirectory: true)

        let exported = try await LivePhotoService.exportComponents(
            from: Self.resources(for: pair), named: "ABC-123/L0/001", into: out)

        #expect(exported.still.lastPathComponent == "ABC-123-L0-001.heic")
        #expect(exported.video.lastPathComponent == "ABC-123-L0-001.mov")
        #expect(exported.identifier == pair.identifier)
        #expect(try Data(contentsOf: exported.still) == Data(contentsOf: pair.still))
        #expect(try Data(contentsOf: exported.video) == Data(contentsOf: pair.video))
        #expect(await LivePhotoService.hasStillImageTimeTrack(exported.video))
        #expect(await LivePhotoService.isValidPair(exported))
    }

    @Test("the originals are preferred over edited full-size versions")
    func prefersOriginals() async throws {
        let directory = try MediaFixtures.temporaryDirectory("live")
        defer { try? FileManager.default.removeItem(at: directory) }
        let pair = try await Self.pair(in: directory)
        let edited = try Self.still(named: "edited.heic", shade: 0.9, in: directory)

        // Edited versions listed first, so order alone would pick them.
        let resources: [any LivePhotoResource] = [
            FileResource(kind: .fullSizePhoto, originalFilename: "FullSizeRender.heic", source: edited),
            FileResource(kind: .fullSizePairedVideo, originalFilename: "FullSizeRender.mov", source: pair.video),
            FileResource(kind: .other, originalFilename: "Adjustments.plist", source: nil),
        ] + Self.resources(for: pair)

        let exported = try await LivePhotoService.exportComponents(
            from: resources, named: "x", into: directory.appendingPathComponent("export"))
        #expect(try Data(contentsOf: exported.still) == Data(contentsOf: pair.still))
    }

    @Test("edited versions are used when there are no originals")
    func fallsBackToFullSize() async throws {
        let directory = try MediaFixtures.temporaryDirectory("live")
        defer { try? FileManager.default.removeItem(at: directory) }
        let pair = try await Self.pair(in: directory)

        let resources: [any LivePhotoResource] = [
            FileResource(kind: .fullSizePhoto, originalFilename: "FullSizeRender.jpg", source: pair.still),
            FileResource(kind: .fullSizePairedVideo, originalFilename: "", source: pair.video),
        ]
        let exported = try await LivePhotoService.exportComponents(
            from: resources, named: "x", into: directory.appendingPathComponent("export"))
        // The name's extension, lower-cased, and a default when there is none.
        #expect(exported.still.pathExtension == "jpg")
        #expect(exported.video.pathExtension == "mov")
        #expect(exported.identifier == pair.identifier)
    }

    @Test("two halves with the same extension do not overwrite each other")
    func avoidsCollisions() async throws {
        let directory = try MediaFixtures.temporaryDirectory("live")
        defer { try? FileManager.default.removeItem(at: directory) }
        let pair = try await Self.pair(in: directory)

        let resources: [any LivePhotoResource] = [
            FileResource(kind: .photo, originalFilename: "a.dat", source: pair.still),
            FileResource(kind: .pairedVideo, originalFilename: "b.dat", source: pair.video),
        ]
        let exported = try await LivePhotoService.exportComponents(
            from: resources, named: "same", into: directory.appendingPathComponent("export"))
        #expect(exported.still != exported.video)
        #expect(FileManager.default.fileExists(atPath: exported.still.path))
        #expect(FileManager.default.fileExists(atPath: exported.video.path))
    }

    @Test("a missing half is not a Live Photo", arguments: [
        LivePhotoResourceKind.photo, .pairedVideo,
    ])
    func refusesAHalf(only kind: LivePhotoResourceKind) async throws {
        let directory = try MediaFixtures.temporaryDirectory("live")
        defer { try? FileManager.default.removeItem(at: directory) }
        let pair = try await Self.pair(in: directory)
        let resources = Self.resources(for: pair).filter { $0.kind == kind }

        await #expect(throws: LivePhotoService.Failure.notALivePhoto) {
            try await LivePhotoService.exportComponents(
                from: resources, named: "x", into: directory.appendingPathComponent("export"))
        }
    }

    @Test("a resource that writes nothing is an error in words, not an empty file")
    func refusesEmptyResource() async throws {
        let directory = try MediaFixtures.temporaryDirectory("live")
        defer { try? FileManager.default.removeItem(at: directory) }
        let pair = try await Self.pair(in: directory)
        let out = directory.appendingPathComponent("export", isDirectory: true)

        let resources: [any LivePhotoResource] = [
            FileResource(kind: .photo, originalFilename: "IMG_0002.HEIC", source: pair.still),
            FileResource(kind: .pairedVideo, originalFilename: "IMG_0002.MOV", source: nil),
        ]
        do {
            try await LivePhotoService.exportComponents(from: resources, named: "x", into: out)
            Issue.record("an empty video was accepted")
        } catch let failure as LivePhotoService.Failure {
            #expect(failure == .resourceUnavailable("IMG_0002.MOV"))
            #expect(failure.errorDescription?.contains("IMG_0002.MOV") == true)
        }
        #expect(!FileManager.default.fileExists(atPath: out.appendingPathComponent("x.mov").path))
    }

    // MARK: - What to take out

    @Test("each product gives the files it names")
    func deliverables() async throws {
        let directory = try MediaFixtures.temporaryDirectory("live")
        defer { try? FileManager.default.removeItem(at: directory) }
        let pair = try await Self.pair(in: directory)
        let out = directory.appendingPathComponent("out", isDirectory: true)

        #expect(try await LivePhotoService.deliverables(from: pair, product: .still, into: out)
                == [pair.still])
        #expect(try await LivePhotoService.deliverables(from: pair, product: .video, into: out)
                == [pair.video])
        #expect(try await LivePhotoService.deliverables(from: pair, product: .both, into: out)
                == [pair.still, pair.video])

        let animated = try await LivePhotoService.deliverables(
            from: pair, product: .animated(.apng, longestEdge: 80), into: out)
        let file = try #require(animated.first)
        #expect(animated.count == 1)
        #expect(file.pathExtension == "png")
        #expect(AnimatedImage.frameCount(of: file) > 10)
        let frame = try #require(try AnimatedImage.decode(file).first)
        #expect(max(frame.image.width, frame.image.height) <= 80)
    }

    @Test("an animation survives the library round trip: in as a Live Photo, out as an animation")
    func animatedRoundTripThroughExport() async throws {
        let directory = try MediaFixtures.temporaryDirectory("live")
        defer { try? FileManager.default.removeItem(at: directory) }

        let made = try await LivePhotoService.makePair(
            fromAnimated: try Self.animation(frames: 8, in: directory),
            into: directory.appendingPathComponent("made"), stillFrameIndex: 3)
        #expect(await LivePhotoService.isValidPair(made))

        let exported = try await LivePhotoService.exportComponents(
            from: Self.resources(for: made), named: "round",
            into: directory.appendingPathComponent("export"))
        #expect(exported.identifier == made.identifier)
        #expect(await LivePhotoService.isValidPair(exported))

        let back = try await LivePhotoService.deliverables(
            from: exported, product: .animated(.gif, longestEdge: 480),
            into: directory.appendingPathComponent("back"))
        let gif = try #require(back.first)
        #expect(AnimatedImage.isAnimated(gif))
        #expect(AnimatedImage.frameCount(of: gif) > 1)
    }
}

// MARK: - The screen's model

@MainActor
@Suite("Live Photo studio")
struct LivePhotoStudioTests {

    private func studio(in directory: URL) -> LivePhotoStudio {
        LivePhotoStudio(staging: directory.appendingPathComponent("staging", isDirectory: true))
    }

    @Test("picked files are copied into staging, and the originals left alone")
    func stagesCopies() async throws {
        let directory = try MediaFixtures.temporaryDirectory("studio")
        defer { try? FileManager.default.removeItem(at: directory) }
        let video = try await MediaFixtures.clip(named: "clip.mov", seconds: 1.5, in: directory)
        let model = studio(in: directory)

        await model.chooseVideo(video)
        let staged = try #require(model.pendingVideo)
        #expect(staged != video)
        #expect(staged.path.hasPrefix(model.staging.path))
        #expect(FileManager.default.fileExists(atPath: video.path))
        #expect(!model.canMakeFromHalves, "a video alone is not enough")
        #expect(model.messages.isEmpty)
    }

    @Test("a single-frame image is refused as soon as it is picked, in words")
    func refusesStillAnimation() async throws {
        let directory = try MediaFixtures.temporaryDirectory("studio")
        defer { try? FileManager.default.removeItem(at: directory) }
        let single = directory.appendingPathComponent("one.gif")
        let context = try #require(CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        try AnimatedImage.encode(
            [AnimatedImage.Frame(image: try #require(context.makeImage()), delay: 0.1)],
            to: single, format: .gif)
        let model = studio(in: directory)

        await model.chooseAnimation(single)
        #expect(model.pendingFrameCount == 1)
        #expect(!model.canMakeFromAnimation)
        #expect(model.messages.last?.isFailure == true)
        #expect(model.messages.last?.text.contains("only one frame") == true)
    }

    @Test("a real animation offers its frames for the still")
    func offersFrames() async throws {
        let directory = try MediaFixtures.temporaryDirectory("studio")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("anim.gif")
        let context = try #require(CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        try AnimatedImage.encode(
            Array(repeating: AnimatedImage.Frame(image: image, delay: 0.1), count: 5),
            to: url, format: .gif)
        let model = studio(in: directory)

        await model.chooseAnimation(url)
        #expect(model.pendingFrameCount == 5)
        #expect(model.canMakeFromAnimation)
    }

    @Test("videos become animations, and a bad file is reported by name")
    func animatesFiles() async throws {
        let directory = try MediaFixtures.temporaryDirectory("studio")
        defer { try? FileManager.default.removeItem(at: directory) }
        let video = try await MediaFixtures.clip(named: "IMG_0003.mov", seconds: 1.5, in: directory)
        let broken = directory.appendingPathComponent("broken.mov")
        try Data("not a video".utf8).write(to: broken)
        let model = studio(in: directory)
        model.animatedFormat = .gif
        model.longestEdge = 120

        await model.animate([video, broken])

        #expect(model.results.map(\.lastPathComponent) == ["IMG_0003.gif"])
        #expect(model.results.allSatisfy { AnimatedImage.isAnimated($0) })
        #expect(model.messages.count == 2)
        #expect(model.messages[0].isFailure == false)
        #expect(model.messages[1].isFailure)
        #expect(model.messages[1].text.hasPrefix("broken.mov:"))
        #expect(!model.isWorking)

        model.discard()
        #expect(model.results.isEmpty)
    }

    @Test("the output choice maps onto what the service makes")
    func productMapping() {
        let model = LivePhotoStudio()
        model.output = .both
        #expect(model.product == .both)
        model.output = .animated
        model.animatedFormat = .heics
        model.longestEdge = 320
        #expect(model.product == .animated(.heics, longestEdge: 320))
    }
}
