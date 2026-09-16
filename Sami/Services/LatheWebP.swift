import Foundation
// The umbrella re-exports every media-processing module, so one import covers
// image, video, document and audio. It deliberately excludes the network-ingest
// module, which is what makes it safe to link in an App Store target — so
// importing the umbrella here cannot pull that in by accident.
import Lathe

/// WebP encoding, which ImageIO cannot do.
///
/// Apple's frameworks decode WebP but have no encoder for it, so this is the
/// one still-image format the rest of `ImageOptimizer` cannot produce. Lathe
/// vendors libwebp (BSD-3-Clause) to fill exactly that gap.
///
/// # Why this is a separate file rather than a method on `ImageOptimizer`
///
/// Everything else in that actor is ImageIO working on `Data` in memory. This
/// one has to round-trip through the file system, because Lathe's encoder takes
/// URLs — it streams rather than buffering, which is what keeps a 100-megapixel
/// source from being held decoded in memory twice. Mixing the two conventions
/// in one file would blur which methods pay that cost.
///
/// # Metadata does not survive
///
/// Only libwebp's encoder is vendored, not its muxer, so the output has no
/// EXIF/XMP container. Orientation is baked into the pixels so the image looks
/// right; capture date, camera and GPS are lost. Do not route a
/// preserve-metadata workflow through here expecting otherwise.
///
/// # Why WebP at all, when HEIC exists
///
/// HEIC is smaller and hardware-accelerated, and is the right default for a
/// photo library. WebP earns its place on **compatibility**: it is readable by
/// every browser and most non-Apple software, where HEIC still is not. So this
/// is for material leaving the Apple ecosystem, not for shrinking a library in
/// place.
///
/// # Isolation
///
/// `nonisolated`, and ``encode(data:quality:maxLongestSide:)`` `@concurrent`:
/// this target defaults to the main actor, and with approachable concurrency a
/// plain `nonisolated async` function runs on its *caller's* actor — so the
/// file writes in here ran on the main thread whenever the interface asked for
/// a WebP.
nonisolated enum LatheWebP {

    /// Whether this build can produce WebP at all.
    ///
    /// Asked at runtime rather than assumed, matching how the rest of the
    /// encode surface is probed: the answer depends on what is linked, and a
    /// caller offering a WebP option that then fails is worse than not
    /// offering it.
    static var isAvailable: Bool {
        EncodeSupport.shared.canEncode(.webp)
    }

    /// Encodes `data` as WebP.
    ///
    /// - Parameters:
    ///   - data: the source image in any format ImageIO can decode.
    ///   - quality: 0...1, higher is better — the same scale
    ///     `OptimizationSettings.imageQuality` already uses, so no conversion
    ///     happens at the call site.
    ///   - maxLongestSide: caps the longest edge. Passing 0 means no resize.
    ///     It only ever shrinks: a cap larger than the source is a no-op rather
    ///     than an upscale, because enlarging invents pixels that cannot
    ///     improve the original and costs bytes to store.
    @concurrent
    static func encode(
        data: Data,
        quality: Double,
        maxLongestSide: Int = 0
    ) async throws -> Data {
        guard isAvailable else {
            throw LatheWebPError.unavailable
        }

        // Scoped to this call and removed on every exit path, including a
        // thrown error — a batch over a photo library would otherwise leave
        // one temp directory per image behind.
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("sami-webp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        // The source extension is irrelevant to Lathe — it decodes by content —
        // so this is named for legibility while debugging, not for routing.
        let input = scratch.appendingPathComponent("source")
        let output = scratch.appendingPathComponent("out.webp")
        try data.write(to: input, options: .atomic)

        let resize: ResizeTarget = maxLongestSide > 0
            ? .longestSide(maxLongestSide)
            : ResizeTarget.none

        _ = try await ImageEncoder().encode(
            source: input,
            to: output,
            format: .webp,
            quality: .quality(quality),
            resize: resize,
            // Asks for preservation, but be aware of the limit: this build
            // vendors libwebp's ENCODER only, not its muxer, so a WebP file it
            // writes carries no EXIF or XMP container. Orientation is baked
            // into the pixels instead, so the image still displays correctly —
            // but capture date, camera and GPS do NOT survive a WebP encode
            // the way they do through ImageOptimizer's ImageIO paths.
            //
            // Stated here rather than discovered later: that difference is
            // invisible until someone checks a converted file's EXIF and finds
            // it empty. It is also the right trade for WebP's actual use —
            // material leaving the Apple ecosystem, where stripping location
            // is usually wanted anyway.
            metadata: .preserveAll
        )

        return try Data(contentsOf: output)
    }
}

enum LatheWebPError: LocalizedError {
    case unavailable

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return String(localized: "WebP encoding is not available in this build")
        }
    }
}
