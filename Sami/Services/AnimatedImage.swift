import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
// Named as well as the umbrella: this file spells `ImageFormat`,
// `ImageInspector` and `FrameSequence` in its own code, and member-import
// visibility wants the module that defines them.
import Lathe
import LatheImage

/// Animated images, taken apart into frames and put back together again.
///
/// # What this is now
///
/// This began as a seam: Lathe's frames-to-animation writer was not released,
/// so the two operations Sami needed were written here against ImageIO and
/// kept narrow so they could be swapped later. Lathe 0.9 has the writer, and
/// the swap is done:
///
/// - **Writing** is `AnimatedImageWriter`. The per-container key tables, the
///   loop-count dictionary and the scratch-file dance that lived here are gone
///   — Lathe owns them, shares the key table with its reader, and refuses a
///   mismatched extension instead of writing an APNG called `.gif`.
/// - **Counting and timing** are `ImageInspector`: a header read that answers
///   "is this animated" as *timed frames* rather than *more than one frame*,
///   so a multi-page TIFF is no longer an animation.
/// - **Decoding every frame** stays here. Lathe decodes one frame per file —
///   its composers take a list of stills — and a Live Photo needs the frames
///   of one file in memory, scaled, to hand to a video writer.
///
/// Callers still pass URLs and ``Frame``s and know nothing about either
/// framework, which is what let the implementation change without reaching
/// ``LivePhotoService`` or the interface.
///
/// # WebP
///
/// **Animated WebP is decoded but never written.** Lathe vendors libwebp's
/// encoder without its muxer, which is what assembling frames into an animated
/// WebP needs, and `AnimatedImageWriter` refuses it by name. ``Format`` is
/// therefore the three containers that can be written.
///
/// # Why every member here is `nonisolated`
///
/// This target builds with `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, so an
/// unannotated function in it runs on the main actor. Decoding every frame of
/// an animation is exactly the kind of work that must not. See
/// ``LatheMetadata`` for the longer form of the same explanation.
enum AnimatedImage {

    /// One frame, and how long it is shown for.
    ///
    /// The delay is seconds rather than hundredths: GIF stores hundredths, APNG
    /// stores a rational, and HEICS stores seconds, so any single integer unit
    /// would be lossy for two of the three.
    nonisolated struct Frame {
        var image: CGImage
        /// Seconds this frame is displayed. Always positive — see
        /// ``AnimatedImage/minimumDelay``.
        var delay: Double
    }

    /// An animated container this can write.
    enum Format: String, CaseIterable, Identifiable, Sendable {
        case gif
        case apng
        case webp
        case heics

        nonisolated var id: String { rawValue }

        nonisolated var label: String {
            switch self {
            case .gif: return "GIF"
            case .apng: return "APNG"
            case .webp: return "WebP"
            case .heics: return "HEIC"
            }
        }

        nonisolated var fileExtension: String {
            switch self {
            case .gif: return "gif"
            // An APNG *is* a PNG — the animation lives in ancillary chunks that
            // a non-animated decoder skips — so it takes the ordinary
            // extension. Naming it `.apng` produces a file macOS will not
            // preview and most software will not open.
            case .apng: return "png"
            case .webp: return "webp"
            case .heics: return "heics"
            }
        }

        nonisolated var contentType: UTType {
            switch self {
            case .gif: return .gif
            case .apng: return .png
            case .webp: return .webP
            case .heics: return UTType("public.heics") ?? .heic
            }
        }

        /// The format Lathe writes this as. APNG is `.png`: Lathe, like the
        /// file system, has no separate name for it.
        nonisolated var latheFormat: ImageFormat {
            switch self {
            case .gif: return .gif
            case .apng: return .png
            case .webp: return .webp
            case .heics: return .heics
            }
        }

        nonisolated var summary: String {
            switch self {
            case .gif:
                return String(localized: "Plays everywhere, 256 colours, and large. The safe choice.")
            case .apng:
                return String(localized: "Full colour and transparency, and about half a GIF's size.")
            case .webp:
                return String(localized: "Full colour and transparency, far smaller than GIF, and plays in every browser.")
            case .heics:
                return String(localized: "Much smaller than either, and read mainly by Apple software.")
            }
        }
    }

    /// The shortest delay worth writing, in seconds.
    ///
    /// A frame delay of zero is legal in every one of these formats and means
    /// something different in each viewer. Lathe replaces anything at or below
    /// its own threshold with a tenth of a second when it writes, which is the
    /// browser rule; this floor is what the *video* side of a Live Photo uses,
    /// where a zero-length frame would simply vanish.
    nonisolated static let minimumDelay: Double = 0.01

    /// The default cap on the longest edge of a decoded or re-encoded frame.
    ///
    /// **480 points.** A Live Photo is around three seconds at the sensor's full
    /// resolution, which is a 4032-pixel-wide GIF of roughly ninety frames —
    /// hundreds of megabytes, and not a file anybody wanted. Every entry point
    /// that produces an animation takes this as a parameter and documents it,
    /// rather than quietly resizing.
    nonisolated static let defaultLongestEdge = 480

    // MARK: - Reading

    /// Whether this file's frames are timed — whether it plays.
    nonisolated static func isAnimated(_ url: URL) -> Bool {
        (try? ImageInspector().inspect(url))?.isAnimated ?? false
    }

    /// How many frames the file holds, or `0` if it is not an image at all.
    nonisolated static func frameCount(of url: URL) -> Int {
        (try? ImageInspector().inspect(url))?.frameCount ?? 0
    }

    /// Every frame, with its delay, optionally scaled down on the way out.
    ///
    /// - Parameter longestEdge: caps the longer side in pixels. `nil` decodes at
    ///   full size, which for a long animation is a great deal of memory —
    ///   frames are held decoded, all at once, because that is what an encoder
    ///   needs.
    ///
    /// Scaling happens in `CGImageSourceCreateThumbnailAtIndex` rather than in a
    /// second pass: it decodes and resamples together, so a full-resolution
    /// frame never exists to be held.
    ///
    /// The delays are Lathe's — read from each container's unclamped key, so a
    /// deliberate 0.05 s frame is not slowed to the 0.1 s a clamped key reports.
    nonisolated static func decode(_ url: URL, longestEdge: Int? = nil) throws -> [Frame] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw Failure.notAnImage(url.lastPathComponent)
        }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { throw Failure.notAnImage(url.lastPathComponent) }
        let delays = (try? ImageInspector().inspect(url))?.frameDelays ?? []

        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            // Without this a source carrying an embedded thumbnail returns that
            // instead — a 160-pixel preview standing in for the frame.
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        if let longestEdge { options[kCGImageSourceThumbnailMaxPixelSize] = longestEdge }

        var frames: [Frame] = []
        frames.reserveCapacity(count)
        for index in 0..<count {
            let image: CGImage?
            if longestEdge != nil {
                image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
            } else {
                image = CGImageSourceCreateImageAtIndex(source, index, nil)
            }
            guard let image else { continue }
            let delay = index < delays.count ? delays[index] : ImageInspector.zeroDelayReplacement
            frames.append(Frame(image: image, delay: max(delay, minimumDelay)))
        }
        guard !frames.isEmpty else { throw Failure.noFrames(url.lastPathComponent) }
        return frames
    }

    // MARK: - Writing

    /// Writes `frames` as an animated file, looping forever.
    ///
    /// Looping is not configurable because every caller here is turning a Live
    /// Photo into something that should behave like one, and a Live Photo
    /// loops. A caller that wants a loop count wants ``FrameComposition``.
    ///
    /// Lathe's writer takes files, so the frames are staged as PNG in a
    /// temporary directory first — lossless, and gone when this returns.
    nonisolated static func encode(_ frames: [Frame], to url: URL, format: Format) throws {
        guard !frames.isEmpty else { throw Failure.noFrames(url.lastPathComponent) }

        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("sami-anim-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        var files: [URL] = []
        files.reserveCapacity(frames.count)
        for (index, frame) in frames.enumerated() {
            let file = staging.appendingPathComponent(String(format: "frame-%05d.png", index))
            guard let destination = CGImageDestinationCreateWithURL(
                file as CFURL, UTType.png.identifier as CFString, 1, nil)
            else { throw Failure.cannotWrite(format) }
            CGImageDestinationAddImage(destination, frame.image, nil)
            guard CGImageDestinationFinalize(destination) else { throw Failure.cannotWrite(format) }
            files.append(file)
        }

        do {
            try AnimatedImageWriter().write(
                FrameSequence(files), to: url, format: format.latheFormat,
                delays: .perFrame(frames.map { max($0.delay, minimumDelay) }),
                loopCount: 0)
        } catch LatheError.encodeUnavailable {
            throw Failure.cannotWrite(format)
        }
    }

    /// An animated WebP, re-encoded at `quality` with its own timing and loop
    /// count kept.
    ///
    /// For optimizing: the frames, their delays and how many times it plays are
    /// what the file *is*, so only the compression changes. `@concurrent`
    /// because it decodes and encodes every frame, and in this target a plain
    /// `nonisolated` function would do that on its caller's actor — the main
    /// one, for anything the interface starts.
    @concurrent nonisolated static func reencodeWebP(_ data: Data, quality: Double) async throws -> Data {
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("sami-webp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        let source = staging.appendingPathComponent("source.webp")
        try data.write(to: source)

        // Decoded at full size: this is compression, not a preview.
        let frames = try decode(source, longestEdge: nil)
        guard !frames.isEmpty else { throw Failure.noFrames(source.lastPathComponent) }
        let loops = loopCount(of: data)

        var files: [URL] = []
        for (index, frame) in frames.enumerated() {
            let file = staging.appendingPathComponent(String(format: "frame-%05d.png", index))
            guard let destination = CGImageDestinationCreateWithURL(
                file as CFURL, UTType.png.identifier as CFString, 1, nil)
            else { throw Failure.cannotWrite(.webp) }
            CGImageDestinationAddImage(destination, frame.image, nil)
            guard CGImageDestinationFinalize(destination) else { throw Failure.cannotWrite(.webp) }
            files.append(file)
        }

        let output = staging.appendingPathComponent("out.webp")
        try AnimatedImageWriter().write(
            FrameSequence(files), to: output, format: .webp,
            delays: .perFrame(frames.map { max($0.delay, minimumDelay) }),
            loopCount: loops,
            quality: .quality(quality))
        return try Data(contentsOf: output)
    }

    /// How many times an animated WebP plays; zero is forever.
    nonisolated static func loopCount(of data: Data) -> Int {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any],
              let webp = properties[kCGImagePropertyWebPDictionary] as? [CFString: Any],
              let loops = webp[kCGImagePropertyWebPLoopCount] as? Int
        else { return 0 }
        return max(0, loops)
    }

    // MARK: - Failures

    enum Failure: LocalizedError, Equatable {
        case notAnImage(String)
        case noFrames(String)
        case cannotWrite(Format)

        var errorDescription: String? {
            switch self {
            case let .notAnImage(name):
                return "\(name) is not an image this app can read."
            case let .noFrames(name):
                return "\(name) has no frames in it."
            case let .cannotWrite(format):
                return String(localized: "This system cannot write \(format.label) files.")
            }
        }
    }
}
