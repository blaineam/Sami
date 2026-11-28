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
    private let context: CIContext

    /// - Parameter softwareRendering: render RAW on the CPU. An iPhone may not
    ///   submit GPU work while Sami is in the background, so a background run
    ///   asks for this; it is slower, and it is allowed.
    init(softwareRendering: Bool = false) {
        context = CIContext(options: [
            .useSoftwareRenderer: softwareRendering,
            .highQualityDownsample: true
        ])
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
        if settings.visuallyLosslessImages, Self.canSearchQuality(data: data, sourceType: sourceType) {
            return try await optimizeVisuallyLossless(data: data, sourceType: sourceType, settings: settings)
        }
        return try await optimize(data: data, sourceType: sourceType, settings: settings, quality: nil)
    }

    /// The pipeline at one quality. `quality` replaces both the image quality
    /// and a RAW format's fixed one; `nil` uses the settings.
    private func optimize(
        data: Data,
        sourceType: MediaResourceType,
        settings: OptimizationSettings,
        quality: Double?
    ) async throws -> Output {
        switch sourceType {
        case .raw:
            return try await encodeStill(
                data: data, quality: quality ?? settings.rawOutputFormat.quality, settings: settings,
                fallback: { try await self.convertRAWToHEIF(data: data, settings: settings, quality: quality) })
        case .jpeg, .heif:
            // HEIF arrives here only as the still of a Live Photo; a plain
            // HEIF photo is already as small as this would make it.
            let quality = quality ?? settings.imageQuality
            return try await encodeStill(
                data: data, quality: quality, settings: settings,
                fallback: { try self.optimizeJPEG(data: data, quality: quality) })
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
        // A RAW file's pixels depend on how it is developed, so it is compared
        // with its own development at full quality rather than with ImageIO's.
        let reference = sourceType == .raw
            ? try await optimize(data: data, sourceType: sourceType, settings: settings, quality: 1).data
            : data
        let prepared = try VisualComparison.Reference(data: reference)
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
            // Lathe's vendored encoder, because ImageIO has no WebP encoder at
            // all — this is the one still format Apple's frameworks cannot
            // write. Metadata does not survive it; see LatheWebP.
            return Output(
                data: try await LatheWebP.encode(data: data, quality: quality),
                format: .webp)
        case .jpeg:
            return Output(
                data: try reencode(data: data, as: format, quality: quality),
                format: format)
        case .avif:
            return Output(data: try encodeAVIF(data: data, quality: quality), format: format)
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
    private func reencode(data: Data, as format: OutputFormat, quality: Double) throws -> Data {
        try autoreleasepool {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw ImageOptimizerError.loadFailed
            }

            // Asked of Lathe rather than spelled out here, because AVIF has no
            // UTType constant in any SDK and can only be named by its raw
            // identifier.
            guard let identifier = EncodeSupport.shared.destinationTypeIdentifier(for: format.latheFormat) else {
                throw ImageOptimizerError.destinationCreationFailed
            }

            let outputData = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                outputData as CFMutableData, identifier as CFString, 1, nil
            ) else {
                throw ImageOptimizerError.destinationCreationFailed
            }

            var options: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: quality
            ]
            mergeSourceMetadata(from: source, into: &options)
            CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)

            guard CGImageDestinationFinalize(destination) else {
                throw ImageOptimizerError.finalizeFailed
            }
            return outputData as Data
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

    // MARK: - RAW to HEIF Conversion

    /// Convert RAW image data to HEIF with HDR preservation
    func convertRAWToHEIF(
        data: Data, settings: OptimizationSettings, quality: Double? = nil
    ) async throws -> Data {
        // RAW decoding yields a full uncompressed bitmap that easily runs tens of MB
        // per image. Wrap the entire encode pipeline in an autoreleasepool so the
        // CIImage/CGImage pair is dropped the instant we return, rather than lingering
        // until the next async suspension drains the surrounding pool.
        try autoreleasepool {
            guard let ciImage = CIImage(data: data, options: [
                .applyOrientationProperty: true
            ]) else {
                throw ImageOptimizerError.loadFailed
            }

            let source = CGImageSourceCreateWithData(data as CFData, nil)
            let isHDR = isHDRImage(ciImage)
            let outputData = NSMutableData()

            guard let destination = CGImageDestinationCreateWithData(
                outputData as CFMutableData,
                UTType.heic.identifier as CFString,
                1,
                nil
            ) else {
                throw ImageOptimizerError.destinationCreationFailed
            }

            guard let cgImage = context.createCGImage(
                ciImage,
                from: ciImage.extent,
                format: isHDR ? .RGBA16 : .RGBA8,
                colorSpace: isHDR ? (CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()) : CGColorSpaceCreateDeviceRGB()
            ) else {
                throw ImageOptimizerError.renderFailed
            }

            var options: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: quality ?? settings.rawOutputFormat.quality
            ]

            // CIImage with .applyOrientationProperty already rotates the pixel data to
            // the correct orientation, so we write orientation = .up (1) to avoid
            // double-rotation.
            options[kCGImagePropertyOrientation] = CGImagePropertyOrientation.up.rawValue

            if let source = source {
                mergeSourceMetadata(from: source, into: &options)
            }

            CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)

            guard CGImageDestinationFinalize(destination) else {
                throw ImageOptimizerError.finalizeFailed
            }

            return outputData as Data
        }
    }

    // MARK: - RAW from a file

    /// A RAW file developed from disk, in the configured format.
    ///
    /// `settings.imageQuality` is the quality here — the one the person set —
    /// unless visually lossless picks its own.
    ///
    /// From a URL because the same development from `Data` holds several
    /// uncompressed copies of the picture at once: a 32 MP CR3 peaked at about
    /// 2.4 GB that way and about 0.7 GB through `CIRAWFilter(imageURL:)` with a
    /// tiled encode. The first is enough to have iOS end the app.
    func optimizeRAW(at url: URL, settings: OptimizationSettings) async throws -> Output {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("sami-raw-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let format = settings.rawOutputFormat.isAvailable ? settings.rawOutputFormat : .heifMax

        func develop(quality: Double) async throws -> Output {
            switch format {
            case .heifMax, .heifHigh, .jpeg:
                return Output(
                    data: try developRAW(at: url, into: scratch, format: format,
                                         quality: quality, tenBit: settings.preserveImageHDR),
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
            return try await develop(quality: settings.imageQuality)
        }
        let reference = try developRAW(at: url, into: scratch, format: .heifMax,
                                       quality: 1, tenBit: settings.preserveImageHDR)
        let prepared = try VisualComparison.Reference(data: reference)
        let outcome = try await Self.visuallyLosslessSearch.run { quality in
            let output = try await develop(quality: quality)
            return (output, try prepared.similarity(ofImageData: output.data))
        }
        if let output = outcome.output { return output }
        return Output(data: try Data(contentsOf: url, options: .mappedIfSafe),
                      fileExtension: url.pathExtension.lowercased())
    }

    private func developRAW(
        at url: URL, into scratch: URL, format: OutputFormat, quality: Double, tenBit: Bool
    ) throws -> Data {
        try autoreleasepool {
            guard let filter = CIRAWFilter(imageURL: url), let image = filter.outputImage else {
                throw ImageOptimizerError.rawUnsupported
            }
            let renderer = CIContext(options: [.cacheIntermediates: false, .memoryTarget: 64])

            // The pixels come out upright, so the tags must say so too.
            var properties = image.properties
            properties[kCGImagePropertyOrientation as String] = 1
            if var tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
                tiff[kCGImagePropertyTIFFOrientation as String] = 1
                properties[kCGImagePropertyTIFFDictionary as String] = tiff
            }
            // Where it was taken is in the file's own properties.
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               let own = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
               let gps = own[kCGImagePropertyGPSDictionary as String] {
                properties[kCGImagePropertyGPSDictionary as String] = gps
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

    /// Re-encode JPEG with optimized quality settings
    func optimizeJPEG(data: Data, quality: Double) throws -> Data {
        // CGImageSource, CGImage, and NSMutableData are all ObjC-backed and hold large
        // uncompressed pixel buffers. Draining an autoreleasepool around the encode
        // keeps peak memory at ~one image's decoded bitmap instead of letting it
        // accumulate across files in a batch.
        try autoreleasepool {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw ImageOptimizerError.loadFailed
            }

            // Determine if we should convert to HEIF for better compression
            // HEIF provides better quality at same file size
            let outputData = NSMutableData()

            guard let destination = CGImageDestinationCreateWithData(
                outputData as CFMutableData,
                UTType.heic.identifier as CFString,
                1,
                nil
            ) else {
                throw ImageOptimizerError.destinationCreationFailed
            }

            var options: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: quality
            ]

            // Preserve all metadata (EXIF, TIFF, GPS, IPTC, orientation, etc.)
            mergeSourceMetadata(from: source, into: &options)

            CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)

            guard CGImageDestinationFinalize(destination) else {
                throw ImageOptimizerError.finalizeFailed
            }

            return outputData as Data
        }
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

            let outputData = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                outputData as CFMutableData,
                UTType.heic.identifier as CFString,
                1,
                nil
            ) else {
                throw ImageOptimizerError.destinationCreationFailed
            }

            var options: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: settings.imageQuality
            ]
            mergeSourceMetadata(from: source, into: &options)
            CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)

            guard CGImageDestinationFinalize(destination) else {
                throw ImageOptimizerError.finalizeFailed
            }
            return Output(data: outputData as Data, format: .heifMax)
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

    // MARK: - HDR Detection

    /// Check if an image has HDR color properties
    func isHDRImage(_ ciImage: CIImage) -> Bool {
        if let colorSpace = ciImage.colorSpace {
            let colorSpaceName = colorSpace.name as? String ?? ""

            // Check for wide gamut / HDR color spaces
            if colorSpaceName.contains("P3") ||
               colorSpaceName.contains("2020") ||
               colorSpaceName.contains("HDR") {
                return true
            }
        }

        // Check for extended range values in properties
        let properties = ciImage.properties
        if properties["HDRGainMap"] != nil {
            return true
        }

        return false
    }

    /// Check if raw image data is HDR
    func isHDRImageData(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else {
            return false
        }

        // Check for HDR-related metadata
        if properties[kCGImagePropertyProfileName as String] as? String == "Display P3" {
            return true
        }

        if let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] {
            // Check for HDR indicators in EXIF
            if exif["CustomRendered"] as? Int == 6 { // HDR
                return true
            }
        }

        return false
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
