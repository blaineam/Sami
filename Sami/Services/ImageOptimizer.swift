import Foundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Lathe
import os

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Service for optimizing images (HEIF conversion, JPEG/PNG compression, GIF optimization)
actor ImageOptimizer {
    private let softwareRendering: Bool

    /// - Parameter softwareRendering: render RAW on the CPU. An iPhone may not
    ///   submit GPU work while Sami is in the background, so a background run
    ///   asks for this; it is slower, and it is allowed.
    init(softwareRendering: Bool = false) {
        self.softwareRendering = softwareRendering
    }

    // MARK: - Main Optimization Entry Point

    /// Bytes, and what they actually are.
    ///
    /// The format has to travel with the data. Every still path used to write
    /// HEIF no matter what was asked for, so callers could hardcode `.heic` —
    /// or, in a couple of places, leave the source's `.jpg` on a file that was
    /// now HEIF. Once the format is a real choice, a caller that renames by
    /// guesswork produces a mislabelled file.
    struct Output: Sendable {
        let data: Data

        /// What to call the file. Not always derivable from a chosen format:
        /// the PNG path picks its own container per image — animation and
        /// alpha keep PNG, everything else becomes HEIF — and GIF stays GIF.
        let fileExtension: String

        /// The chosen format, when one was honoured. Nil when the path
        /// decided for itself.
        let format: OutputFormat?

        init(data: Data, format: OutputFormat) {
            self.data = data
            self.fileExtension = format.fileExtension
            self.format = format
        }

        init(data: Data, fileExtension: String) {
            self.data = data
            self.fileExtension = fileExtension
            self.format = nil
        }
    }

    /// Optimize image data based on source type and settings.
    ///
    /// Returns bytes only, for callers that hand them straight to a preview or
    /// to the Photos library and never name a file. Anything writing to disk
    /// wants ``optimize(data:sourceType:settings:)`` instead.
    func optimizeImage(
        data: Data,
        sourceType: MediaResourceType,
        settings: OptimizationSettings
    ) async throws -> Data {
        try await optimize(data: data, sourceType: sourceType, settings: settings).data
    }

    /// Optimize image data, reporting the format that came out.
    func optimize(
        data: Data,
        sourceType: MediaResourceType,
        settings: OptimizationSettings
    ) async throws -> Output {
        // RAW is only ever developed from a file: see `optimizeRAW(at:settings:quality:)`.
        if sourceType == .raw {
            return try await optimizeRAW(data: data, settings: settings)
        }
        do {
            if settings.visuallyLosslessImages, Self.canSearchQuality(data: data, sourceType: sourceType) {
                return try await optimizeVisuallyLossless(data: data, sourceType: sourceType, settings: settings)
            }
            return try await optimize(data: data, sourceType: sourceType, settings: settings, quality: nil)
        } catch GainMaps.WriteError.mapNotWritable {
            // Preserve HDR is on and the HDR cannot be written, so the photo
            // stays as it is: unchanged bytes are "not smaller" to every caller.
            Self.logger.notice("left unchanged: this system would not write the photo's gain map")
            return Output(data: data, fileExtension: Self.unchangedExtension(for: sourceType))
        }
    }

    /// The pipeline at one quality. `quality` replaces the image quality; `nil`
    /// uses the settings. RAW never comes through here.
    private func optimize(
        data: Data,
        sourceType: MediaResourceType,
        settings: OptimizationSettings,
        quality: Double?
    ) async throws -> Output {
        switch sourceType {
        case .jpeg, .heif:
            // HEIF arrives here only as the still of a Live Photo; a plain
            // HEIF photo is already as small as this would make it.
            let quality = quality ?? settings.imageQuality
            return try await encodeStill(
                data: data, quality: quality, settings: settings,
                fallback: {
                    try self.optimizeJPEG(
                        data: data, quality: quality, keepGainMaps: settings.preserveImageHDR)
                })
        case .png:
            // Alpha and animation both have to survive, and neither WebP (this
            // build encodes stills only) nor the HEIF path can promise that —
            // so PNG keeps its own pipeline, which already chooses per image
            // and now says which way it went.
            var settings = settings
            if let quality { settings.imageQuality = quality }
            return try await optimizePNGReporting(data: data, settings: settings)
        case .gif:
            return Output(
                data: try optimizeGIF(data: data, settings: settings), fileExtension: "gif")
        case .webp:
            return try await optimizeWebP(data: data, quality: quality ?? settings.imageQuality)
        default:
            throw ImageOptimizerError.unsupportedFormat
        }
    }

    // MARK: - Visually Lossless

    private static let logger = Logger(subsystem: "com.blainemiller.Sami", category: "VisuallyLossless")

    /// The qualities searched. Below 0.3 no still codec here is anywhere near
    /// invisible, so trying there only spends time.
    static let visuallyLosslessSearch = QualitySearch(range: 0.3...0.98, maximumAttempts: 6)

    /// Whether a quality search means anything for this file: a lossy re-encode
    /// of a single still. A GIF is palette work, and an animated or transparent
    /// PNG is kept lossless, so neither has a quality to search.
    static func canSearchQuality(data: Data, sourceType: MediaResourceType) -> Bool {
        switch sourceType {
        case .raw, .jpeg, .heif:
            return true
        case .png, .webp:
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetCount(source) == 1 else { return false }
            if sourceType == .webp { return true }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            return (properties?[kCGImagePropertyHasAlpha] as? Bool) != true
        default:
            return false
        }
    }

    /// Encodes at the lowest quality whose result looks the same as the
    /// original, chosen for this picture alone.
    ///
    /// When nothing in range passes, the original comes back unchanged — and
    /// unchanged bytes are "not smaller", so every caller keeps the file.
    private func optimizeVisuallyLossless(
        data: Data,
        sourceType: MediaResourceType,
        settings: OptimizationSettings
    ) async throws -> Output {
        let prepared = try VisualComparison.Reference(data: data)
        let outcome = try await Self.visuallyLosslessSearch.run { quality in
            let output = try await self.optimize(
                data: data, sourceType: sourceType, settings: settings, quality: quality)
            return (output, try prepared.similarity(ofImageData: output.data))
        }
        if let output = outcome.output {
            Self.logger.info(
                "visually lossless at \(outcome.value ?? 0, privacy: .public) after \(outcome.attempts.count) tries")
            return output
        }
        return Output(data: data, fileExtension: Self.unchangedExtension(for: sourceType))
    }

    private static func unchangedExtension(for sourceType: MediaResourceType) -> String {
        switch sourceType {
        case .png: return "png"
        case .webp: return "webp"
        case .raw: return "dng"
        case .heif: return "heic"
        default: return "jpg"
        }
    }

    /// Writes a single still in the configured format.
    ///
    /// With Preserve HDR on, a photo's gain maps go with it into HEIF, JPEG and
    /// AVIF. WebP cannot hold one here, so WebP output is SDR.
    ///
    /// `fallback` is the format-agnostic HEIF path that was here before, used
    /// whenever the chosen format is a HEIF flavour or cannot be produced on
    /// this system. An unavailable format degrades to HEIF rather than
    /// failing: the person asked for a smaller file, not for an error.
    private func encodeStill(
        data: Data,
        quality: Double,
        settings: OptimizationSettings,
        fallback: () async throws -> Data
    ) async throws -> Output {
        let format = settings.rawOutputFormat
        guard format.isAvailable else {
            return Output(data: try await fallback(), format: .heifMax)
        }

        switch format {
        case .heifMax, .heifHigh:
            return Output(data: try await fallback(), format: format)
        case .webp:
            // WebP output is a Miller Suite feature; this is the one place any
            // task, quick task or shortcut writes it, so the gate lives here.
            try await SamiSuite.requireEntitled(.webpOutput)
            // Lathe's vendored encoder, because ImageIO has no WebP encoder at
            // all — this is the one still format Apple's frameworks cannot
            // write. Metadata does not survive it; see LatheWebP.
            return Output(
                data: try await LatheWebP.encode(data: data, quality: quality),
                format: .webp)
        case .jpeg:
            return Output(
                data: try reencode(
                    data: data, as: format, quality: quality,
                    keepGainMaps: settings.preserveImageHDR),
                format: format)
        case .avif:
            if settings.preserveImageHDR, let source = CGImageSourceCreateWithData(data as CFData, nil) {
                let maps = GainMaps(source: source)
                if !maps.isEmpty {
                    if let avif = try encodeAVIF(source: source, keeping: maps, quality: quality) {
                        return Output(data: avif, format: format)
                    }
                    // A map that cannot be turned to match the picture: HEIF
                    // keeps both as they are stored.
                    return Output(data: try await fallback(), format: .heifMax)
                }
            }
            return Output(data: try encodeAVIF(data: data, quality: quality), format: format)
        }
    }

    /// AVIF with its gain maps, which Lathe's encoder does not carry.
    ///
    /// ImageIO writes this one, under the two rules that make Lathe's output
    /// readable everywhere: even dimensions, and a rotated photo turned upright
    /// (ImageIO's AVIF does not keep the orientation tag). The crop is the same
    /// one — the shown picture's last column or row — and the maps are turned
    /// with the pixels. Nil when a map cannot be.
    private func encodeAVIF(
        source: CGImageSource, keeping maps: GainMaps, quality: Double
    ) throws -> Data? {
        try autoreleasepool {
            guard var cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw ImageOptimizerError.loadFailed
            }
            var properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any] ?? [:]
            let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)
                .flatMap { CGImagePropertyOrientation(rawValue: $0.uint32Value) } ?? .up
            guard let turnedMaps = maps.transformed(for: orientation) else { return nil }

            if orientation != .up {
                let turned = CIImage(cgImage: cgImage).oriented(orientation)
                let colorSpace = cgImage.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
                    ?? CGColorSpace(name: CGColorSpace.sRGB)!
                let renderer = CIContext(options: [
                    .useSoftwareRenderer: softwareRendering, .cacheIntermediates: false
                ])
                guard let rendered = renderer.createCGImage(
                    turned, from: turned.extent, format: .RGBA8, colorSpace: colorSpace)
                else { throw ImageOptimizerError.renderFailed }
                cgImage = rendered
                properties[kCGImagePropertyOrientation] = 1
                if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                    tiff[kCGImagePropertyTIFFOrientation] = 1
                    properties[kCGImagePropertyTIFFDictionary] = tiff
                }
            }
            let even = CGRect(x: 0, y: 0, width: cgImage.width & ~1, height: cgImage.height & ~1)
            if Int(even.width) != cgImage.width || Int(even.height) != cgImage.height {
                // `cropping(to:)` is in top-left coordinates.
                guard let cropped = cgImage.cropping(to: even) else {
                    throw ImageOptimizerError.renderFailed
                }
                cgImage = cropped
            }

            guard let identifier = EncodeSupport.shared.destinationTypeIdentifier(
                for: OutputFormat.avif.latheFormat) else {
                throw ImageOptimizerError.destinationCreationFailed
            }
            // ImageIO's AVIF encoder refuses a lossy quality of exactly 1.
            properties[kCGImageDestinationLossyCompressionQuality] = min(quality, 0.99)
            return try write(turnedMaps, as: identifier as CFString) {
                CGImageDestinationAddImage($0, cgImage, properties as CFDictionary)
            }
        }
    }

    /// AVIF through Lathe's encoder rather than a bare ImageIO call.
    ///
    /// ImageIO writes odd-sized AVIF that only Apple's decoder reads — libavif,
    /// the decoder in Chrome and Firefox, shows it a pixel too large or refuses
    /// it outright. Lathe crops the last column or row of the picture as shown
    /// (baking a rotated photo upright first) and keeps the metadata, so a file
    /// Sami writes opens wherever it is sent. Its visual comparison knows about
    /// the crop, so the quality search is not charged for it.
    private func encodeAVIF(data: Data, quality: Double) throws -> Data {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sami-avif-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source")
        let destination = directory.appendingPathComponent("out.avif")
        try data.write(to: source)
        try ImageEncoder().encode(ImageEncodeRequest(
            source: source, destination: destination, format: .avif,
            quality: .quality(quality), metadata: .preserveAll))
        return try Data(contentsOf: destination)
    }

    /// An ImageIO re-encode into a named type, preserving what metadata the
    /// destination will take.
    private func reencode(
        data: Data, as format: OutputFormat, quality: Double, keepGainMaps: Bool
    ) throws -> Data {
        // Asked of Lathe rather than spelled out here, because AVIF has no
        // UTType constant in any SDK and can only be named by its raw
        // identifier.
        guard let identifier = EncodeSupport.shared.destinationTypeIdentifier(for: format.latheFormat) else {
            throw ImageOptimizerError.destinationCreationFailed
        }
        return try recompress(data, as: identifier as CFString, quality: quality, keepGainMaps: keepGainMaps)
    }

    /// The first picture of `data` as `type`, with its metadata and, when
    /// asked, its gain maps.
    private func recompress(
        _ data: Data, as type: CFString, quality: Double?, keepGainMaps: Bool
    ) throws -> Data {
        // CGImageSource, CGImage, and NSMutableData are all ObjC-backed and hold large
        // uncompressed pixel buffers. Draining an autoreleasepool around the encode
        // keeps peak memory at ~one image's decoded bitmap instead of letting it
        // accumulate across files in a batch.
        try autoreleasepool {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw ImageOptimizerError.loadFailed
            }

            var options: [CFString: Any] = [:]
            if let quality { options[kCGImageDestinationLossyCompressionQuality] = quality }
            // Preserve all metadata (EXIF, TIFF, GPS, IPTC, orientation, etc.)
            mergeSourceMetadata(from: source, into: &options)

            let maps = keepGainMaps ? GainMaps(source: source) : .noMaps
            return try write(maps, as: type) {
                CGImageDestinationAddImage($0, cgImage, options as CFDictionary)
            }
        }
    }

    /// ``GainMaps/encode(as:addPicture:)``, in this optimizer's errors. A map
    /// that cannot be written is left to the entry point to deal with.
    private func write(
        _ maps: GainMaps, as type: CFString, addPicture: (CGImageDestination) -> Void
    ) throws -> Data {
        do {
            return try maps.encode(as: type, addPicture: addPicture)
        } catch GainMaps.WriteError.noDestination {
            throw ImageOptimizerError.destinationCreationFailed
        } catch GainMaps.WriteError.finalizeFailed {
            throw ImageOptimizerError.finalizeFailed
        }
    }

    // MARK: - Metadata Helpers

    /// Merge source image metadata into a destination options dictionary.
    ///
    /// `CGImageDestinationAddImage` accepts metadata keys (such as `kCGImagePropertyOrientation`,
    /// `kCGImagePropertyExifDictionary`, `kCGImagePropertyTIFFDictionary`, `kCGImagePropertyGPSDictionary`,
    /// `kCGImagePropertyIPTCDictionary`, etc.) as **top-level** entries in its properties dictionary.
    /// This helper copies every key from the source properties into the options dict, without
    /// overwriting keys that are already present (e.g. compression quality).
    private func mergeSourceMetadata(
        from source: CGImageSource,
        index: Int = 0,
        into options: inout [CFString: Any]
    ) {
        guard let metadata = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] else {
            return
        }

        for (key, value) in metadata {
            if options[key] == nil {
                options[key] = value
            }
        }
    }

    // MARK: - RAW

    /// A RAW held as bytes — a Photos item, a Shortcuts input — spooled to a
    /// file and developed from there, at the output format's own quality.
    private func optimizeRAW(data: Data, settings: OptimizationSettings) async throws -> Output {
        let scratch = try Self.makeRAWScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        // Core Image picks its decoder by the name's extension.
        let type = CGImageSourceCreateWithData(data as CFData, nil)
            .flatMap(CGImageSourceGetType)
            .flatMap { UTType($0 as String) }
        let file = scratch.appendingPathComponent("source")
            .appendingPathExtension(type?.preferredFilenameExtension ?? "dng")
        try data.write(to: file)
        return try await optimizeRAW(at: file, settings: settings, quality: settings.rawOutputFormat.quality)
    }

    /// A RAW file developed from disk, in the configured format.
    ///
    /// Quality is `quality` when given (tasks and Shortcuts use the output
    /// format's own), else `settings.imageQuality` — the one set in Quick
    /// Optimization. Visually lossless picks its own over either.
    ///
    /// From a URL because the same development from `Data` holds several
    /// uncompressed copies of the picture at once: a 32 MP CR3 peaked at about
    /// 2.5 GB that way and under 1 GB through `CIRAWFilter(imageURL:)` with a
    /// tiled encode. The first is enough to have iOS end the app.
    func optimizeRAW(
        at url: URL, settings: OptimizationSettings, quality fixedQuality: Double? = nil
    ) async throws -> Output {
        let scratch = try Self.makeRAWScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        let format = settings.rawOutputFormat.isAvailable ? settings.rawOutputFormat : .heifMax

        // A file that is already a picture with a gain map — an edited RAW's
        // rendering — is re-encoded like any still. Developing it through Core
        // Image would leave the map behind.
        if settings.preserveImageHDR, format != .webp, let type = Self.gainMapStillType(at: url) {
            var still = settings
            still.rawOutputFormat = format
            still.imageQuality = fixedQuality ?? settings.imageQuality
            return try await optimize(
                data: try Data(contentsOf: url, options: .mappedIfSafe),
                sourceType: type, settings: still)
        }

        func develop(quality: Double) async throws -> Output {
            switch format {
            case .heifMax, .heifHigh, .jpeg:
                return Output(
                    data: try developRAW(at: url, into: scratch, format: format,
                                         quality: quality, tenBit: settings.tenBitRAW),
                    format: format)
            case .webp, .avif:
                // Neither encoder takes Core Image's tiles, so they are fed a
                // full-quality development of the picture.
                let developed = try developRAW(at: url, into: scratch, format: .heifMax,
                                               quality: 1, tenBit: false)
                if format == .webp {
                    return Output(data: try await LatheWebP.encode(data: developed, quality: quality),
                                  format: .webp)
                }
                return Output(data: try encodeAVIF(data: developed, quality: quality), format: .avif)
            }
        }

        guard settings.visuallyLosslessImages else {
            return try await develop(quality: fixedQuality ?? settings.imageQuality)
        }
        // A RAW file's pixels depend on how it is developed, so it is compared
        // with its own development at full quality rather than with ImageIO's.
        let reference = try developRAW(at: url, into: scratch, format: .heifMax,
                                       quality: 1, tenBit: settings.tenBitRAW)
        let prepared = try VisualComparison.Reference(data: reference)
        let outcome = try await Self.visuallyLosslessSearch.run { quality in
            let output = try await develop(quality: quality)
            return (output, try prepared.similarity(ofImageData: output.data))
        }
        if let output = outcome.output {
            Self.logger.info(
                "visually lossless at \(outcome.value ?? 0, privacy: .public) after \(outcome.attempts.count) tries")
            return output
        }
        return Output(data: try Data(contentsOf: url, options: .mappedIfSafe),
                      fileExtension: url.pathExtension.lowercased())
    }

    /// The still type of a file that is not a camera RAW and carries a gain
    /// map; nil for anything else.
    private static func gainMapStillType(at url: URL) -> MediaResourceType? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }),
              !type.conforms(to: .rawImage),
              !GainMaps(source: source).isEmpty
        else { return nil }
        return type.conforms(to: .jpeg) ? .jpeg : .heif
    }

    private static func makeRAWScratchDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sami-raw-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// The upright, full-size picture in a file handed over as RAW.
    ///
    /// A camera RAW is developed by the RAW engine or not at all: ImageIO will
    /// often open one it cannot develop and hand back the small embedded
    /// preview, and a task would put that in the original's place. A file that
    /// is not a RAW — an edited RAW in Photos arrives as its rendering — is
    /// read as the picture it is.
    private static func rawPicture(at url: URL) throws -> CIImage {
        let type = CGImageSourceCreateWithURL(url as CFURL, nil)
            .flatMap(CGImageSourceGetType)
            .flatMap { UTType($0 as String) }
        let image: CIImage?
        if let type, !type.conforms(to: .rawImage) {
            image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true])
        } else {
            image = CIRAWFilter(imageURL: url)?.outputImage
        }
        // Handed nonsense, the RAW engine answers with an empty picture.
        guard let image, !image.extent.isEmpty, !image.extent.isInfinite else {
            throw ImageOptimizerError.rawUnsupported
        }
        return image
    }

    private func developRAW(
        at url: URL, into scratch: URL, format: OutputFormat, quality: Double, tenBit: Bool
    ) throws -> Data {
        try autoreleasepool {
            let image = try Self.rawPicture(at: url)
            // Its own context, so nothing is kept between pictures.
            let renderer = CIContext(options: [
                .useSoftwareRenderer: softwareRendering,
                .cacheIntermediates: false, .memoryTarget: 64
            ])

            // Everything the file says about itself — camera, dates, location —
            // over what Core Image carried through.
            var properties = image.properties
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               let own = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] {
                properties.merge(own) { _, theirs in theirs }
            }
            // The pixels come out upright, so the tags must say so too.
            properties[kCGImagePropertyOrientation as String] = 1
            if var tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
                tiff[kCGImagePropertyTIFFOrientation as String] = 1
                properties[kCGImagePropertyTIFFDictionary as String] = tiff
            }
            let tagged = image.settingProperties(properties)

            let destination = scratch.appendingPathComponent(UUID().uuidString)
            let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
            let options = [
                CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality
            ]
            if format == .jpeg {
                try renderer.writeJPEGRepresentation(
                    of: tagged, to: destination, colorSpace: colorSpace, options: options)
            } else if tenBit {
                try renderer.writeHEIF10Representation(
                    of: tagged, to: destination, colorSpace: colorSpace, options: options)
            } else {
                try renderer.writeHEIFRepresentation(
                    of: tagged, to: destination, format: .RGBA8, colorSpace: colorSpace, options: options)
            }
            return try Data(contentsOf: destination)
        }
    }

    // MARK: - JPEG Optimization

    /// Re-encode JPEG with optimized quality settings. HEIF comes out: better
    /// quality at the same file size.
    func optimizeJPEG(data: Data, quality: Double, keepGainMaps: Bool = true) throws -> Data {
        try recompress(
            data, as: UTType.heic.identifier as CFString, quality: quality,
            keepGainMaps: keepGainMaps)
    }

    // MARK: - PNG Optimization

    /// Optimize PNG with lossy compression while preserving animation
    func optimizePNG(data: Data, settings: OptimizationSettings) async throws -> Data {
        try await optimizePNGReporting(data: data, settings: settings).data
    }

    /// The PNG pipeline, saying which container it settled on.
    private func optimizePNGReporting(
        data: Data, settings: OptimizationSettings
    ) async throws -> Output {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw ImageOptimizerError.loadFailed
        }

        let frameCount = CGImageSourceGetCount(source)

        // Animated PNG path is async because it may yield between frames — let it
        // handle its own autoreleasepool granularity.
        if frameCount > 1 {
            return Output(
                data: try await optimizeAnimatedPNG(
                    source: source, frameCount: frameCount, quality: settings.imageQuality),
                fileExtension: "png")
        }

        // Single-frame path is entirely synchronous CoreImage work — wrap it so the
        // decoded bitmap and destination buffer drop immediately on return.
        return try autoreleasepool {
            guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw ImageOptimizerError.loadFailed
            }

            let hasAlpha = cgImage.alphaInfo != .none && cgImage.alphaInfo != .noneSkipLast && cgImage.alphaInfo != .noneSkipFirst
            if hasAlpha {
                return Output(
                    data: try optimizePNGWithPalette(source: source, cgImage: cgImage),
                    fileExtension: "png")
            }

            return Output(
                data: try recompress(
                    data, as: UTType.heic.identifier as CFString,
                    quality: settings.imageQuality, keepGainMaps: settings.preserveImageHDR),
                format: .heifMax)
        }
    }

    /// Optimize animated PNG while preserving animation
    private func optimizeAnimatedPNG(source: CGImageSource, frameCount: Int, quality: Double) async throws -> Data {
        let outputData = NSMutableData()

        guard let destination = CGImageDestinationCreateWithData(
            outputData as CFMutableData,
            UTType.png.identifier as CFString,
            frameCount,
            nil
        ) else {
            throw ImageOptimizerError.destinationCreationFailed
        }

        // Copy global properties (loop count, etc.)
        if let globalProps = CGImageSourceCopyProperties(source, nil) {
            CGImageDestinationSetProperties(destination, globalProps)
        }

        // Process each frame inside its own autoreleasepool — decoded frame bitmaps
        // are large and cumulative. Without per-frame draining, a 60-frame APNG would
        // hold 60 uncompressed copies in memory by the time it finalized.
        for i in 0..<frameCount {
            autoreleasepool {
                guard let cgImage = CGImageSourceCreateImageAtIndex(source, i, nil) else {
                    return
                }
                let frameProps = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any]
                CGImageDestinationAddImage(destination, cgImage, frameProps as CFDictionary?)
            }
        }

        guard CGImageDestinationFinalize(destination) else {
            throw ImageOptimizerError.finalizeFailed
        }

        return outputData as Data
    }

    /// Optimize PNG using palette reduction (for alpha-containing images)
    private func optimizePNGWithPalette(source: CGImageSource, cgImage: CGImage) throws -> Data {
        // For now, just re-encode with maximum compression
        // A more sophisticated implementation would use color quantization
        let outputData = NSMutableData()

        guard let destination = CGImageDestinationCreateWithData(
            outputData as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw ImageOptimizerError.destinationCreationFailed
        }

        // Preserve all metadata from the source PNG
        var options: [CFString: Any] = [:]
        mergeSourceMetadata(from: source, into: &options)

        CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)

        guard CGImageDestinationFinalize(destination) else {
            throw ImageOptimizerError.finalizeFailed
        }

        return outputData as Data
    }

    // MARK: - WebP

    /// What optimizing a WebP means: **a smaller WebP, or the same file.**
    ///
    /// - **It stays WebP**, whatever still format the settings name. A WebP
    ///   exists because it is going somewhere HEIF is not read — a website, a
    ///   chat app, another platform — and turning it into HEIF to save bytes
    ///   breaks the one thing it was for. The same reasoning keeps a GIF a GIF.
    /// - **It is re-encoded at the image quality setting**, through Lathe's
    ///   vendored libwebp, and the caller keeps it only if it came out smaller,
    ///   as with every other still. A lossless WebP typically shrinks a great
    ///   deal; an already-lossy one often does not, and is then left alone.
    /// - **An animated WebP stays animated.** It is re-encoded frame by frame
    ///   with its own timing and loop count through Lathe's animation writer.
    ///   Flattening it to its first frame would destroy it, so if animation
    ///   cannot be written here the original comes back unchanged — and
    ///   unchanged bytes are "not smaller", so every caller keeps it.
    /// - **Metadata survives** where it was present: Lathe's WebP writer
    ///   carries EXIF and XMP.
    func optimizeWebP(data: Data, quality: Double) async throws -> Output {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else {
            throw ImageOptimizerError.loadFailed
        }
        if CGImageSourceGetCount(source) > 1 {
            guard EncodeSupport.shared.canEncodeAnimated(.webp),
                  let reencoded = try? await AnimatedImage.reencodeWebP(data, quality: quality)
            else {
                return Output(data: data, fileExtension: "webp")
            }
            return Output(data: reencoded, format: .webp)
        }
        guard LatheWebP.isAvailable else {
            return Output(data: data, fileExtension: "webp")
        }
        return Output(
            data: try await LatheWebP.encode(data: data, quality: quality),
            format: .webp)
    }

    // MARK: - GIF Optimization

    /// Optimize GIF from data
    func optimizeGIF(data: Data, settings: OptimizationSettings) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw ImageOptimizerError.loadFailed
        }

        let frameCount = CGImageSourceGetCount(source)
        let outputData = NSMutableData()

        guard let destination = CGImageDestinationCreateWithData(
            outputData as CFMutableData,
            UTType.gif.identifier as CFString,
            frameCount,
            nil
        ) else {
            throw ImageOptimizerError.destinationCreationFailed
        }

        // Copy global GIF properties with quality reduction
        if let globalProps = CGImageSourceCopyProperties(source, nil) as? [String: Any] {
            var mutableProps = globalProps
            // Reduce color palette for smaller file size
            if var gifDict = mutableProps[kCGImagePropertyGIFDictionary as String] as? [String: Any] {
                gifDict[kCGImagePropertyGIFLoopCount as String] = globalProps[kCGImagePropertyGIFDictionary as String]
                mutableProps[kCGImagePropertyGIFDictionary as String] = gifDict
            }
            CGImageDestinationSetProperties(destination, mutableProps as CFDictionary)
        }

        // Drain the autoreleasepool per frame — GIF frames decode into full bitmaps,
        // so a 100-frame animation with 10 MB bitmaps would otherwise hold a gigabyte
        // in flight until the outer function returns.
        for i in 0..<frameCount {
            autoreleasepool {
                guard let cgImage = CGImageSourceCreateImageAtIndex(source, i, nil) else {
                    return
                }
                var frameProps: [String: Any] = [:]
                if let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [String: Any] {
                    frameProps = props
                }
                CGImageDestinationAddImage(destination, cgImage, frameProps as CFDictionary)
            }
        }

        guard CGImageDestinationFinalize(destination) else {
            throw ImageOptimizerError.finalizeFailed
        }

        return outputData as Data
    }

    /// Optimize GIF file
    func optimizeGIF(at url: URL, settings: OptimizationSettings) async throws -> Data {
        #if os(macOS)
        // On macOS, try to use bundled gifski if available
        if let gifskiPath = Bundle.main.path(forResource: "gifski", ofType: nil) {
            return try await optimizeGIFWithGifski(at: url, gifskiPath: gifskiPath)
        }
        #endif

        // Fallback to native GIF optimization
        return try optimizeGIFNative(at: url)
    }

    #if os(macOS)
    /// Timeout for gifski process (120 seconds)
    private static let gifskiTimeoutSeconds: Double = 120

    /// Optimize GIF using bundled gifski tool (macOS only)
    private func optimizeGIFWithGifski(at url: URL, gifskiPath: String) async throws -> Data {
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("gif")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: gifskiPath)
        process.arguments = [
            "--output", outputURL.path,
            "--quality", "80",
            url.path
        ]

        try process.run()

        // Wait with timeout to prevent indefinite hangs on malformed input
        let timeoutSeconds = Self.gifskiTimeoutSeconds
        let completed = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let hasResumed = OSAllocatedUnfairLock(initialState: false)
            let timer = DispatchSource.makeTimerSource(queue: .global())
            timer.schedule(deadline: .now() + timeoutSeconds)
            timer.setEventHandler {
                process.terminate()
                let alreadyResumed = hasResumed.withLock { val -> Bool in
                    let was = val; val = true; return was
                }
                if !alreadyResumed { continuation.resume(returning: false) }
            }
            timer.resume()

            process.terminationHandler = { _ in
                timer.cancel()
                let alreadyResumed = hasResumed.withLock { val -> Bool in
                    let was = val; val = true; return was
                }
                if !alreadyResumed { continuation.resume(returning: true) }
            }
        }

        guard completed, process.terminationStatus == 0 else {
            try? FileManager.default.removeItem(at: outputURL)
            // Fallback to native
            return try optimizeGIFNative(at: url)
        }

        // Validate output size before loading into memory (500MB cap)
        let attrs = try FileManager.default.attributesOfItem(atPath: outputURL.path)
        let fileSize = attrs[.size] as? Int64 ?? 0
        guard fileSize > 0, fileSize < 500_000_000 else {
            try? FileManager.default.removeItem(at: outputURL)
            return try optimizeGIFNative(at: url)
        }

        // The optimized output is about to be returned as a single Data that callers
        // will write back to disk. Read it eagerly (not mapped) so we can delete the
        // temp file immediately — mapped reads would keep the file descriptor open and
        // the temp stays around until GC drops the mapping.
        let optimizedData = try Data(contentsOf: outputURL)
        try? FileManager.default.removeItem(at: outputURL)

        return optimizedData
    }
    #endif

    /// Native GIF optimization (cross-platform)
    private func optimizeGIFNative(at url: URL) throws -> Data {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)

        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw ImageOptimizerError.loadFailed
        }

        let frameCount = CGImageSourceGetCount(source)
        let outputData = NSMutableData()

        guard let destination = CGImageDestinationCreateWithData(
            outputData as CFMutableData,
            UTType.gif.identifier as CFString,
            frameCount,
            nil
        ) else {
            throw ImageOptimizerError.destinationCreationFailed
        }

        // Copy global GIF properties
        if let globalProps = CGImageSourceCopyProperties(source, nil) {
            CGImageDestinationSetProperties(destination, globalProps)
        }

        // Per-frame autoreleasepool — see the GIF + APNG paths above for rationale.
        for i in 0..<frameCount {
            autoreleasepool {
                guard let cgImage = CGImageSourceCreateImageAtIndex(source, i, nil) else {
                    return
                }
                let frameProps = CGImageSourceCopyPropertiesAtIndex(source, i, nil)
                CGImageDestinationAddImage(destination, cgImage, frameProps)
            }
        }

        guard CGImageDestinationFinalize(destination) else {
            throw ImageOptimizerError.finalizeFailed
        }

        return outputData as Data
    }

    // MARK: - Estimation

    /// Estimate the size of an optimized image
    func estimateOptimizedSize(
        originalSize: Int64,
        sourceType: MediaResourceType,
        settings: OptimizationSettings
    ) -> Int64 {
        switch sourceType {
        case .raw:
            // RAW to HEIF typically reduces to 10-20% of original
            return Int64(Double(originalSize) * 0.15)
        case .jpeg:
            // JPEG to HEIF with re-encoding
            let qualityFactor = settings.imageQuality
            return Int64(Double(originalSize) * qualityFactor * 0.7)
        case .png:
            // PNG to HEIF (or optimized PNG)
            return Int64(Double(originalSize) * 0.4)
        case .gif:
            // GIF optimization
            return Int64(Double(originalSize) * 0.6)
        case .webp:
            // Mostly already lossy; a lossless one is where the saving is.
            return Int64(Double(originalSize) * 0.8)
        default:
            return originalSize
        }
    }
}

// MARK: - Errors

enum ImageOptimizerError: LocalizedError {
    case unsupportedFormat
    case rawUnsupported
    case loadFailed
    case destinationCreationFailed
    case renderFailed
    case finalizeFailed
    case compressionFailed

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat:
            return String(localized: "Image format is not supported for optimization")
        case .rawUnsupported:
            return String(localized: "This camera's RAW format can't be read on this device.")
        case .loadFailed:
            return String(localized: "Failed to load image data")
        case .destinationCreationFailed:
            return String(localized: "Failed to create image destination")
        case .renderFailed:
            return String(localized: "Failed to render image")
        case .finalizeFailed:
            return String(localized: "Failed to finalize image encoding")
        case .compressionFailed:
            return String(localized: "Image compression failed")
        }
    }
}
