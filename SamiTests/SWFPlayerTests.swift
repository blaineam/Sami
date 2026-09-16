import AVFoundation
import Foundation
import Testing
@testable import Sami

#if os(macOS)
import AppKit
#endif

/// The Flash player's sizes, its file boundary, and — on a Mac, where a
/// window can be put behind everything — a real recording read back.
@MainActor
@Suite("Flash player", .serialized)
struct SWFPlayerTests {

    @Test("recording sizes are the movie scaled, even, and within the encoder's limit")
    func sizes() {
        typealias R = SWFPlayerSession.Resolution
        #expect(R.original.pixelSize(forStageWidth: 550, height: 400) == (550, 400))
        #expect(R.double.pixelSize(forStageWidth: 550, height: 400) == (1100, 800))
        #expect(R.quadruple.pixelSize(forStageWidth: 550, height: 400) == (2200, 1600))
        // Fit 4K: height is the limit for a 4:3 stage.
        #expect(R.fourK.pixelSize(forStageWidth: 550, height: 400) == (2970, 2160))
        #expect(R.fourK.pixelSize(forStageWidth: 1600, height: 900) == (3840, 2160))
        // Odd stage sizes still come out even.
        #expect(R.triple.pixelSize(forStageWidth: 333, height: 111) == (998, 332))
        // 4× of a large stage is held to 4096 wide.
        let big = R.quadruple.pixelSize(forStageWidth: 1280, height: 720)
        #expect(big.width <= 4096 && big.height <= 2304)
    }

    @Test("the player serves the runtime directory and nothing outside it")
    func boundary() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("swf-boundary-\(UUID().uuidString)", isDirectory: true)
        let runtime = root.appendingPathComponent("ruffle", isDirectory: true)
        try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("ruffle-other"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("x".utf8).write(to: runtime.appendingPathComponent("ruffle.js"))

        #expect(SWFPlayerSchemeHandler.resolve("ruffle.js", in: runtime) != nil)
        #expect(SWFPlayerSchemeHandler.resolve("../ruffle-other/x", in: runtime) == nil)
        #expect(SWFPlayerSchemeHandler.resolve("../../../etc/passwd", in: runtime) == nil)
        #expect(SWFPlayerSchemeHandler.resolve("/etc/passwd", in: runtime) == nil)
        #expect(SWFPlayerSchemeHandler.resolve("", in: runtime) == nil)
        #expect(SWFPlayerSchemeHandler.mimeType(for: "wasm") == "application/wasm")
    }

    #if os(macOS)
    @Test("a movie is recorded at the chosen size, with sound, while the speakers are muted",
          .timeLimit(.minutes(2)))
    func records() async throws {
        let directory = try MediaFixtures.temporaryDirectory("swf-player")
        defer { try? FileManager.default.removeItem(at: directory) }
        let movie = directory.appendingPathComponent("square.swf")
        try SWFFixtures.movingSquare(frameCount: 24).write(to: movie)

        let session = SWFPlayerSession(staging: directory.appendingPathComponent("session"))
        defer { session.discard() }
        session.resolution = .double
        session.speakersOn = false
        await session.open(movie)
        let webView = try #require(session.webView)

        // Composited but never seen, and never focused.
        let window = NSWindow(
            contentRect: CGRect(x: -30_000, y: -30_000, width: 480, height: 360),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(webView)
        webView.frame = CGRect(x: 0, y: 0, width: 480, height: 360)
        window.orderBack(nil)
        defer { webView.removeFromSuperview(); window.orderOut(nil) }

        try await wait(for: "the movie to play", session) { $0.phase == .playing }
        let drawing = try #require(session.drawingSize)
        #expect(abs(drawing.width - 320) <= 2, "Ruffle drew at \(drawing), not at the chosen 2×")

        // A tone through the page's own audio, standing in for a movie's sound:
        // it goes through the same patched connection Ruffle's does.
        session.evaluate("""
            (function () {
              const context = new AudioContext();
              const tone = context.createOscillator();
              tone.connect(context.destination);
              tone.start();
              context.resume();
            })();
            """)
        try await Task.sleep(for: .milliseconds(300))

        session.record()
        try await wait(for: "recording to start", session) { $0.phase == .recording }
        try await Task.sleep(for: .milliseconds(800))
        session.pause()
        #expect(session.phase == .paused)
        try await Task.sleep(for: .milliseconds(400))
        session.resume()
        try await Task.sleep(for: .milliseconds(800))
        session.stop()
        try await wait(for: "the recording to finish", session) { $0.recording != nil }

        let recording = try #require(session.recording)
        #expect(recording.bytes > 0)
        #expect(recording.hasAudio, "the tapped sound was not added to the recording")
        #expect(recording.seconds > 1.2 && recording.seconds < 2.5, "\(recording.seconds)")

        let asset = AVURLAsset(url: recording.url)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let size = try await video.load(.naturalSize)
        #expect(abs(Int(size.width) - 320) <= 2 && abs(Int(size.height) - 240) <= 2, "\(size)")
        #expect(!(try await asset.loadTracks(withMediaType: .audio)).isEmpty,
                "the file has no sound although the speakers were only muted")

        // What Convert does with it next. A recording from the web view is
        // not shaped like a camera's file — variable frame timing, a
        // fragmented layout — and has to go through every codec anyway.
        // Off screen, WebKit composites the canvas once, so this recording
        // holds very few frames; a window someone is looking at gives a full
        // sequence. What is checked here is that conversion keeps whatever
        // the recording has.
        let sourceFrames = try await Self.frameCount(recording.url)
        #expect(sourceFrames >= 1)
        for codec in [VideoCodec.av1, .hevc, .h264] {
            var settings = OptimizationSettings()
            settings.videoCodec = codec
            settings.autoVideoQuality = false
            settings.videoQuality = 0.7
            settings.maxVideoResolution = .uhd4k
            let out = directory.appendingPathComponent("out-\(codec)", isDirectory: true)
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            do {
                let converted = try await VideoOptimizer().optimizeVideo(
                    at: recording.url, settings: settings, outputDirectory: out)
                let tracks = try await AVURLAsset(url: converted).loadTracks(withMediaType: .video)
                #expect(!tracks.isEmpty, "\(codec): no video in \(converted.lastPathComponent)")
                let frames = try await Self.frameCount(converted)
                #expect(frames >= sourceFrames, "\(codec): \(frames) frames from \(sourceFrames)")
            } catch {
                Issue.record("\(codec) conversion of a recording failed: \(error)")
            }
        }
    }

    private static func frameCount(_ url: URL) async throws -> Int {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return 0 }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        reader.startReading()
        var count = 0
        while let sample = output.copyNextSampleBuffer() {
            count += CMSampleBufferGetNumSamples(sample)
        }
        return count
    }

    private func wait(
        for what: String, _ session: SWFPlayerSession, timeout: Duration = .seconds(30),
        until condition: (SWFPlayerSession) -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition(session) {
            if case .failed(let reason) = session.phase {
                Issue.record("failed waiting for \(what): \(reason)")
                throw CancellationError()
            }
            guard ContinuousClock.now < deadline else {
                Issue.record("timed out waiting for \(what); phase is \(session.phase)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
    #endif
}
