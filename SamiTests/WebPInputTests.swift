//
//  WebPInputTests.swift
//  SamiTests
//
//  WebP as something Sami takes in, not only something it writes.
//
//  What "optimize a WebP" means is pinned here: it stays WebP, it is kept only
//  when smaller, and an animated one is left exactly as it was — this build
//  can write WebP one frame at a time and no more.
//

import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Sami

@Suite("WebP input")
struct WebPInputTests {

    private func frames(_ count: Int, width: Int = 96, height: Int = 64) throws -> [CGImage] {
        try (0..<count).map { try MediaFixtures.image(width: width, height: height, seed: $0 + 1) }
    }

    // MARK: - Recognised everywhere

    @Test("WebP is an image everywhere a type is decided")
    @MainActor func recognised() throws {
        #expect(MediaResourceType.from(uniformTypeIdentifier: UTType.webP.identifier) == .webp)
        #expect(MediaResourceType.from(uniformTypeIdentifier: "com.example.webp-ish") == .webp)
        #expect(MediaResourceType.webp.canOptimize)
        #expect(MediaResourceType.webp.isImage)

        #expect(MediaTypes.isImage(URL(fileURLWithPath: "/x/a.WEBP")))
        #expect(MediaTypes.mayAnimate(URL(fileURLWithPath: "/x/a.webp")))
        #expect(MediaTypes.acceptedExtensions.contains("webp"))
        #expect(MediaTypes.importTypes.contains(.webP))
        #expect(MediaTypes.scannableImageTypes.contains(.webP))
        // Ahead of the generic image type, so a drop loads it as itself.
        let importTypes = MediaTypes.importTypes
        let webp = try #require(importTypes.firstIndex(of: .webP))
        let image = try #require(importTypes.firstIndex(of: .image))
        #expect(webp < image)
    }

    @Test("a WebP file on disk is classified as WebP")
    @MainActor func fileAssetIsWebP() async throws {
        let directory = try MediaFixtures.directory("webp-asset")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("still.webp")
        try await WebPFixtures.still(try frames(1)[0]).write(to: url)

        #expect(try FileAsset(url: url).resourceType == .webp)
    }

    @Test("a camera-roll WebP goes back to Photos, other WebPs to Files")
    func deliveryPolicy() {
        #expect(OutputDestinationPolicy.destination(filename: "IMG_1234.webp", sourceURL: nil) == .photosLibrary)
        #expect(OutputDestinationPolicy.destination(filename: "banner.webp", sourceURL: nil) == .files)
    }

    // MARK: - What optimizing one does

    @Test("a still WebP is re-encoded as a smaller WebP of the same size")
    func stillStaysWebP() async throws {
        // Noise at full quality: plenty for a quality-0.5 encode to save.
        let source = try await WebPFixtures.still(
            try MediaFixtures.noise(width: 400, height: 300, seed: 3), quality: 1.0)
        var settings = OptimizationSettings()
        settings.imageQuality = 0.5
        // A HEIF preference does not turn a WebP into HEIF.
        settings.rawOutputFormat = .heifMax

        let output = try await ImageOptimizer().optimize(
            data: source, sourceType: .webp, settings: settings)

        #expect(output.fileExtension == "webp")
        #expect(output.format == .webp)
        #expect(output.data.count < source.count)
        let image = try #require(CGImageSourceCreateWithData(output.data as CFData, nil))
        #expect(CGImageSourceGetType(image) as String? == UTType.webP.identifier)
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == 400)
        #expect(properties[kCGImagePropertyPixelHeight] as? Int == 300)
    }

    /// It used to come back byte for byte, because nothing in the build could
    /// write an animated WebP. Lathe can now, so it is re-encoded — and the
    /// thing that must not happen is it being flattened to one frame.
    @Test("an animated WebP stays animated, with its timing, when re-encoded")
    func animatedStaysAnimated() async throws {
        let source = try await WebPFixtures.animated(try frames(4), durationMs: 100)
        let decoded = try #require(CGImageSourceCreateWithData(source as CFData, nil))
        #expect(CGImageSourceGetCount(decoded) == 4, "the fixture should hold four frames")

        var settings = OptimizationSettings()
        settings.imageQuality = 0.5
        let output = try await ImageOptimizer().optimize(
            data: source, sourceType: .webp, settings: settings)

        #expect(output.fileExtension == "webp")
        let written = try #require(CGImageSourceCreateWithData(output.data as CFData, nil))
        #expect(CGImageSourceGetType(written) as String? == "org.webmproject.webp")
        #expect(CGImageSourceGetCount(written) == 4, "the animation lost frames")
        let delays = (0..<CGImageSourceGetCount(written)).compactMap { index -> Double? in
            let frame = CGImageSourceCopyPropertiesAtIndex(written, index, nil) as? [CFString: Any]
            let webp = frame?[kCGImagePropertyWebPDictionary] as? [CFString: Any]
            return webp?[kCGImagePropertyWebPUnclampedDelayTime] as? Double
                ?? webp?[kCGImagePropertyWebPDelayTime] as? Double
        }
        #expect(delays.count == 4)
        #expect(delays.allSatisfy { abs($0 - 0.1) < 0.005 }, "delays: \(delays)")
    }

    @Test("a folder optimization keeps a WebP a .webp")
    @MainActor func folderOptimizationKeepsExtension() async throws {
        let directory = try MediaFixtures.directory("webp-folder")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("photo.webp")
        try await WebPFixtures.still(
            try MediaFixtures.noise(width: 400, height: 300, seed: 5), quality: 1.0).write(to: url)
        let before = try #require(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize)

        var settings = OptimizationSettings()
        settings.imageQuality = 0.5
        settings.createBackup = false
        let result = try await FolderService().optimizeFileInPlace(
            at: url, settings: settings,
            imageOptimizer: ImageOptimizer(), videoOptimizer: VideoOptimizer(),
            pdfOptimizer: PDFOptimizer(), backupService: nil,
            parentFolderAccessed: true)

        #expect(result.success)
        #expect(result.resourceType == .webp)
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(!FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("photo.heic").path))
        let after = try #require(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(after < before)
    }

    @Test("the Shortcuts optimizer names a WebP .webp, still or animated")
    @MainActor func shortcutsPath() async throws {
        var settings = OptimizationSettings()
        settings.imageQuality = 0.5
        let still = try await WebPFixtures.still(
            try MediaFixtures.noise(width: 400, height: 300, seed: 7), quality: 1.0)
        let optimizer = SamiOnTheFlyOptimizer()

        let out = try await optimizer.optimize(data: still, filename: "hero.webp", settings: settings)
        #expect(out.filename == "hero (optimized).webp")
        #expect(out.data.count < still.count)

        // An animation is re-encoded rather than declined — and whatever
        // happens, it must not come back as fewer frames than it went in.
        let animated = try await WebPFixtures.animated(try frames(3), durationMs: 80)
        do {
            let result = try await optimizer.optimize(
                data: animated, filename: "loop.webp", settings: settings)
            #expect(result.filename == "loop (optimized).webp")
            #expect(result.data.count < animated.count)
            let decoded = try #require(CGImageSourceCreateWithData(result.data as CFData, nil))
            #expect(CGImageSourceGetCount(decoded) == 3)
        } catch SamiIntentError.alreadyOptimized {
            // Legitimate when the re-encode would not have been smaller.
        }
    }

    // MARK: - Animated WebP where frames matter

    @Test("an animated WebP comes apart into its frames and delays")
    func animatedDecodes() async throws {
        let directory = try MediaFixtures.directory("webp-anim")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("loop.webp")
        try await WebPFixtures.animated(try frames(5), durationMs: 120).write(to: url)

        #expect(AnimatedImage.isAnimated(url))
        #expect(AnimatedImage.frameCount(of: url) == 5)
        let decoded = try AnimatedImage.decode(url)
        #expect(decoded.count == 5)
        #expect(decoded.allSatisfy { abs($0.delay - 0.12) < 0.005 }, "delays: \(decoded.map(\.delay))")
    }

    @Test("an animated WebP becomes a GIF with the same frames and timing")
    func animatedWebPToGIF() async throws {
        let directory = try MediaFixtures.directory("webp-gif")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("loop.webp")
        try await WebPFixtures.animated(try frames(6), durationMs: 150).write(to: url)

        var options = FrameComposition.Options()
        options.output = .gif
        options.timing = .keepSource(fallback: 0.5)
        options.longestEdge = nil
        let outcome = try await FrameComposition.compose(
            [url], into: directory.appendingPathComponent("out"), name: "loop", options: options)

        #expect(outcome.url.pathExtension == "gif")
        let back = try MediaFixtures.animation(at: outcome.url)
        #expect(back.frames == 6)
        #expect(abs(back.duration - 0.9) < 0.02, "duration \(back.duration)")
    }
}
