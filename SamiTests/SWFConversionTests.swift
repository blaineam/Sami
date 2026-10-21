//
//  SWFConversionTests.swift
//  SamiTests
//
//  Flash movies: extracting what is inside them, and recording them playing.
//
//  Every movie here is synthesised by SWFFixtures. The capture test plays one
//  for real, through Ruffle in a web view, inside the app host — which has a
//  window, which is what WebKit wants before it will draw.
//

import CoreGraphics
import Foundation
import ImageIO
import Lathe
import LatheSWF
import LatheSWFRender
import Testing
import UniformTypeIdentifiers

@testable import Sami

@Suite("SWF")
@MainActor
struct SWFConversionTests {

    private func write(_ data: Data, named name: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    // MARK: - The file type

    @Test("a .swf resolves to the Flash type Sami declares, not a dynamic one")
    func swfTypeIsDeclared() throws {
        let type = SWFConversion.contentType
        #expect(type.identifier == "com.adobe.shockwave-flash")
        #expect(type.conforms(to: .data))
        let byExtension = try #require(UTType(filenameExtension: "swf"))
        #expect(!byExtension.isDynamic, "\(byExtension.identifier)")
        #expect(byExtension.conforms(to: type))
    }

    @Test("Ruffle ships inside the app")
    func ruffleIsBundled() throws {
        let runtime = try #require(RuffleRuntime.bundled)
        #expect(runtime.isInstalled)
        #expect(runtime.directory.path.contains("Sami.app"), "\(runtime.directory.path)")
        #expect(AcknowledgementsView.components.contains { $0.id == "ruffle" })
    }

    // MARK: - Extract

    /// Picked, staged, extracted, and reported — the screen's own path.
    @Test("extracting a movie with media gives a folder of the files, and says what was skipped")
    func extractionEndToEnd() async throws {
        let picked = try MediaFixtures.temporaryDirectory("swf-picked")
        let staging = try MediaFixtures.temporaryDirectory("swf-staging")
        defer {
            try? FileManager.default.removeItem(at: picked)
            try? FileManager.default.removeItem(at: staging)
        }
        let movie = try write(SWFFixtures.withMedia(), named: "intro.swf", in: picked)

        let studio = SWFStudio(staging: staging)
        await studio.add([movie])
        #expect(studio.movies.count == 1)
        let header = try #require(studio.movies.first?.header)
        #expect(header.stageWidthInPixels == 160)
        // Staged, not read in place.
        #expect(studio.movies[0].url.path.hasPrefix(staging.path))

        await studio.runExtraction()

        let folder = try #require(studio.results.first)
        #expect(folder.path.hasPrefix(staging.path), "nothing may be written beside the picked file")
        #expect(try FileManager.default.contentsOfDirectory(atPath: picked.path) == ["intro.swf"])

        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(files.contains { $0.hasSuffix(".jpg") }, "\(files)")
        #expect(files.contains { $0.hasSuffix(".wav") }, "\(files)")
        #expect(files.contains("manifest.json"))
        #expect(files.count == 3, "\(files)")

        // The JPEG is the JPEG that went in.
        let jpeg = try #require(files.first { $0.hasSuffix(".jpg") })
        #expect(try Data(contentsOf: folder.appendingPathComponent(jpeg)) == SWFFixtures.jpeg())

        let texts = studio.messages.map(\.text)
        #expect(texts.first == "intro.swf: recovered 1 image, 1 sound.", "\(texts)")
        #expect(studio.messages.first?.isFailure == false)
        #expect(texts.contains { $0.hasPrefix("Skipped, in a format Sami cannot decode") && $0.contains("ADPCM") },
                "\(texts)")
        #expect(texts.contains { $0.contains("1 vector shape") && $0.contains("Capture") }, "\(texts)")
    }

    /// The case the verdict exists for: a cartoon has nothing stored in it,
    /// and an empty folder with no word would look like a bug.
    @Test("a vector-only movie says so plainly, points at Capture, and leaves no empty folder")
    func vectorOnlyVerdict() async throws {
        let staging = try MediaFixtures.temporaryDirectory("swf-vector")
        defer { try? FileManager.default.removeItem(at: staging) }
        let movie = try write(SWFFixtures.movingSquare(), named: "cartoon.swf", in: staging)

        let extraction = try await SWFConversion.extract(movie, into: staging.appendingPathComponent("out"))
        #expect(extraction.report.verdict == .vectorOrScriptOnly)
        #expect(extraction.folder == nil)
        #expect(!FileManager.default.fileExists(
            atPath: staging.appendingPathComponent("out/cartoon media").path))
        #expect(extraction.lines == [
            "cartoon.swf has no pictures or sounds stored inside it — it is drawn with vector "
                + "shapes and/or run by script, so there is nothing to extract. Use Capture to "
                + "record it as it plays.",
        ])

        // And through the screen, as a failure-styled message with no result.
        let studio = SWFStudio(staging: staging.appendingPathComponent("studio"))
        await studio.add([movie])
        await studio.runExtraction()
        #expect(studio.results.isEmpty)
        #expect(studio.messages.count == 1)
        #expect(studio.messages.first?.isFailure == true)
        #expect(studio.messages.first?.text.contains("nothing to extract") == true)
    }

    @Test("a file that is not a movie is refused in words")
    func notAMovie() async throws {
        let staging = try MediaFixtures.temporaryDirectory("swf-junk")
        defer { try? FileManager.default.removeItem(at: staging) }
        let junk = try write(Data("not flash at all".utf8), named: "junk.swf", in: staging)
        let other = try write(Data("x".utf8), named: "notes.txt", in: staging)

        let studio = SWFStudio(staging: staging.appendingPathComponent("studio"))
        await studio.add([junk, other])
        #expect(studio.movies.count == 1)
        #expect(studio.movies.first?.header == nil)
        #expect(studio.movies.first?.problem?.isEmpty == false)
        #expect(studio.messages.map(\.text) == ["notes.txt is not a Flash movie (.swf)."])

        await studio.runExtraction()
        let last = try #require(studio.messages.last)
        #expect(last.isFailure)
        #expect(last.text.hasPrefix("junk.swf: "))
        #expect(!last.text.contains("Invalid input:"), "Lathe's log prefix leaked: \(last.text)")
    }

    // MARK: - Planning

    @Test("the plan follows the movie unless told otherwise, and caps what the file asks for")
    func planArithmetic() throws {
        let staging = try MediaFixtures.temporaryDirectory("swf-plan")
        defer { try? FileManager.default.removeItem(at: staging) }
        let movie = try write(SWFFixtures.movingSquare(width: 320, height: 180, frameRate: 12, frameCount: 36),
                              named: "plan.swf", in: staging)
        let header = try SWFCapture().header(of: movie)

        let own = SWFConversion.plan(for: header, settings: .init())
        #expect(own == .init(framesPerSecond: 12, frameCount: 36, pixelWidth: 320, pixelHeight: 180))
        #expect(own.seconds == 3)

        var settings = SWFConversion.CaptureSettings()
        settings.framesPerSecond = 24
        settings.length = .seconds(10)
        settings.longestEdge = 640
        let custom = SWFConversion.plan(for: header, settings: settings)
        #expect(custom == .init(framesPerSecond: 24, frameCount: 240, pixelWidth: 640, pixelHeight: 360))

        settings.length = .seconds(100_000)
        #expect(SWFConversion.plan(for: header, settings: settings).frameCount
                == SWFConversion.maximumFrameCount)

        #expect(SWFConversion.formatDuration(30) == "30s")
        #expect(SWFConversion.formatDuration(90) == "1:30")
    }

    // MARK: - Frozen frames

    @Test("identical frames are caught, and the refusal says why in words")
    func frozenFramesAreRefused() async throws {
        let staging = try MediaFixtures.temporaryDirectory("swf-frozen")
        defer { try? FileManager.default.removeItem(at: staging) }
        let a = staging.appendingPathComponent("a.png")
        let b = staging.appendingPathComponent("b.png")
        let c = staging.appendingPathComponent("c.png")
        try SWFFixtures.png(to: a, gray: 0.5)
        try SWFFixtures.png(to: b, gray: 0.5)
        try SWFFixtures.png(to: c, gray: 0.6)

        #expect(try await SWFConversion.allFramesIdentical([a, b]))
        #expect(try await !SWFConversion.allFramesIdentical([a, b, c]))

        let stalled = SWFConversion.Failure.frozen(
            name: "m.swf", renderingUpdatesObserved: false, frameCount: 24)
        let text = try #require(stalled.errorDescription)
        #expect(text.hasPrefix("All 24 frames captured from m.swf are the same picture, so no animation was written."))
        #expect(text.contains("never advanced"))
        let still = SWFConversion.Failure.frozen(
            name: "m.swf", renderingUpdatesObserved: true, frameCount: 24)
        #expect(still.errorDescription?.contains("longer length") == true)
    }

    // MARK: - Writers

    /// The non-animation outputs, from frames on disk — no player involved.
    @Test("frames become a video, a PDF and a comic archive")
    func framesToOtherContainers() async throws {
        let staging = try MediaFixtures.temporaryDirectory("swf-writers")
        defer { try? FileManager.default.removeItem(at: staging) }
        var urls: [URL] = []
        for index in 0..<6 {
            let url = staging.appendingPathComponent(String(format: "frame-%05d.png", index + 1))
            try SWFFixtures.png(to: url, gray: 0.1 + Double(index) * 0.1)
            urls.append(url)
        }
        let frames = FrameSequence(urls)

        for output in [SWFConversion.Output.h264, .pdf, .cbz] {
            let destination = staging.appendingPathComponent("out").appendingPathExtension(output.fileExtension)
            let written = try await SWFConversion.write(
                frames, framesPerSecond: 12, as: output, to: destination)
            let size = try FileManager.default.attributesOfItem(atPath: written.path)[.size] as? Int ?? 0
            #expect(size > 0, "\(output) wrote nothing")
            #expect(written.pathExtension == output.fileExtension)
        }
    }

    // MARK: - Capture

    /// **One real capture.** A red square crosses the stage in four steps;
    /// Ruffle plays it for a second and a half, and the GIF that comes out has
    /// to have the square in it, in more than one place.
    @Test("a moving movie is captured to a GIF whose frames differ",
          .timeLimit(.minutes(3)))
    func captureToGIF() async throws {
        let staging = try MediaFixtures.temporaryDirectory("swf-capture")
        defer { try? FileManager.default.removeItem(at: staging) }
        let movie = try write(SWFFixtures.movingSquare(), named: "square.swf", in: staging)

        var settings = SWFConversion.CaptureSettings()
        settings.output = .gif
        settings.framesPerSecond = 16
        settings.length = .seconds(1.5)

        var phases: [SWFConversion.CaptureProgress.Phase] = []
        let started = ContinuousClock.now
        let outcome = try await SWFConversion.capture(
            movie, settings: settings, into: staging.appendingPathComponent("out")
        ) { phases.append($0.phase) }
        let elapsed = ContinuousClock.now - started

        #expect(outcome.frameCount == 24)
        #expect(outcome.output.pathExtension == "gif")
        // Real time: a second and a half of movie cannot take less than that.
        #expect(elapsed >= .seconds(1.4), "\(elapsed)")
        #expect(phases.first == .starting)
        #expect(phases.contains { if case .playing = $0 { return true } else { return false } })
        #expect(phases.contains { if case .writing = $0 { return true } else { return false } })

        let source = try #require(CGImageSourceCreateWithURL(outcome.output as CFURL, nil))
        #expect(CGImageSourceGetCount(source) == 24)
        var positions: [Int] = []
        for index in 0..<CGImageSourceGetCount(source) {
            let image = try #require(CGImageSourceCreateImageAtIndex(source, index, nil))
            #expect(image.width == 160 && image.height == 120)
            if let x = SWFFixtures.squareLeftEdge(in: image) { positions.append(x) }
        }
        print("SWF capture: \(elapsed), positions \(positions), lines \(outcome.lines)")
        #expect(positions.count == 24, "the square is missing from some frames: \(positions)")
        #expect(Set(positions).count >= 3, "the square did not move: \(positions)")

        // The frames went into staging and were cleaned up; only the GIF is left.
        try await Task.sleep(for: .milliseconds(200))
        let left = try FileManager.default.contentsOfDirectory(
            atPath: staging.appendingPathComponent("out").path)
        #expect(left == ["square.gif"], "\(left)")
    }

    @Test("cancelling a capture stops it before the movie ends", .timeLimit(.minutes(3)))
    func captureCancels() async throws {
        let staging = try MediaFixtures.temporaryDirectory("swf-cancel")
        defer { try? FileManager.default.removeItem(at: staging) }
        let movie = try write(SWFFixtures.movingSquare(), named: "long.swf", in: staging)

        var settings = SWFConversion.CaptureSettings()
        settings.length = .seconds(60)
        settings.framesPerSecond = 8

        let job = Task { @MainActor in
            try await SWFConversion.capture(
                movie, settings: settings, into: staging.appendingPathComponent("out")) { _ in }
        }
        try await Task.sleep(for: .seconds(3))
        let cancelledAt = ContinuousClock.now
        job.cancel()
        let result = await job.result
        #expect(ContinuousClock.now - cancelledAt < .seconds(10))
        #expect(throws: CancellationError.self) { try result.get() }
    }

    // MARK: - Thumbnails

    @Test("the thumbnail formats offered lead with WebP and only include what this device writes")
    func thumbnailFormatsAreWritable() {
        let formats = SWFConversion.thumbnailFormats
        #expect(formats.first == .webp)
        #expect(formats.allSatisfy { EncodeSupport.shared.canEncode($0) })
    }

    @Test("thumbnail settings become Lathe's options, and 'first frame' means the start")
    func thumbnailSettingsMapToOptions() {
        var settings = SWFConversion.ThumbnailSettings()
        #expect(settings.options.format == .webp)
        #expect(settings.options.position == .seconds(1))
        settings.position = .start
        settings.longestSide = nil
        #expect(settings.options.position == .start)
        #expect(settings.options.longestSide == nil)
        #expect(settings.options.minimumDetail == 0)
        settings.skipPlainFrames = true
        settings.searchSeconds = 5
        #expect(settings.options.minimumDetail > 0)
        #expect(settings.options.searchSeconds == 5)
    }

    @Test("a batch is thumbnailed to WebP, and a file that is not a movie fails by itself",
          .timeLimit(.minutes(3)))
    func thumbnailBatch() async throws {
        let staging = try MediaFixtures.temporaryDirectory("swf-thumbs")
        defer { try? FileManager.default.removeItem(at: staging) }
        let good = try write(SWFFixtures.movingSquare(), named: "square.swf", in: staging)
        let bad = try write(Data("nope".utf8), named: "broken.swf", in: staging)

        var settings = SWFConversion.ThumbnailSettings()
        settings.longestSide = 96
        settings.position = .start

        let outcomes = try await SWFConversion.thumbnails(
            of: [good, bad], settings: settings, into: staging.appendingPathComponent("out")
        ) { _ in }

        #expect(outcomes.count == 2)
        guard case .made(let made) = outcomes[0] else {
            Issue.record("expected a thumbnail for the real movie: \(outcomes[0])")
            return
        }
        #expect(made.output.lastPathComponent == "square.webp")
        let source = try #require(CGImageSourceCreateWithURL(made.output as CFURL, nil))
        #expect(CGImageSourceGetCount(source) == 1)
        guard case .failed = outcomes[1] else {
            Issue.record("a broken file should fail on its own")
            return
        }
    }
}
