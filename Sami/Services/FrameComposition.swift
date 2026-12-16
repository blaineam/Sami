import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
// The umbrella for everything; the domain modules by name because this file
// spells their types in signatures, and member-import visibility needs the
// defining module. `LatheVideo` in particular: Sami has a `VideoCodec` of its
// own, and the one meant here is Lathe's.
import Lathe
import LatheCore
import LatheDoc
import LatheImage
import LatheVideo

/// Many images in, one file out: an animation, a video, a PDF or a comic
/// archive.
///
/// The reverse of ``LatheExtraction``, and like it not an optimization — the
/// output is a different *kind* of file, usually larger than any one input,
/// and there is no original to compare it with.
///
/// # What this adds on top of Lathe
///
/// Lathe's `AnimatedImageWriter`, `FrameVideoWriter` and `FrameDocumentWriter`
/// take an ordered list of image URLs and do the encoding. Three things sit
/// between a person's selection and that list, and they are what lives here:
///
/// 1. **Upright pixels.** Lathe decodes a frame's raw pixels and ignores its
///    EXIF orientation. Nearly every photo from a phone is stored sideways with
///    an orientation tag, so feeding them through untouched produces a
///    slideshow of sideways photos. A frame that is not already upright is
///    redrawn upright into the staging directory first.
/// 2. **Animated inputs become their frames.** An animated GIF or WebP handed
///    to a timed output contributes every frame, with its own delays when
///    ``Timing/keepSource(fallback:)`` is chosen — which is what makes
///    "animated WebP → GIF" a one-file selection rather than a separate feature.
/// 3. **Comic readers get formats they read.** A CBZ stores each page's bytes
///    as they are, and no comic reader shows HEIC. Pages in formats readers do
///    not handle are converted to JPEG (PNG when they carry transparency); the
///    rest go in untouched.
///
/// # Sandbox
///
/// The inputs are user-picked files, each reachable only while its own
/// security scope is open, so every scope is opened for the whole write and
/// closed afterwards. Nothing is ever written beside an input: staging and
/// output both live under the app's temporary directory, and the caller hands
/// the result to the export sheet.
///
/// # Isolation
///
/// This target defaults to the main actor, and every function here reads or
/// writes files, so the type is `nonisolated` — and the async entry points are
/// `@concurrent` as well. Under approachable concurrency a plain
/// `nonisolated async` function runs on its *caller's* actor, which for a view
/// is the main one; only `@concurrent` actually leaves it.
nonisolated enum FrameComposition {

    // MARK: - What can be made

    enum Output: String, CaseIterable, Identifiable, Sendable {
        case gif
        case apng
        case webp
        case heics
        case video
        case pdf
        case cbz

        var id: String { rawValue }

        var label: String {
            switch self {
            case .gif: return "GIF"
            case .apng: return "APNG"
            case .webp: return String(localized: "Animated WebP")
            case .heics: return "HEIC Sequence"
            case .video: return String(localized: "Video")
            case .pdf: return "PDF"
            case .cbz: return String(localized: "Comic (CBZ)")
            }
        }

        var systemImage: String {
            switch self {
            case .gif, .apng, .webp, .heics: return "square.stack.3d.forward.dottedline"
            case .video: return "film"
            case .pdf: return "doc.richtext"
            case .cbz: return "book"
            }
        }

        var summary: String {
            switch self {
            case .gif:
                return String(localized: "Plays everywhere. 256 colours, so photos band and files are large.")
            case .apng:
                return String(localized: "Full colour and transparency. Plays in browsers and on Apple devices.")
            case .webp:
                return String(localized: "Full colour and transparency at a fraction of GIF's size. Plays in every current browser.")
            case .heics:
                return String(localized: "Much smaller than GIF or APNG, but read mainly by Apple software.")
            case .video:
                return String(localized: "The smallest by far for long or large sequences. No transparency.")
            case .pdf:
                return String(localized: "One page per image, in order. Opens anywhere.")
            case .cbz:
                return "A comic archive: the images themselves, in order, for comic readers."
            }
        }

        /// Whether frames are shown for a time rather than turned like pages.
        var isTimed: Bool {
            switch self {
            case .gif, .apng, .webp, .heics, .video: return true
            case .pdf, .cbz: return false
            }
        }

        /// Whether the result loops.
        var loops: Bool {
            switch self {
            case .gif, .apng, .webp, .heics: return true
            case .video, .pdf, .cbz: return false
            }
        }

        var hasQuality: Bool { self == .heics || self == .webp || self == .video }

        /// The Lathe format for an animated image, nil for the others.
        var animationFormat: ImageFormat? {
            switch self {
            case .gif: return .gif
            // An APNG *is* a PNG, and takes the ordinary extension; see
            // `AnimatedImage.Format.fileExtension`.
            case .apng: return .png
            case .webp: return .webp
            case .heics: return .heics
            case .video, .pdf, .cbz: return nil
            }
        }

        func fileExtension(codec: FrameVideoCodec) -> String {
            switch self {
            case .gif: return "gif"
            case .apng: return "png"
            case .webp: return "webp"
            case .heics: return "heics"
            case .video: return codec.fileExtension
            case .pdf: return "pdf"
            case .cbz: return "cbz"
            }
        }

        /// Whether this system can write it — as an ANIMATION. HEICS depends
        /// on the OS's HEVC encoder, and animated WebP on Lathe's vendored
        /// muxer, so both are asked rather than assumed. `canEncode` alone is
        /// the wrong question: WebP has been encodable as a still for longer
        /// than it has been encodable as an animation, and asking the still
        /// question offered an output that then failed.
        var isAvailable: Bool {
            guard let format = animationFormat else { return true }
            return EncodeSupport.shared.canEncodeAnimated(format)
        }

        static var available: [Output] { allCases.filter(\.isAvailable) }
    }

    enum FrameVideoCodec: String, CaseIterable, Identifiable, Sendable {
        case h264
        case hevc

        var id: String { rawValue }
        var label: String { self == .h264 ? "H.264" : "H.265" }
        /// MP4 for both: HEVC in MP4 plays on everything that plays HEVC,
        /// and one extension is one fewer thing to explain.
        var fileExtension: String { "mp4" }
        var latheCodec: LatheVideo.VideoCodec { self == .h264 ? .h264 : .hevc }
    }

    /// How long each frame is on screen.
    enum Timing: Equatable, Sendable {
        case framesPerSecond(Double)
        case delay(seconds: Double)
        /// An animated input keeps its own per-frame delays; a still input is
        /// shown for `fallback` seconds.
        case keepSource(fallback: Double)

        var fallbackDelay: Double {
            switch self {
            case .framesPerSecond(let rate): return rate > 0 ? 1 / rate : 0.1
            case .delay(let seconds): return seconds
            case .keepSource(let fallback): return fallback
            }
        }
    }

    enum PageSize: String, CaseIterable, Identifiable, Sendable {
        case imagePixels
        case print300
        case letter
        case a4

        var id: String { rawValue }

        var label: String {
            switch self {
            case .imagePixels: return String(localized: "Image Size")
            case .print300: return "300 DPI"
            case .letter: return "US Letter"
            case .a4: return "A4"
            }
        }

        var summary: String {
            switch self {
            case .imagePixels: return String(localized: "Each page is exactly as large as its image, at 72 DPI.")
            case .print300: return String(localized: "Each page is its image printed at 300 DPI.")
            case .letter: return String(localized: "Every page 8.5 × 11 in, each image fitted and centred.")
            case .a4: return String(localized: "Every page 210 × 297 mm, each image fitted and centred.")
            }
        }

        var sizing: PDFPageSizing {
            switch self {
            case .imagePixels: return .imagePixels
            case .print300: return .dotsPerInch(300)
            case .letter: return .fixed(widthPoints: 612, heightPoints: 792)
            case .a4: return .fixed(widthPoints: 595, heightPoints: 842)
            }
        }
    }

    /// What to do when the images are not all one size. Only asked for timed
    /// outputs: a PDF or comic page is its own size.
    enum SizeMismatch: String, CaseIterable, Identifiable, Sendable {
        case fitToFirst
        case refuse

        var id: String { rawValue }
        var label: String { self == .fitToFirst ? String(localized: "Fit to First") : String(localized: "Must Match") }
        var summary: String {
            switch self {
            case .fitToFirst:
                return String(localized: "Images of another size are scaled to fit the first and centred, never cropped.")
            case .refuse:
                return String(localized: "Stop if any image is a different size from the first.")
            }
        }
    }

    struct Options: Equatable, Sendable {
        var output: Output = .gif
        var timing: Timing = .framesPerSecond(10)
        /// `0` loops forever, the container convention.
        var loopCount: Int = 0
        var videoCodec: FrameVideoCodec = .hevc
        /// 0...1, for HEICS and video.
        var quality: Double = 0.8
        /// Caps the longer side of a timed output. `nil` keeps the first
        /// frame's size.
        var longestEdge: Int? = 720
        var sizeMismatch: SizeMismatch = .fitToFirst
        var pageSize: PageSize = .imagePixels

        init() {}
    }

    /// What was written.
    struct Outcome: Equatable, Sendable {
        var url: URL
        /// Frames or pages.
        var itemCount: Int
        /// One pass, for timed outputs.
        var duration: TimeInterval?
        var byteCount: UInt64
    }

    enum Failure: LocalizedError, Equatable {
        case nothingToCombine
        case unreadable(String)

        var errorDescription: String? {
            switch self {
            case .nothingToCombine:
                return String(localized: "There are no images to combine.")
            case .unreadable(let name):
                return "\(name) is not an image this app can read."
            }
        }
    }

    // MARK: - Order

    /// Files in the order a person reading their names expects: `frame-2`
    /// before `frame-10`. The same comparison Lathe sorts a folder with.
    static func naturalOrder(_ urls: [URL]) -> [URL] {
        urls.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    /// ``images(inFolder:)`` off the caller's actor, for a view to await.
    @concurrent
    static func listImages(inFolder folder: URL) async throws -> [URL] {
        try images(inFolder: folder)
    }

    /// The images directly inside a folder, in natural order.
    ///
    /// The folder's own security scope is opened for the listing. The files
    /// found are inside it, so the same grant covers reading them later —
    /// which is why a picked *folder* is reopened around the write too; see
    /// ``compose(_:into:name:options:scopes:progress:)``.
    static func images(inFolder folder: URL) throws -> [URL] {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        let entries = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])
        return naturalOrder(entries.filter {
            MediaTypes.isImage($0) && ((try? $0.resourceValues(forKeys: [.isRegularFileKey]))?
                .isRegularFile ?? false)
        })
    }

    // MARK: - Composing

    /// Writes `inputs`, in the order given, as one file in `directory`.
    ///
    /// - Parameters:
    ///   - name: the output's base name; an extension is added and a number
    ///     appended if the name is taken.
    ///   - scopes: extra security-scoped URLs to hold open for the duration —
    ///     the folder the inputs were listed from, when there was one.
    ///   - progress: 0...1, from a worker thread.
    ///
    /// `@concurrent`, not merely `nonisolated`: with approachable concurrency a
    /// `nonisolated async` function runs on its caller's actor, and the caller
    /// here is a view. The staging below is synchronous image decoding.
    @concurrent
    static func compose(
        _ inputs: [URL],
        into directory: URL,
        name: String,
        options: Options,
        scopes: [URL] = [],
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Outcome {
        // Combining images is a Miller Suite feature.
        try await SamiSuite.requireEntitled(.combineImages)
        guard !inputs.isEmpty else { throw Failure.nothingToCombine }

        // Every grant held for the whole write; see the type's notes.
        let opened = (scopes + inputs).filter { $0.startAccessingSecurityScopedResource() }
        defer { opened.forEach { $0.stopAccessingSecurityScopedResource() } }

        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("sami-compose-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let staged = try stage(inputs, in: staging, options: options) { fraction in
            progress?(fraction * 0.3)
        }
        let sequence = FrameSequence(staged.map(\.url))
        let destination = uniqueURL(
            in: directory, name: name,
            extension: options.output.fileExtension(codec: options.videoCodec))

        let sink = ObservingProgressSink { sample in
            if let fraction = sample.fraction { progress?(0.3 + fraction * 0.7) }
        }

        switch options.output {
        case .gif, .apng, .webp, .heics:
            let format = options.output.animationFormat!
            let canvas = try canvas(for: sequence.frames, options: options)
            let delays = staged.map { $0.delay ?? options.timing.fallbackDelay }
            let result = try await AnimatedImageWriter().write(
                sequence, to: destination, format: format,
                delays: frameDelays(options.timing, perFrame: delays),
                loopCount: max(0, options.loopCount),
                canvas: canvas,
                quality: .quality(options.quality),
                reporting: sink)
            return Outcome(
                url: result.output, itemCount: result.frameCount,
                duration: result.duration, byteCount: result.outputByteCount)

        case .video:
            let canvas = try canvas(for: sequence.frames, options: options)
            let rate = videoFrameRate(options.timing, delays: staged.map(\.delay))
            let handle = ProgressHandle(sink: sink)
            let result = try await FrameVideoWriter().write(
                sequence, to: destination,
                codec: options.videoCodec.latheCodec,
                frameRate: rate, canvas: canvas,
                quality: .averageBitrate(try videoBitrate(
                    canvas: canvas, first: sequence.frames[0], frameRate: rate, options: options)),
                progress: handle)
            return Outcome(
                url: result.output, itemCount: result.frameCount,
                duration: result.duration, byteCount: result.outputByteCount)

        case .pdf:
            let sizing = options.pageSize.sizing
            let result = try await LatheWork.run(reporting: sink) { handle in
                try FrameDocumentWriter().writePDF(
                    sequence, to: destination, pageSizing: sizing, progress: handle)
            }
            return Outcome(
                url: result.output, itemCount: result.pageCount,
                duration: nil, byteCount: result.outputByteCount)

        case .cbz:
            let result = try await LatheWork.run(reporting: sink) { handle in
                try FrameDocumentWriter().writeComicArchive(
                    sequence, to: destination, progress: handle)
            }
            return Outcome(
                url: result.output, itemCount: result.pageCount,
                duration: nil, byteCount: result.outputByteCount)
        }
    }

    // MARK: - Staging

    struct StagedFrame: Equatable {
        var url: URL
        /// The source's own delay, for a frame taken out of an animation.
        var delay: Double?
    }

    /// Readers show these in a CBZ; anything else is converted.
    static let comicPageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp"]

    static func stage(
        _ inputs: [URL], in staging: URL, options: Options,
        progress: (Double) -> Void
    ) throws -> [StagedFrame] {
        var frames: [StagedFrame] = []
        let inspector = ImageInspector()

        for (position, url) in inputs.enumerated() {
            try Task.checkCancellation()
            guard let source = CGImageSourceCreateWithURL(
                url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  CGImageSourceGetCount(source) > 0
            else { throw Failure.unreadable(url.lastPathComponent) }

            let info = try? inspector.inspect(url)
            if options.output.isTimed, let info, info.isAnimated {
                // Every frame. ImageIO hands back each frame composited onto
                // the canvas, so a GIF that stores only changed rectangles
                // still comes out as whole pictures.
                for index in 0..<info.frameCount {
                    try autoreleasepool {
                        guard let image = CGImageSourceCreateImageAtIndex(source, index, nil) else { return }
                        let out = staging.appendingPathComponent(
                            String(format: "%05d-%05d.png", position, index))
                        try write(scaled(image, longestEdge: options.longestEdge), to: out, type: .png)
                        let delay: Double? = {
                            guard case .keepSource = options.timing,
                                  index < info.frameDelays.count else { return nil }
                            return info.frameDelays[index]
                        }()
                        frames.append(StagedFrame(url: out, delay: delay))
                    }
                }
            } else {
                frames.append(try stageStill(
                    url, source: source, position: position, in: staging, options: options))
            }
            progress(Double(position + 1) / Double(inputs.count))
        }
        return frames
    }

    /// A still, used as it is when it can be, redrawn when it must be.
    private static func stageStill(
        _ url: URL, source: CGImageSource, position: Int,
        in staging: URL, options: Options
    ) throws -> StagedFrame {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let ext = url.pathExtension.lowercased()

        let needsTurning = orientation != 1
        let tooLarge = options.output.isTimed
            && (options.longestEdge.map { max(width, height) > $0 } ?? false)
        let unreadablePage = options.output == .cbz && !comicPageExtensions.contains(ext)
        // Lathe's composers recognise inputs by extension; a BMP or a file
        // with none would be skipped or refused.
        let unnamed = ImageFormat.named(byFilenameExtension: ext) == nil

        guard needsTurning || tooLarge || unreadablePage || unnamed else {
            return StagedFrame(url: url, delay: nil)
        }

        // A thumbnail with the transform applied is the one ImageIO call that
        // decodes, turns upright and scales in a single pass.
        let limit = tooLarge ? options.longestEdge! : max(width, height)
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(limit, 1),
        ] as CFDictionary) else {
            throw Failure.unreadable(url.lastPathComponent)
        }

        let base = String(format: "%05d", position)
        if options.output == .cbz {
            // Pages keep a compact format: JPEG unless there is transparency
            // to keep. Asked of the file, not the decoded image — a
            // thumbnail comes back with an alpha channel whether or not the
            // picture has any.
            let alpha = (properties[kCGImagePropertyHasAlpha] as? Bool) ?? false
            let out = staging.appendingPathComponent("\(base).\(alpha ? "png" : "jpg")")
            try write(image, to: out, type: alpha ? .png : .jpeg, quality: 0.92)
            return StagedFrame(url: out, delay: nil)
        }
        // Everything else re-encodes anyway, so the intermediate is lossless.
        let out = staging.appendingPathComponent("\(base).png")
        try write(image, to: out, type: .png)
        return StagedFrame(url: out, delay: nil)
    }

    private static func scaled(_ image: CGImage, longestEdge: Int?) -> CGImage {
        guard let longestEdge, max(image.width, image.height) > longestEdge else { return image }
        let scale = Double(longestEdge) / Double(max(image.width, image.height))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    private static func write(
        _ image: CGImage, to url: URL, type: UTType, quality: Double? = nil
    ) throws {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, type.identifier as CFString, 1, nil)
        else { throw Failure.unreadable(url.lastPathComponent) }
        var properties: [CFString: Any] = [:]
        if let quality { properties[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw Failure.unreadable(url.lastPathComponent)
        }
    }

    // MARK: - Arithmetic

    /// The canvas for a timed output: the first frame's size, capped.
    static func canvas(for frames: [URL], options: Options) throws -> FrameCanvas {
        if options.sizeMismatch == .refuse {
            // Throws naming the first frame that differs.
            _ = try FrameReader.resolveCanvas(.requireUniform, for: frames)
        }
        guard let first = frames.first else { throw Failure.nothingToCombine }
        let size = try FrameReader.pixelSize(of: first)
        guard let cap = options.longestEdge, size.longestSide > cap else {
            return options.sizeMismatch == .refuse ? .requireUniform : .fitFirstFrame
        }
        let scale = Double(cap) / Double(size.longestSide)
        return .fixed(PixelSize(
            width: max(1, Int((Double(size.width) * scale).rounded())),
            height: max(1, Int((Double(size.height) * scale).rounded()))))
    }

    /// The bitrate a video is asked for, from its size, rate and the quality
    /// slider.
    ///
    /// A bitrate rather than `.quality`, deliberately: Lathe forwards `.quality`
    /// as VideoToolbox's `Quality` property, and an H.264 encoder that does not
    /// support it — the iOS Simulator's, at least — makes `AVAssetWriterInput`
    /// raise an Objective-C exception, which no Swift `catch` stops. A bitrate
    /// is understood by every encoder.
    static func videoBitrate(
        canvas: FrameCanvas, first: URL, frameRate: Double, options: Options
    ) throws -> Int {
        let size: PixelSize
        if case .fixed(let fixed) = canvas {
            size = fixed
        } else {
            size = try FrameReader.pixelSize(of: first)
        }
        // Bits per pixel per frame: about 0.04 (rough) to 0.2 (near
        // transparent) for H.264; HEVC needs roughly 60% of that.
        let quality = min(max(options.quality, 0), 1)
        var bitsPerPixel = 0.04 + 0.16 * quality
        if options.videoCodec == .hevc { bitsPerPixel *= 0.6 }
        let bitrate = Double(size.pixelCount) * max(frameRate, 1) * bitsPerPixel
        return max(200_000, Int(bitrate.rounded()))
    }

    static func frameDelays(_ timing: Timing, perFrame: [Double]) -> FrameDelays {
        switch timing {
        case .framesPerSecond(let rate): return .framesPerSecond(rate)
        case .delay(let seconds): return .uniform(seconds: seconds)
        case .keepSource: return .perFrame(perFrame)
        }
    }

    /// A video has one frame rate. Source timing becomes the average rate,
    /// which is exact for the usual animation whose delays are all equal.
    static func videoFrameRate(_ timing: Timing, delays: [Double?]) -> Double {
        switch timing {
        case .framesPerSecond(let rate):
            return rate
        case .delay(let seconds):
            return seconds > 0 ? 1 / seconds : 10
        case .keepSource(let fallback):
            let resolved = delays.map { $0 ?? fallback }.map {
                $0 <= ImageInspector.zeroDelayThreshold ? ImageInspector.zeroDelayReplacement : $0
            }
            let total = resolved.reduce(0, +)
            return total > 0 ? Double(resolved.count) / total : 10
        }
    }

    static func uniqueURL(in directory: URL, name: String, extension ext: String) -> URL {
        let base = name.isEmpty ? "Combined" : name
        var candidate = directory.appendingPathComponent(base).appendingPathExtension(ext)
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(base) \(counter)").appendingPathExtension(ext)
            counter += 1
        }
        return candidate
    }
}
