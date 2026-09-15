import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Animated images, taken apart into frames and put back together again.
///
/// # Why this exists as its own type
///
/// It is **the seam**. A frames-to-containers encoder is being built in Lathe
/// and is not in a released tag yet, and Sami is pinned to a version that does
/// not have it. Everything Sami needs from such an encoder is the two functions
/// below — ``decode(_:longestEdge:)`` and ``encode(_:to:format:)`` — so they are
/// implemented here against ImageIO and kept deliberately small.
///
/// When the Lathe API lands, this file is what gets rewritten: its callers pass
/// URLs and frames and know nothing about `CGImageSource`, so swapping the
/// implementation does not reach ``LivePhotoService`` and certainly does not
/// reach the interface. Keeping the seam narrow is the whole point — the
/// temptation is to let `CGImageDestination` options leak outward into the
/// caller, and then there is no seam left.
///
/// # What it deliberately does not do
///
/// **Animated WebP is decoded but never written.** Apple has no WebP encoder at
/// all, and Lathe vendors libwebp's encoder without its muxer — which is what
/// would be needed to assemble frames into an animated file. ``Format`` is
/// therefore the three containers ImageIO can genuinely write, and an animated
/// WebP given to ``decode(_:longestEdge:)`` comes apart perfectly well.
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
        case heics

        nonisolated var id: String { rawValue }

        nonisolated var label: String {
            switch self {
            case .gif: return "GIF"
            case .apng: return "APNG"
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
            case .heics: return "heics"
            }
        }

        nonisolated var contentType: UTType {
            switch self {
            case .gif: return .gif
            case .apng: return .png
            case .heics: return UTType("public.heics") ?? .heic
            }
        }

        nonisolated var summary: String {
            switch self {
            case .gif:
                return "Plays everywhere, 256 colours, and large. The safe choice."
            case .apng:
                return "Full colour and transparency, and about half a GIF's size."
            case .heics:
                return "Much smaller than either, and read mainly by Apple software."
            }
        }
    }

    /// The shortest delay worth writing, in seconds.
    ///
    /// A frame delay of zero is legal in every one of these formats and means
    /// something different in each viewer — browsers historically clamp it to
    /// 0.1s, Preview honours it, and a file that animates at two different
    /// speeds depending on what opened it is worse than one that is slightly
    /// slow. Anything at or below this is written as this.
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

    /// Whether this file holds more than one frame.
    nonisolated static func isAnimated(_ url: URL) -> Bool { frameCount(of: url) > 1 }

    /// How many frames the file holds, or `0` if it is not an image at all.
    nonisolated static func frameCount(of url: URL) -> Int {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return 0 }
        return CGImageSourceGetCount(source)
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
    nonisolated static func decode(_ url: URL, longestEdge: Int? = nil) throws -> [Frame] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw Failure.notAnImage(url.lastPathComponent)
        }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { throw Failure.notAnImage(url.lastPathComponent) }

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
            frames.append(Frame(image: image, delay: delay(of: source, at: index)))
        }
        guard !frames.isEmpty else { throw Failure.noFrames(url.lastPathComponent) }
        return frames
    }

    /// How long frame `index` is shown for, in seconds.
    ///
    /// Four dictionaries are consulted because the delay lives in a different
    /// one per container, and a file's type is not always what its extension
    /// claims. Within each, the *unclamped* value is preferred: the clamped one
    /// has already had the viewer-compatibility floor applied to it, so reading
    /// it turns a deliberate 0.02s frame into 0.1s and slows the animation to a
    /// third of its speed.
    nonisolated static func delay(of source: CGImageSource, at index: Int) -> Double {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(
            source, index, nil) as? [CFString: Any] else { return minimumDelay }

        let containers: [(CFString, unclamped: CFString, clamped: CFString)] = [
            (kCGImagePropertyGIFDictionary,
             kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyPNGDictionary,
             kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
            (kCGImagePropertyHEICSDictionary,
             kCGImagePropertyHEICSUnclampedDelayTime, kCGImagePropertyHEICSDelayTime),
            (kCGImagePropertyWebPDictionary,
             kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
        ]

        for (container, unclamped, clamped) in containers {
            guard let dictionary = properties[container] as? [CFString: Any] else { continue }
            if let value = dictionary[unclamped] as? Double, value > 0 { return value }
            if let value = dictionary[clamped] as? Double, value > 0 { return value }
        }
        return minimumDelay
    }

    // MARK: - Writing

    /// Writes `frames` as an animated file, looping forever.
    ///
    /// Looping is not configurable because every caller here is turning a Live
    /// Photo into something that should behave like one, and a Live Photo
    /// loops. A loop count would be a parameter nobody sets.
    nonisolated static func encode(_ frames: [Frame], to url: URL, format: Format) throws {
        guard !frames.isEmpty else { throw Failure.noFrames(url.lastPathComponent) }

        // Written beside the destination and moved into place, so a failure
        // part-way leaves no half-animation wearing the final name.
        let working = url.deletingLastPathComponent()
            .appendingPathComponent(".sami-anim-\(UUID().uuidString).\(format.fileExtension)")
        defer { try? FileManager.default.removeItem(at: working) }

        guard let destination = CGImageDestinationCreateWithURL(
            working as CFURL, format.contentType.identifier as CFString, frames.count, nil)
        else { throw Failure.cannotWrite(format) }

        CGImageDestinationSetProperties(
            destination, [format.containerKey: [format.loopKey: 0]] as CFDictionary)

        for frame in frames {
            let delay = max(frame.delay, minimumDelay)
            CGImageDestinationAddImage(
                destination, frame.image,
                [format.containerKey: [format.unclampedDelayKey: delay]] as CFDictionary)
        }

        guard CGImageDestinationFinalize(destination) else {
            throw Failure.cannotWrite(format)
        }

        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        try FileManager.default.moveItem(at: working, to: url)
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
                return "This system cannot write \(format.label) files."
            }
        }
    }
}

// MARK: - Per-format property keys

/// The three containers spell the same three ideas with different constants,
/// and nothing in ImageIO relates them. Keeping the mapping here means
/// ``AnimatedImage/encode(_:to:format:)`` is written once rather than as a
/// three-way switch around otherwise identical code.
extension AnimatedImage.Format {
    nonisolated var containerKey: CFString {
        switch self {
        case .gif: return kCGImagePropertyGIFDictionary
        case .apng: return kCGImagePropertyPNGDictionary
        case .heics: return kCGImagePropertyHEICSDictionary
        }
    }

    nonisolated var loopKey: CFString {
        switch self {
        case .gif: return kCGImagePropertyGIFLoopCount
        case .apng: return kCGImagePropertyAPNGLoopCount
        case .heics: return kCGImagePropertyHEICSLoopCount
        }
    }

    nonisolated var unclampedDelayKey: CFString {
        switch self {
        case .gif: return kCGImagePropertyGIFUnclampedDelayTime
        case .apng: return kCGImagePropertyAPNGUnclampedDelayTime
        case .heics: return kCGImagePropertyHEICSUnclampedDelayTime
        }
    }
}
