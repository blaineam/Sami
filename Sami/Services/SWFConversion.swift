import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
// The umbrella covers the frame writers. The two SWF products are not in it,
// by Lathe's design — each is a separate decision to link — so they are named.
import Lathe
import LatheCore
import LatheSWF
import LatheSWFRender
// Named because Sami has a `VideoCodec` of its own, for its settings UI.
import LatheVideo

/// Flash movies, in the two ways anything useful can come out of one.
///
/// # Two jobs that look like one
///
/// **Extract** walks the file and copies out the pictures and sounds somebody
/// put into it — JPEGs, PNGs, MP3s — at their original quality. Nothing is
/// played and nothing in the file is run. It is also the job that can come back
/// empty-handed for a perfectly good movie: a cartoon drawn in Flash is vector
/// shapes, and there is no file inside it to copy. The report says so, in
/// words, rather than producing an empty folder (see ``describe(_:)``).
///
/// **Capture** plays the movie with Ruffle inside a web view and records what
/// it draws, then hands the frames to the same writers the rest of Sami uses.
/// It is the only way to get the cartoon, and it costs what playback costs:
/// **real time**. A thirty-second movie takes thirty seconds, whatever the
/// machine, because the player runs against the wall clock.
///
/// # Isolation
///
/// This target defaults to the main actor. Everything that reads or writes a
/// file here is `nonisolated`; ``capture(_:settings:into:progress:)`` is the one
/// member on the main actor, because `WKWebView` has to be — and its waiting is
/// all `await`, so the interface keeps drawing while a movie plays. See
/// ``LatheMetadata`` for why the distinction matters.
enum SWFConversion {

    // MARK: - The file type

    /// `.swf`, as a type the file pickers can filter on.
    ///
    /// The system does not declare one — on current macOS and iOS a `.swf`
    /// resolves only to a dynamic `dyn.` type — so Sami imports Adobe's
    /// historical identifier in its Info.plist, and this resolves to that.
    nonisolated static let identifier = "com.adobe.shockwave-flash"

    nonisolated static var contentType: UTType {
        UTType(identifier) ?? UTType(importedAs: identifier, conformingTo: .data)
    }

    /// Whether a URL names a Flash movie, by extension — the only thing a
    /// picked URL reliably carries before it is opened.
    nonisolated static func isMovie(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "swf"
    }

    // MARK: - Staging

    /// Copies a picked movie into `directory`, holding the sandbox grant only
    /// for the copy.
    ///
    /// Both jobs read the staged copy rather than the user's file. Capture has
    /// to: the web view asks for the movie whenever the player gets round to
    /// it, long after a scoped grant around one call has ended.
    nonisolated static func stage(_ url: URL, into directory: URL) async throws -> URL {
        try await LatheMetadata.withAccess(to: url) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let destination = directory.appendingPathComponent(url.lastPathComponent)
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: url, to: destination)
            return destination
        }
    }

    /// Version, stage, frame rate and length — read from the first bytes.
    nonisolated static func header(of url: URL) async throws -> SWFHeader {
        try SWFCapture().header(of: url)
    }

    /// One line about a movie, for the list of picked files.
    nonisolated static func headerSummary(_ header: SWFHeader) -> String {
        let seconds = Double(header.frameCount) / max(header.frameRate, 0.1)
        return "\(header.stageWidthInPixels)×\(header.stageHeightInPixels), "
            + "\(header.frameCount) frame\(header.frameCount == 1 ? "" : "s") at "
            + "\(formatRate(header.frameRate)) fps (\(formatDuration(seconds)) per loop)"
    }

    // MARK: - Extract

    struct Extraction: Sendable {
        let report: SWFCaptureReport
        /// The folder the media went into, or nil when nothing was recovered —
        /// in which case nothing is left on disk either.
        let folder: URL?
        /// What happened, as sentences. The first is the verdict.
        let lines: [String]
        var recoveredSomething: Bool { report.verdict == .mediaRecovered }
    }

    /// Copies the embedded media out of `swf` into a new folder in
    /// `directory`, named after the movie.
    ///
    /// A folder that would hold only the manifest is removed again: handing
    /// somebody a folder with nothing in it is the silent failure this screen
    /// exists not to have.
    nonisolated static func extract(_ swf: URL, into directory: URL) async throws -> Extraction {
        let folder = directory.appendingPathComponent(
            swf.deletingPathExtension().lastPathComponent + " media", isDirectory: true)
        if FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder)
        }
        let report = try SWFCapture().extract(swf, to: folder)
        let kept: URL?
        if report.assets.isEmpty {
            try? FileManager.default.removeItem(at: folder)
            kept = nil
        } else {
            kept = folder
        }
        return Extraction(report: report, folder: kept, lines: describe(report))
    }

    /// The report, in sentences somebody who has never heard of a tag can act on.
    ///
    /// The verdict comes first and never reads as a bare "nothing found": a
    /// movie with no media inside it is almost always a vector cartoon, and the
    /// next step for that is Capture, which this says.
    nonisolated static func describe(_ report: SWFCaptureReport) -> [String] {
        let name = report.source
        var lines: [String] = []

        switch report.verdict {
        case .mediaRecovered:
            lines.append("\(name): recovered \(countPhrase(report)).")
        case .vectorOrScriptOnly:
            lines.append("\(name) has no pictures or sounds stored inside it — it is drawn "
                         + "with vector shapes and/or run by script, so there is nothing to "
                         + "extract. Use Capture to record it as it plays.")
        case .mediaFoundButUnrecoverable:
            lines.append("\(name) does contain media, but only in formats Sami cannot decode, "
                         + "so nothing was extracted. Capture can still record the movie as it "
                         + "plays.")
        case .unrecognizedContent:
            lines.append("\(name) is mostly made of data the Flash specification does not "
                         + "describe, so nothing was extracted.")
        case .empty:
            lines.append("\(name) is a valid Flash file with essentially nothing in it.")
        }

        if report.verdict == .mediaRecovered {
            let sources = report.assets.filter {
                if case .image(_, _, let source, _) = $0.content { return !source.isVerbatimCopy }
                return false
            }.count
            if sources > 0 {
                lines.append("\(sources) image\(sources == 1 ? " was" : "s were") stored in "
                             + "Flash's own pixel format and written as PNG; the rest are "
                             + "the original files.")
            }
        }

        // What was left behind, grouped by reason. Scripts and shapes are
        // expected in almost every movie and are said once, briefly; codecs
        // that could not be decoded are named, because that is media the
        // person might have wanted.
        let byReason = Dictionary(grouping: report.omissions, by: \.reason)
        if let undecodable = byReason[.codecNotDecodable], !undecodable.isEmpty {
            let names = undecodable.map { omission in
                omission.detail.map { "\(omission.what) (\($0))" } ?? omission.what
            }
            lines.append("Skipped, in a format Sami cannot decode: "
                         + names.joined(separator: ", ") + ".")
        }
        if let malformed = byReason[.malformed], !malformed.isEmpty {
            let count = malformed.reduce(0) { $0 + $1.count }
            lines.append("Skipped \(count) damaged item\(count == 1 ? "" : "s").")
        }
        if report.verdict == .mediaRecovered {
            let vector = byReason[.vectorArtwork]?.reduce(0) { $0 + $1.count } ?? 0
            let script = byReason[.script]?.reduce(0) { $0 + $1.count } ?? 0
            if vector + script > 0 {
                var parts: [String] = []
                if vector > 0 { parts.append("\(vector) vector shape or text item\(vector == 1 ? "" : "s")") }
                if script > 0 { parts.append("\(script) script block\(script == 1 ? "" : "s")") }
                lines.append("Not extractable, and left in the movie: "
                             + parts.joined(separator: " and ")
                             + ". Capture records those as they are drawn.")
            }
        }
        return lines
    }

    nonisolated private static func countPhrase(_ report: SWFCaptureReport) -> String {
        var parts: [String] = []
        let images = report.imageCount, sounds = report.soundCount, files = report.binaryDataCount
        if images > 0 { parts.append("\(images) image\(images == 1 ? "" : "s")") }
        if sounds > 0 { parts.append("\(sounds) sound\(sounds == 1 ? "" : "s")") }
        if files > 0 { parts.append("\(files) embedded file\(files == 1 ? "" : "s")") }
        return parts.isEmpty ? "nothing" : parts.joined(separator: ", ")
    }

    // MARK: - Capture settings

    /// What a capture is written as.
    enum Output: String, CaseIterable, Identifiable, Sendable {
        case gif, apng, heics, webp, h264, hevc, pdf, cbz

        nonisolated var id: String { rawValue }

        nonisolated var label: String {
            switch self {
            case .gif: return "GIF"
            case .apng: return String(localized: "Animated PNG")
            case .heics: return "HEIC Sequence"
            case .webp: return String(localized: "Animated WebP")
            case .h264: return String(localized: "Video (H.264)")
            case .hevc: return String(localized: "Video (HEVC)")
            case .pdf: return "PDF (a page per frame)"
            case .cbz: return String(localized: "Comic Archive (CBZ)")
            }
        }

        nonisolated var fileExtension: String {
            switch self {
            case .gif: return "gif"
            // An APNG is a PNG; see `AnimatedImage.Format.fileExtension`.
            case .apng: return "png"
            case .heics: return "heics"
            case .webp: return "webp"
            case .h264, .hevc: return "mp4"
            case .pdf: return "pdf"
            case .cbz: return "cbz"
            }
        }

        nonisolated var animatedFormat: ImageFormat? {
            switch self {
            case .gif: return .gif
            case .apng: return .png
            case .heics: return .heics
            case .webp: return .webp
            default: return nil
            }
        }

        /// Whether this system can write it. Probed, not assumed: HEICS and
        /// animated WebP depend on the OS and on what is linked.
        nonisolated var isAvailable: Bool {
            guard let format = animatedFormat else { return true }
            return EncodeSupport.shared.canEncodeAnimated(format)
        }

        nonisolated static var available: [Output] { allCases.filter(\.isAvailable) }

        /// Documents take every frame as a page, which for a long movie is a
        /// very long document; the UI says so.
        nonisolated var isDocument: Bool { self == .pdf || self == .cbz }
    }

    /// How much of the movie to record.
    ///
    /// There is no "until it ends": a Flash movie loops by default, and a
    /// scripted one may have no end at all.
    enum Length: Hashable, Sendable {
        /// One pass through the main timeline, as the file declares it.
        case timeline
        case seconds(Double)
    }

    struct CaptureSettings: Equatable, Sendable {
        var output: Output = .gif
        var length: Length = .timeline
        /// Nil records at the movie's own rate.
        var framesPerSecond: Double?
        /// Nil records at the movie's stage size.
        var longestEdge: Int?
    }

    /// The numbers a capture will actually use, worked out before it starts
    /// so the screen can say how long it will take.
    struct Plan: Equatable, Sendable {
        let framesPerSecond: Double
        let frameCount: Int
        let pixelWidth: Int
        let pixelHeight: Int
        var seconds: Double { Double(frameCount) / framesPerSecond }
    }

    /// The most frames a capture will record, whatever the file declares.
    /// Twenty minutes at 30 fps — Lathe's own ceiling.
    nonisolated static let maximumFrameCount = 36_000

    /// The same arithmetic Lathe applies, so the estimate and the job agree.
    nonisolated static func plan(for header: SWFHeader, settings: CaptureSettings) -> Plan {
        let movieRate = min(max(header.frameRate, 0.1), 240)
        let rate = min(max(settings.framesPerSecond ?? movieRate, 0.1), 240)

        let requested: Int
        switch settings.length {
        case .timeline:
            requested = max(1, Int((Double(header.frameCount) / movieRate * rate).rounded()))
        case .seconds(let seconds):
            requested = max(1, Int((max(seconds, 0.1) * rate).rounded()))
        }

        let (width, height) = scaledSize(
            width: header.stageWidthInPixels, height: header.stageHeightInPixels,
            longestEdge: settings.longestEdge)
        return Plan(framesPerSecond: rate, frameCount: min(requested, maximumFrameCount),
                    pixelWidth: width, pixelHeight: height)
    }

    /// The stage scaled so its longer side is `longestEdge`, aspect kept.
    /// Scales up as well as down: this is a vector renderer, so a larger
    /// canvas is genuinely sharper rather than enlarged.
    nonisolated static func scaledSize(width: Int, height: Int, longestEdge: Int?) -> (Int, Int) {
        let width = min(max(width, 1), 8192), height = min(max(height, 1), 8192)
        guard let longestEdge, longestEdge > 0 else { return (width, height) }
        let scale = Double(min(longestEdge, 8192)) / Double(max(width, height))
        return (max(1, Int((Double(width) * scale).rounded())),
                max(1, Int((Double(height) * scale).rounded())))
    }

    // MARK: - Capture

    struct CaptureProgress: Sendable, Equatable {
        enum Phase: Sendable, Equatable {
            case starting
            case playing(framesCaptured: Int, of: Int)
            case checking
            case writing(fraction: Double)
        }
        let phase: Phase
    }

    struct CaptureOutcome: Sendable {
        let output: URL
        let frameCount: Int
        let framesPerSecond: Double
        /// Sentences for the results list: what was written, plus anything the
        /// person should know about how the capture went.
        let lines: [String]
    }

    enum Failure: LocalizedError, Equatable {
        case cannotRender(String)
        /// Every captured frame was the same picture.
        case frozen(name: String, renderingUpdatesObserved: Bool, frameCount: Int)
        case unavailable(Output)

        var errorDescription: String? {
            switch self {
            case .cannotRender(let reason):
                return reason
            case let .frozen(name, observed, count):
                let cause = observed
                    ? String(localized: "The movie may simply not move during this stretch — try a longer length.")
                    : String(localized: "The system was not drawing the hidden player while it ran, so the movie probably never advanced. Keep Sami open and in front, and try again.")
                return String(localized: "All \(count) frames captured from \(name) are the same picture, so no animation was written. \(cause)")
            case .unavailable(let output):
                return String(localized: "This device cannot write \(output.label).")
            }
        }
    }

    /// Whether this device can play Flash at all: the player's files are in
    /// the app, and WebKit here runs WebAssembly (Lockdown Mode turns it off).
    ///
    /// Nil when it can; otherwise a sentence saying why not.
    static func renderingProblem() async -> String? {
        let readiness = await SWFRenderer().readiness()
        guard readiness.runtimeInstalled else {
            return String(localized: "The Flash player is missing from this copy of Sami. Reinstalling should fix it.")
        }
        switch readiness.webAssembly {
        case .available:
            return nil
        default:
            return String(localized: "This device's web engine is not running WebAssembly, which the Flash player needs. If Lockdown Mode is on, it turns this off. (\(String(describing: readiness.webAssembly)))")
        }
    }

    /// Plays `swf` in real time and writes it as `settings.output` into
    /// `directory`.
    ///
    /// On the main actor because `WKWebView` must be; every wait inside is an
    /// `await`, and the file work either side of playback is handed off.
    /// Cancelling the calling task stops playback at the next frame.
    ///
    /// - Throws: ``Failure/frozen(name:renderingUpdatesObserved:frameCount:)``
    ///   rather than writing an animation whose frames are all identical.
    @MainActor
    static func capture(
        _ swf: URL,
        settings: CaptureSettings,
        into directory: URL,
        progress: @escaping @MainActor (CaptureProgress) -> Void
    ) async throws -> CaptureOutcome {
        guard settings.output.isAvailable else { throw Failure.unavailable(settings.output) }
        let name = swf.lastPathComponent

        // Progress arrives from a directory watcher and from the writer's
        // sink, each hopping to the main actor on its own schedule. The gate
        // closes when this function returns, so a straggler cannot overwrite
        // whatever the caller shows next — a finished job left reading
        // "Writing…" forever.
        let gate = ProgressGate()
        defer { gate.isOpen = false }
        let report: @MainActor (CaptureProgress) -> Void = { update in
            if gate.isOpen { progress(update) }
        }

        report(CaptureProgress(phase: .starting))
        let header = try await header(of: swf)
        let plan = plan(for: header, settings: settings)

        let frames = directory.appendingPathComponent(
            "frames-\(UUID().uuidString)", isDirectory: true)
        defer {
            Task.detached { try? FileManager.default.removeItem(at: frames) }
        }

        var options = SWFRenderOptions(
            framesPerSecond: plan.framesPerSecond,
            pixelSize: CGSize(width: plan.pixelWidth, height: plan.pixelHeight),
            limit: .frames(plan.frameCount),
            maximumFrameCount: maximumFrameCount)
        options.startupTimeout = .seconds(60)

        // Lathe's render loop has no progress callback, but it writes each
        // frame as it takes it, so the count on disk is the progress.
        let total = plan.frameCount
        let watcher = Task { @MainActor in
            while !Task.isCancelled {
                let count = await countFiles(in: frames)
                if count > 0, !Task.isCancelled { report(CaptureProgress(phase: .playing(framesCaptured: count, of: total))) }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        let result: SWFRenderResult
        do {
            result = try await SWFRenderer().render(swf, to: frames, options: options)
            watcher.cancel()
        } catch {
            watcher.cancel()
            if error is CancellationError { throw error }
            if let lathe = error as? LatheError {
                if lathe.isCancellation { throw CancellationError() }
                throw Failure.cannotRender("\(name) could not be played: \(plainReason(lathe))")
            }
            throw error
        }
        try Task.checkCancellation()
        report(CaptureProgress(phase: .playing(framesCaptured: result.frames.count, of: total)))

        // A frozen capture looks exactly like a still movie, and writing it
        // would hand somebody a GIF that does not move with no word why.
        report(CaptureProgress(phase: .checking))
        let urls = result.frames.frames
        if urls.count > 1, try await allFramesIdentical(urls) {
            throw Failure.frozen(name: name, renderingUpdatesObserved: result.renderingUpdatesObserved,
                                 frameCount: urls.count)
        }

        let destination = directory
            .appendingPathComponent(swf.deletingPathExtension().lastPathComponent)
            .appendingPathExtension(settings.output.fileExtension)
        let sink = ObservingProgressSink { update in
            let fraction = update.fraction ?? 0
            Task { @MainActor in report(CaptureProgress(phase: .writing(fraction: fraction))) }
        }
        report(CaptureProgress(phase: .writing(fraction: 0)))
        let written = try await write(result.frames, framesPerSecond: result.framesPerSecond,
                                      as: settings.output, to: destination, reporting: sink)

        var lines = ["\(name) → \(written.lastPathComponent): \(urls.count) frames at "
                     + "\(formatRate(result.framesPerSecond)) fps, "
                     + "\(Int(result.pixelSize.width))×\(Int(result.pixelSize.height))."]
        if !result.keptUp {
            lines.append("This device captured \(formatRate(result.achievedFramesPerSecond)) "
                         + "frames a second of the \(formatRate(result.framesPerSecond)) asked for, "
                         + "so some moments were skipped and the result plays a little fast. "
                         + "A lower frame rate or a smaller size will keep up.")
        }
        if result.renderer == "canvas" {
            lines.append("The player fell back to its simpler drawing mode, so some effects may "
                         + "look less faithful than in Flash.")
        }
        return CaptureOutcome(output: written, frameCount: urls.count,
                              framesPerSecond: result.framesPerSecond, lines: lines)
    }

    /// Whether progress may still be delivered. See
    /// ``capture(_:settings:into:progress:)``.
    @MainActor
    private final class ProgressGate {
        var isOpen = true
    }

    /// Hands the frames to the matching Lathe writer.
    nonisolated static func write(
        _ frames: FrameSequence,
        framesPerSecond: Double,
        as output: Output,
        to destination: URL,
        reporting sink: (any ProgressSink)? = nil
    ) async throws -> URL {
        if let format = output.animatedFormat {
            let result = try await AnimatedImageWriter().write(
                frames, to: destination, format: format,
                delays: .framesPerSecond(framesPerSecond), reporting: sink)
            return result.output
        }
        let handle = ProgressHandle(sink: sink)
        switch output {
        case .h264, .hevc:
            let codec: LatheVideo.VideoCodec = output == .hevc ? .hevc : .h264
            return try await withTaskCancellationHandler {
                try await FrameVideoWriter().write(
                    frames, to: destination, codec: codec, frameRate: framesPerSecond,
                    progress: handle).output
            } onCancel: {
                handle.cancel()
            }
        case .pdf, .cbz:
            return try await withTaskCancellationHandler {
                try await writeDocument(frames, as: output, to: destination, progress: handle)
            } onCancel: {
                handle.cancel()
            }
        default:
            throw Failure.unavailable(output)
        }
    }

    /// The document writers are synchronous; this keeps them off the main actor.
    nonisolated private static func writeDocument(
        _ frames: FrameSequence, as output: Output, to destination: URL, progress: ProgressHandle
    ) async throws -> URL {
        if output == .pdf {
            return try FrameDocumentWriter().writePDF(frames, to: destination, progress: progress).output
        }
        return try FrameDocumentWriter().writeComicArchive(frames, to: destination, progress: progress).output
    }

    // MARK: - Frame checks

    /// Whether every frame decodes to the same pixels.
    ///
    /// Compares decoded pixels rather than file bytes, so two encodings of the
    /// same picture still count as the same, and stops at the first
    /// difference — for a movie that moves, that is usually frame two.
    nonisolated static func allFramesIdentical(_ frames: [URL]) async throws -> Bool {
        guard let first = frames.first else { return true }
        let reference = try pixels(of: first)
        for url in frames.dropFirst() {
            if try pixels(of: url) != reference { return false }
        }
        return true
    }

    /// A frame redrawn into a known RGBA layout, so the comparison does not
    /// depend on how its PNG happened to be encoded.
    nonisolated static func pixels(of url: URL) throws -> Data {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw Failure.cannotRender("A captured frame, \(url.lastPathComponent), could not be read.") }
        let width = image.width, height = image.height
        var data = Data(count: width * height * 4)
        let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { throw Failure.cannotRender("A captured frame could not be decoded.") }
        return data
    }

    nonisolated static func countFiles(in directory: URL) async -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path).count) ?? 0
    }

    // MARK: - Words

    /// Lathe's errors, without the "Invalid input:" prefix they carry for a
    /// developer's log.
    nonisolated static func plainReason(_ error: Error) -> String {
        if let lathe = error as? LatheError {
            switch lathe {
            case .invalidInput(let reason), .invalidConfiguration(let reason):
                return reason
            case .decodeUnavailable(let format):
                return "it is \(format), which Sami cannot open."
            default:
                break
            }
        }
        return error.localizedDescription
    }

    nonisolated static func formatRate(_ rate: Double) -> String {
        rate.rounded() == rate ? String(Int(rate)) : String(format: "%.1f", rate)
    }

    nonisolated static func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded(.up))
        if total < 60 { return "\(max(total, 1))s" }
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }
}
