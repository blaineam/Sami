//
//  LivePhotoTests.swift
//  SamiTests
//
//  Live Photos, and the animated images they can be made from.
//
//  The assertions that matter here go through `PHLivePhoto.request`, which is
//  the only thing that will tell you a pair is not a pair. Checking that the
//  metadata this code just wrote is the metadata it meant to write proves
//  nothing: a still and a video with mismatched identifiers are written
//  successfully, saved successfully, and are simply not a Live Photo. One test
//  below deliberately builds that broken pair to prove the check can fail.
//

import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Photos
import Testing
import UniformTypeIdentifiers

@testable import Sami

@Suite("Live Photos")
struct LivePhotoTests {

    // MARK: - Fixtures

    private static func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("live-\(UUID().uuidString)", isDirectory: true)
    }

    /// A solid-colour image, built rather than checked in.
    ///
    /// Even dimensions by default: H.264 cannot encode an odd width or height,
    /// and one of the tests below exists because an animated image is under no
    /// obligation to have even ones.
    private static func makeImage(width: Int = 160, height: Int = 120, shade: Int) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        let value = Double(shade % 256) / 255.0
        context.setFillColor(CGColor(red: value, green: 1 - value, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// Frames with deliberately unequal delays, because a real animation has
    /// them and resampling to a fixed rate is one of the things under test.
    private static func makeFrames(
        count: Int = 6, width: Int = 160, height: Int = 120
    ) throws -> [AnimatedImage.Frame] {
        try (0..<count).map { index in
            let image = try #require(makeImage(width: width, height: height, shade: index * 40))
            return AnimatedImage.Frame(
                image: image, delay: index.isMultiple(of: 2) ? 0.05 : 0.1)
        }
    }

    /// An animated file on disk, in the given format.
    private static func makeAnimation(
        format: AnimatedImage.Format = .gif, count: Int = 6,
        width: Int = 160, height: Int = 120, in directory: URL
    ) throws -> URL {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("animation.\(format.fileExtension)")
        try AnimatedImage.encode(
            makeFrames(count: count, width: width, height: height),
            to: url, format: format)
        return url
    }

    /// A still image file with no identifier on it yet.
    private static func makeStill(in directory: URL) throws -> URL {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("still.heic")
        let image = try #require(makeImage(shade: 90))
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.heic.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    /// A one-and-a-half second silent clip, the length a Live Photo's video is.
    private static func makeVideo(in directory: URL) async throws -> URL {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("clip.mov")

        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 160, AVVideoHeightKey: 120,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 160,
                kCVPixelBufferHeightKey as String: 120,
            ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        for frame in 0..<45 {
            while !input.isReadyForMoreMediaData { await Task.yield() }
            let image = try #require(makeImage(shade: frame * 5))
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(
                kCFAllocatorDefault, try #require(adaptor.pixelBufferPool), &buffer)
            let pixels = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            if let context = CGContext(
                data: CVPixelBufferGetBaseAddress(pixels), width: 160, height: 120,
                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixels),
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue) {
                context.draw(image, in: CGRect(x: 0, y: 0, width: 160, height: 120))
            }
            CVPixelBufferUnlockBaseAddress(pixels, [])
            adaptor.append(pixels, withPresentationTime:
                CMTime(value: CMTimeValue(frame), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return url
    }

    // MARK: - The animated image seam

    @Test("an animated file round-trips through frames and back")
    func animationRoundTrips() throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = try Self.makeAnimation(count: 6, in: directory)
        #expect(AnimatedImage.isAnimated(url))
        #expect(AnimatedImage.frameCount(of: url) == 6)

        let frames = try AnimatedImage.decode(url)
        #expect(frames.count == 6)
        #expect(frames.allSatisfy { $0.image.width == 160 })
    }

    /// The delay is read from the *unclamped* key where there is one. Reading
    /// the clamped value turns a deliberate 0.05s frame into 0.1s and halves
    /// the speed of the animation.
    @Test("per-frame delays survive a round trip rather than being clamped")
    func delaysSurvive() throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = try Self.makeAnimation(count: 6, in: directory)
        let frames = try AnimatedImage.decode(url)

        // Written as alternating 0.05 and 0.1; both must come back distinct.
        let delays = frames.map { ($0.delay * 100).rounded() / 100 }
        #expect(delays.contains(0.05), "0.05s frames came back as \(delays)")
        #expect(delays.contains(0.1), "0.1s frames came back as \(delays)")
    }

    @Test("every writable animated format can be written and read back",
          arguments: AnimatedImage.Format.allCases)
    func everyFormatRoundTrips(format: AnimatedImage.Format) throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = try Self.makeAnimation(format: format, count: 4, in: directory)
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(AnimatedImage.frameCount(of: url) == 4,
                "\(format.label) came back with \(AnimatedImage.frameCount(of: url)) frames")
    }

    /// An APNG is a PNG. Naming it `.apng` produces a file macOS will not
    /// preview and most software will not open.
    @Test("an APNG is written with a .png extension")
    func apngUsesPNGExtension() {
        #expect(AnimatedImage.Format.apng.fileExtension == "png")
    }

    @Test("decoding can cap the longest edge")
    func decodeScalesDown() throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = try Self.makeAnimation(count: 3, width: 400, height: 300, in: directory)
        let frames = try AnimatedImage.decode(url, longestEdge: 100)

        #expect(!frames.isEmpty)
        for frame in frames {
            #expect(max(frame.image.width, frame.image.height) <= 100,
                    "a frame came back at \(frame.image.width)x\(frame.image.height)")
        }
    }

    // MARK: - Building a pair

    /// The assertion that actually means something: the system agrees these two
    /// files are one Live Photo.
    @Test("a still and a video become a pair the system accepts")
    func makesAValidPairFromStillAndVideo() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let still = try Self.makeStill(in: directory)
        let video = try await Self.makeVideo(in: directory)
        let output = directory.appendingPathComponent("pair", isDirectory: true)

        let pair = try await LivePhotoService.makePair(
            still: still, video: video, into: output)

        #expect(LivePhotoService.contentIdentifier(ofStill: pair.still) == pair.identifier)
        #expect(await LivePhotoService.contentIdentifier(ofVideo: pair.video)
                == pair.identifier)
        #expect(await LivePhotoService.hasStillImageTimeTrack(pair.video))
        #expect(await LivePhotoService.isValidPair(pair),
                "the system did not accept the pair as a Live Photo")
    }

    /// The silent failure, made loud. Two files with different identifiers are
    /// written without error, would save without error, and are not a Live
    /// Photo. If this test ever passes `isValidPair`, the check is worthless.
    @Test("a pair whose identifiers disagree is not a Live Photo")
    func mismatchedIdentifiersAreRejected() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let still = try Self.makeStill(in: directory)
        let video = try await Self.makeVideo(in: directory)

        let stillOut = directory.appendingPathComponent("mismatched.heic")
        let videoOut = directory.appendingPathComponent("mismatched.mov")
        try LivePhotoService.writeStill(
            copying: still, to: stillOut, identifier: UUID().uuidString)
        try await LivePhotoService.writeVideo(
            copying: video, to: videoOut, identifier: UUID().uuidString)

        // Both halves are individually well-formed...
        #expect(LivePhotoService.contentIdentifier(ofStill: stillOut) != nil)
        #expect(await LivePhotoService.contentIdentifier(ofVideo: videoOut) != nil)

        // ...and together they are nothing.
        let broken = LivePhotoService.Pair(
            still: stillOut, video: videoOut, identifier: "unused")
        #expect(await !LivePhotoService.isValidPair(broken),
                "mismatched identifiers were accepted as a Live Photo")
    }

    @Test("an animated image becomes a Live Photo the system accepts")
    func makesAValidPairFromAnimation() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let animation = try Self.makeAnimation(count: 8, in: directory)
        let output = directory.appendingPathComponent("pair", isDirectory: true)

        let pair = try await LivePhotoService.makePair(
            fromAnimated: animation, into: output)

        #expect(LivePhotoService.contentIdentifier(ofStill: pair.still) == pair.identifier)
        #expect(await LivePhotoService.hasStillImageTimeTrack(pair.video))
        #expect(await LivePhotoService.isValidPair(pair),
                "the system did not accept the animation's pair as a Live Photo")

        // The video is real, and roughly as long as the animation's delays add
        // up to — four frames at 0.05 and four at 0.1 is 0.6 seconds.
        let duration = try await AVURLAsset(url: pair.video).load(.duration).seconds
        #expect(duration > 0.3 && duration < 1.2,
                "expected about 0.6 seconds, got \(duration)")
    }

    /// H.264 cannot encode an odd width or height, and a GIF is under no
    /// obligation to have even ones.
    @Test("an animation with odd dimensions still produces a video")
    func handlesOddDimensions() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let animation = try Self.makeAnimation(
            count: 4, width: 101, height: 75, in: directory)
        let output = directory.appendingPathComponent("pair", isDirectory: true)

        let pair = try await LivePhotoService.makePair(
            fromAnimated: animation, into: output)

        let track = try #require(try await AVURLAsset(url: pair.video)
            .loadTracks(withMediaType: .video).first)
        let size = try await track.load(.naturalSize)
        #expect(Int(size.width) % 2 == 0 && Int(size.height) % 2 == 0,
                "video came out at \(size), which H.264 cannot encode")
    }

    /// The still should be the frame that was chosen, not always the first.
    @Test("the still can be taken from a frame other than the first")
    func choosesTheStillFrame() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let animation = try Self.makeAnimation(count: 6, in: directory)
        let first = directory.appendingPathComponent("first", isDirectory: true)
        let later = directory.appendingPathComponent("later", isDirectory: true)

        let fromFirst = try await LivePhotoService.makePair(
            fromAnimated: animation, into: first, stillFrameIndex: 0)
        let fromLater = try await LivePhotoService.makePair(
            fromAnimated: animation, into: later, stillFrameIndex: 4)

        // The frames were built in different colours, so different frames make
        // different files.
        let a = try Data(contentsOf: fromFirst.still)
        let b = try Data(contentsOf: fromLater.still)
        #expect(a != b, "frame 0 and frame 4 produced identical stills")
    }

    /// An index past the end is clamped rather than crashing.
    @Test("a still frame index beyond the animation is clamped")
    func clampsStillFrameIndex() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let animation = try Self.makeAnimation(count: 3, in: directory)
        let output = directory.appendingPathComponent("pair", isDirectory: true)

        let pair = try await LivePhotoService.makePair(
            fromAnimated: animation, into: output, stillFrameIndex: 99)
        #expect(await LivePhotoService.isValidPair(pair))
    }

    // MARK: - Back to an animated image

    @Test("a paired video becomes an animated image")
    func videoBecomesAnimation() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let video = try await Self.makeVideo(in: directory)
        let out = directory.appendingPathComponent("out.gif")

        try await LivePhotoService.animatedImage(fromVideo: video, to: out, format: .gif)

        #expect(AnimatedImage.isAnimated(out))
        // 1.5 seconds at the clip's own 30fps.
        let count = AnimatedImage.frameCount(of: out)
        #expect(count > 30 && count <= 50, "expected about 45 frames, got \(count)")
    }

    /// The frame rate is the source's unless one is given. Assuming 30fps for a
    /// clip shot at another rate speeds the result up or slows it down.
    @Test("an explicit frame rate changes how many frames come out")
    func honoursRequestedFrameRate() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let video = try await Self.makeVideo(in: directory)
        let out = directory.appendingPathComponent("slow.gif")

        try await LivePhotoService.animatedImage(
            fromVideo: video, to: out, format: .gif, frameRate: 10)

        // 1.5 seconds at ten a second.
        let count = AnimatedImage.frameCount(of: out)
        #expect(count > 10 && count <= 20, "expected about 15 frames, got \(count)")
    }

    /// The documented cap. A full-resolution GIF of a Live Photo is hundreds of
    /// megabytes, so the default matters more than most defaults do.
    @Test("the longest edge is capped, and the cap is the documented one")
    func capsTheLongestEdge() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        #expect(AnimatedImage.defaultLongestEdge == 480)

        let video = try await Self.makeVideo(in: directory)
        let out = directory.appendingPathComponent("small.gif")

        try await LivePhotoService.animatedImage(
            fromVideo: video, to: out, format: .gif, longestEdge: 64)

        let frames = try AnimatedImage.decode(out)
        let frame = try #require(frames.first)
        #expect(max(frame.image.width, frame.image.height) <= 64,
                "a frame came back at \(frame.image.width)x\(frame.image.height)")
    }

    /// The whole loop: an animation in, a Live Photo, and an animation out.
    @Test("an animation survives the trip to a Live Photo and back")
    func roundTripsThroughALivePhoto() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let animation = try Self.makeAnimation(count: 8, in: directory)
        let output = directory.appendingPathComponent("pair", isDirectory: true)
        let pair = try await LivePhotoService.makePair(
            fromAnimated: animation, into: output)
        #expect(await LivePhotoService.isValidPair(pair))

        let back = directory.appendingPathComponent("back.gif")
        try await LivePhotoService.animatedImage(
            fromVideo: pair.video, to: back, format: .gif)

        #expect(AnimatedImage.isAnimated(back))
        #expect(AnimatedImage.frameCount(of: back) > 1)
    }

    // MARK: - Refusals

    @Test("a file that is not an image cannot become a Live Photo")
    func refusesNonImages() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)

        let notAnImage = directory.appendingPathComponent("nope.gif")
        try Data("this is not an image".utf8).write(to: notAnImage)

        await #expect(throws: (any Error).self) {
            try await LivePhotoService.makePair(
                fromAnimated: notAnImage,
                into: directory.appendingPathComponent("pair", isDirectory: true))
        }
    }

    /// A single-frame "animation" is a photograph. Pairing it produces a Live
    /// Photo that saves cleanly and does nothing when pressed, which reads as a
    /// bug in the app rather than as the empty request it was.
    @Test("a single-frame image is refused rather than made into a still Live Photo")
    func refusesSingleFrameImages() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        // One frame, written through the animated encoder, so the file is a
        // perfectly valid GIF that simply does not move.
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        let single = directory.appendingPathComponent("one.gif")
        try AnimatedImage.encode(
            [try #require(Self.makeFrames(count: 1).first)], to: single, format: .gif)
        #expect(AnimatedImage.frameCount(of: single) == 1)

        await #expect(throws: LivePhotoService.Failure.self) {
            try await LivePhotoService.makePair(
                fromAnimated: single,
                into: directory.appendingPathComponent("pair", isDirectory: true))
        }
    }

    @Test("a file with no video track cannot become an animation")
    func refusesVideolessInput() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)

        let notVideo = directory.appendingPathComponent("nope.mov")
        try Data("this is not a video".utf8).write(to: notVideo)

        await #expect(throws: (any Error).self) {
            try await LivePhotoService.animatedImage(
                fromVideo: notVideo, to: directory.appendingPathComponent("x.gif"))
        }
    }
}
