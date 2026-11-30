//
//  OptimizerCorrectnessTests.swift
//  SamiTests
//
//  What the optimizers promise beyond "smaller": a photo keeps its date,
//  place and orientation; a GIF stays an animation; a video honours the
//  codec, resolution and frame-rate caps and keeps its sound; a PDF keeps
//  its pages. Fixtures are generated at test time.
//

@preconcurrency import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers

@testable import Sami

#if canImport(UIKit)
import UIKit
#endif

// MARK: - Images

@MainActor
@Suite("Image optimizer — metadata and formats")
struct ImageOptimizerCorrectnessTests {

    private static func properties(of data: Data) throws -> [CFString: Any] {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    private static func type(of data: Data) -> String? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceGetType($0) as String? }
    }

    /// A camera JPEG: dated, geotagged and stored rotated.
    private static func cameraJPEG() throws -> Data {
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(
            output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil))
        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 1.0,
            kCGImagePropertyOrientation: CGImagePropertyOrientation.right.rawValue,
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2019:07:14 10:00:00",
                kCGImagePropertyExifLensModel: "Sami Test Lens",
            ],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 46.2044, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 6.1432, kCGImagePropertyGPSLongitudeRef: "E",
            ],
        ]
        CGImageDestinationAddImage(
            destination, try MediaFixtures.noise(width: 640, height: 480, seed: 21), properties as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private static func settings(_ format: OutputFormat = .heifMax) -> OptimizationSettings {
        var settings = OptimizationSettings()
        settings.imageQuality = 0.6
        settings.rawOutputFormat = format
        settings.visuallyLosslessImagesStored = false
        return settings
    }

    @Test("JPEG to HEIF keeps the date taken, the location and the orientation")
    func jpegToHEIFKeepsMetadata() async throws {
        let source = try Self.cameraJPEG()

        let output = try await ImageOptimizer().optimize(data: source, sourceType: .jpeg, settings: Self.settings())

        #expect(output.fileExtension == "heic")
        #expect(Self.type(of: output.data) == UTType.heic.identifier)
        #expect(output.data.count < source.count)
        let properties = try Self.properties(of: output.data)
        let exif = try #require(properties[kCGImagePropertyExifDictionary] as? [CFString: Any])
        #expect(exif[kCGImagePropertyExifDateTimeOriginal] as? String == "2019:07:14 10:00:00")
        let gps = try #require(properties[kCGImagePropertyGPSDictionary] as? [CFString: Any])
        #expect(abs((gps[kCGImagePropertyGPSLatitude] as? Double ?? 0) - 46.2044) < 0.001)
        #expect(abs((gps[kCGImagePropertyGPSLongitude] as? Double ?? 0) - 6.1432) < 0.001)
        #expect(gps[kCGImagePropertyGPSLongitudeRef] as? String == "E")
        #expect(properties[kCGImagePropertyOrientation] as? UInt32 == CGImagePropertyOrientation.right.rawValue,
                "the pixels are stored rotated, so the orientation flag must come along")
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == 640)
    }

    @Test("Choosing JPEG output keeps the metadata too")
    func jpegToJPEGKeepsMetadata() async throws {
        let output = try await ImageOptimizer().optimize(
            data: try Self.cameraJPEG(), sourceType: .jpeg, settings: Self.settings(.jpeg))

        #expect(output.fileExtension == "jpg")
        let properties = try Self.properties(of: output.data)
        let exif = try #require(properties[kCGImagePropertyExifDictionary] as? [CFString: Any])
        #expect(exif[kCGImagePropertyExifDateTimeOriginal] as? String == "2019:07:14 10:00:00")
        #expect(properties[kCGImagePropertyGPSDictionary] != nil)
        #expect(properties[kCGImagePropertyOrientation] as? UInt32 == CGImagePropertyOrientation.right.rawValue)
    }

    @Test("Lower quality gives a smaller (or equal) file")
    func qualityOrdering() async throws {
        let source = try Self.cameraJPEG()
        var low = Self.settings()
        low.imageQuality = 0.3
        var high = Self.settings()
        high.imageQuality = 0.9

        let small = try await ImageOptimizer().optimize(data: source, sourceType: .jpeg, settings: low)
        let large = try await ImageOptimizer().optimize(data: source, sourceType: .jpeg, settings: high)

        #expect(small.data.count <= large.data.count)
    }

    @Test("An animated GIF stays a GIF with every frame and its timing")
    func gifStaysAnimated() async throws {
        let directory = try MediaFixtures.directory("gif-in")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("anim.gif")
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.gif.identifier as CFString, 5, nil))
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0],
        ] as CFDictionary)
        for index in 0..<5 {
            CGImageDestinationAddImage(
                destination, try MediaFixtures.image(width: 80, height: 60, seed: index + 1),
                [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.2]] as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(destination))

        let output = try await ImageOptimizer().optimize(
            data: try Data(contentsOf: url), sourceType: .gif, settings: Self.settings())

        #expect(output.fileExtension == "gif")
        #expect(Self.type(of: output.data) == UTType.gif.identifier)
        let written = directory.appendingPathComponent("out.gif")
        try output.data.write(to: written)
        let animation = try MediaFixtures.animation(at: written)
        #expect(animation.frames == 5)
        #expect(abs(animation.duration - 1.0) < 0.05)
    }

    @Test("A folder GIF optimizes from its file without losing frames")
    func gifFromFile() async throws {
        let directory = try MediaFixtures.directory("gif-file")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("anim.gif")
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.gif.identifier as CFString, 3, nil))
        for index in 0..<3 {
            CGImageDestinationAddImage(
                destination, try MediaFixtures.image(width: 40, height: 40, seed: index),
                [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(destination))

        let data = try await ImageOptimizer().optimizeGIF(at: url, settings: Self.settings())

        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceGetCount(source) == 3)
        #expect(CGImageSourceGetType(source) as String? == UTType.gif.identifier)
    }

    /// Whether ImageIO on this system writes DNG — it reads many RAW formats
    /// but writes few, so the RAW path is tested only where it can be fed.
    nonisolated private static let canWriteDNG: Bool = {
        let data = NSMutableData()
        return CGImageDestinationCreateWithData(data as CFMutableData, "com.adobe.raw-image" as CFString, 1, nil) != nil
    }()

    @Test("A RAW photo becomes HEIF", .enabled(if: canWriteDNG, "ImageIO on this system cannot write a DNG fixture"))
    func rawBecomesHEIF() async throws {
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(
            output as CFMutableData, "com.adobe.raw-image" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try MediaFixtures.noise(width: 320, height: 240, seed: 5), nil)
        try #require(CGImageDestinationFinalize(destination))

        let result = try await ImageOptimizer().optimize(
            data: output as Data, sourceType: .raw, settings: Self.settings())

        #expect(result.fileExtension == "heic")
        #expect(Self.type(of: result.data) == UTType.heic.identifier)
    }

    @Test("A picture that is not an image is refused, not passed through")
    func garbageRefused() async {
        await #expect(throws: (any Error).self) {
            _ = try await ImageOptimizer().optimize(
                data: Data("definitely not a jpeg".utf8), sourceType: .jpeg, settings: Self.settings())
        }
        await #expect(throws: ImageOptimizerError.self) {
            _ = try await ImageOptimizer().optimize(data: Data([1, 2, 3]), sourceType: .video, settings: Self.settings())
        }
    }
}

// MARK: - HDR gain maps

/// Preserve HDR on a still: the gain maps follow the picture into every format
/// that can hold them, and are left out with the setting off.
@MainActor
@Suite("Image optimizer — HDR gain maps")
struct ImageOptimizerGainMapTests {

    nonisolated enum Kind: String, CaseIterable, Sendable {
        case apple, iso

        var type: CFString {
            self == .apple ? kCGImageAuxiliaryDataTypeHDRGainMap : kCGImageAuxiliaryDataTypeISOGainMap
        }
    }

    nonisolated struct Source: Sendable, CustomTestStringConvertible {
        let kind: Kind
        let container: String
        var testDescription: String { "\(kind.rawValue) map in \(container)" }

        var type: UTType { container == "jpeg" ? .jpeg : .heic }
        var sourceType: MediaResourceType { container == "jpeg" ? .jpeg : .heif }
    }

    /// Whether this system writes an ISO map. The iOS 27.0 and 27.2
    /// Simulators do not: finalizing fails. macOS 27.2 does, so the ISO cases
    /// run in the macos-unit suite. What the app does where it cannot is
    /// `isoMapOnAnySystem`, which runs everywhere.
    nonisolated static let writesISOMaps: Bool = {
        guard let source = CGImageSourceCreateWithData(macISOPhoto as CFData, nil) else { return false }
        let output = NSMutableData()
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeISOGainMap),
              let destination = CGImageDestinationCreateWithData(output, UTType.heic.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationAddAuxiliaryDataInfo(destination, kCGImageAuxiliaryDataTypeISOGainMap, info)
        return CGImageDestinationFinalize(destination)
    }()

    nonisolated static let sources = Kind.allCases
        .filter { $0 == .apple || writesISOMaps }
        .flatMap { kind in ["heic", "jpeg"].map { Source(kind: kind, container: $0) } }

    /// The outputs that can hold a gain map, as far as this system can write them.
    nonisolated static var holdingFormats: [OutputFormat] {
        [OutputFormat.heifMax, .heifHigh, .jpeg, .avif].filter(\.isAvailable)
    }

    private static func settings(_ format: OutputFormat = .heifMax, preserve: Bool = true) -> OptimizationSettings {
        var settings = OptimizationSettings()
        settings.imageQuality = 0.6
        settings.rawOutputFormat = format
        settings.visuallyLosslessImagesStored = false
        settings.preserveImageHDR = preserve
        return settings
    }

    /// An HDR photo with a gain map, written with ImageIO: on the iOS 27.2
    /// Simulator, Core Image's `heifRepresentation(options: [.hdrGainMapImage:])`
    /// leaves the map out.
    ///
    /// Either map is attached to an SDR picture as auxiliary data. The map's
    /// first stored corner is bright and the one beside it half as bright, so a
    /// test can tell where each ended up.
    private static func photo(
        _ source: Source, width: Int = 256, height: Int = 192,
        orientation: CGImagePropertyOrientation = .up
    ) throws -> Data {
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(
            output, source.type.identifier as CFString, 1, nil))
        let (mapWidth, mapHeight) = (width / 2, height / 2)
        var info: [CFString: Any] = [
            kCGImageAuxiliaryDataInfoData: markedMap(width: mapWidth, height: mapHeight),
            kCGImageAuxiliaryDataInfoDataDescription: [
                "Width": mapWidth, "Height": mapHeight, "BytesPerRow": mapWidth,
                "PixelFormat": Int(kCVPixelFormatType_OneComponent8),
            ],
        ]
        var properties: [CFString: Any] = [kCGImagePropertyOrientation: orientation.rawValue]
        switch source.kind {
        case .apple:
            let metadata = CGImageMetadataCreateMutable()
            CGImageMetadataRegisterNamespaceForPrefix(
                metadata, "http://ns.apple.com/HDRGainMap/1.0/" as CFString, "HDRGainMap" as CFString, nil)
            CGImageMetadataSetValueWithPath(
                metadata, nil, "HDRGainMap:HDRGainMapVersion" as CFString, 65536 as CFNumber)
            info[kCGImageAuxiliaryDataInfoMetadata] = metadata
            // The headroom an iPhone records beside its map.
            properties[kCGImagePropertyMakerAppleDictionary] = ["33": 1.0, "48": 0.5]
        case .iso:
            info[kCGImageAuxiliaryDataInfoMetadata] = CGImageMetadataCreateFromXMPData(Data(isoToneMap.utf8) as CFData) as Any
            info[kCGImageAuxiliaryDataInfoColorSpace] = CGColorSpace(name: CGColorSpace.itur_2100_PQ) as Any
        }
        CGImageDestinationAddImage(
            destination, try MediaFixtures.noise(width: width, height: height, seed: 8),
            properties as CFDictionary)
        CGImageDestinationAddAuxiliaryDataInfo(destination, source.kind.type, info as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        let data = output as Data
        try #require(map(in: data, source.kind) != nil, "the fixture has no gain map")
        try #require(headroom(of: data) > 1, "the fixture does not show as HDR")
        return data
    }

    /// The tone map ImageIO writes beside an ISO 21496-1 map, two stops of
    /// headroom, as read back from a file it encoded on macOS 27.2.
    nonisolated private static let isoToneMap = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
          <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description rdf:about="" xmlns:HDRToneMap="http://ns.apple.com/HDRToneMap/1.0/">
              <HDRToneMap:Version>1</HDRToneMap:Version>
              <HDRToneMap:BaseHeadroom>0.000000</HDRToneMap:BaseHeadroom>
              <HDRToneMap:AlternateHeadroom>2.000000</HDRToneMap:AlternateHeadroom>
              <HDRToneMap:ChannelMetadata>
                <rdf:Seq>
                  <rdf:li rdf:parseType="Resource">
                    <HDRToneMap:GainMapMin>0.000000</HDRToneMap:GainMapMin>
                    <HDRToneMap:GainMapMax>2.000000</HDRToneMap:GainMapMax>
                    <HDRToneMap:Gamma>1.000000</HDRToneMap:Gamma>
                    <HDRToneMap:BaseOffset>0.000100</HDRToneMap:BaseOffset>
                    <HDRToneMap:AlternateOffset>0.000100</HDRToneMap:AlternateOffset>
                  </rdf:li>
                </rdf:Seq>
              </HDRToneMap:ChannelMetadata>
              <HDRToneMap:BaseColorIsWorkingColor>True</HDRToneMap:BaseColorIsWorkingColor>
            </rdf:Description>
          </rdf:RDF>
        </x:xmpmeta>
        """

    /// A 64 × 48 HEIC with an ISO map, encoded by ImageIO on macOS 27.2 from
    /// an HDR picture: a real one, even where this system cannot make its own.
    nonisolated private static let macISOPhoto = Data(base64Encoded: """
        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\
        2N+OdrMv2slVOtpcCuuP8nJ5SFyP
        """)!

    private static func markedMap(width: Int, height: Int) -> Data {
        var bytes = [UInt8](repeating: 20, count: width * height)
        for y in 0..<height / 4 {
            for x in 0..<width / 4 {
                bytes[y * width + x] = 240
                bytes[y * width + (width - 1 - x)] = 130
            }
        }
        return Data(bytes)
    }

    private struct Map {
        let width: Int
        let height: Int
        let bytesPerRow: Int
        let bytes: [UInt8]

        /// The middle of a corner patch: 0 top left, 1 top right, 2 bottom
        /// right, 3 bottom left, as stored.
        func corner(_ index: Int) -> Int {
            let x = index == 1 || index == 2 ? width - 1 - width / 8 : width / 8
            let y = index >= 2 ? height - 1 - height / 8 : height / 8
            return Int(bytes[y * bytesPerRow + x])
        }
    }

    private static func map(in data: Data, _ kind: Kind) -> Map? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kind.type) as? [CFString: Any],
              let description = info[kCGImageAuxiliaryDataInfoDataDescription] as? [String: Any],
              let width = description["Width"] as? Int,
              let height = description["Height"] as? Int,
              let bytesPerRow = description["BytesPerRow"] as? Int,
              let bytes = info[kCGImageAuxiliaryDataInfoData] as? Data
        else { return nil }
        return Map(width: width, height: height, bytesPerRow: bytesPerRow, bytes: [UInt8](bytes))
    }

    private static func hasGainMap(_ data: Data) -> Bool {
        Kind.allCases.contains { map(in: data, $0) != nil }
    }

    private static func geometry(of data: Data) throws -> (width: Int, height: Int, orientation: UInt32) {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return (try #require(properties[kCGImagePropertyPixelWidth] as? Int),
                try #require(properties[kCGImagePropertyPixelHeight] as? Int),
                (properties[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1)
    }

    /// How much brighter than SDR the system says the picture can be shown.
    private static func headroom(of data: Data) -> Float {
        CIImage(data: data, options: [.expandToHDR: true])?.contentHeadroom ?? 0
    }

    @Test("With Preserve HDR on, the gain map survives every format that can hold it", arguments: sources)
    func gainMapPreserved(source: Source) async throws {
        let data = try Self.photo(source)
        for format in Self.holdingFormats {
            let output = try await ImageOptimizer().optimize(
                data: data, sourceType: source.sourceType, settings: Self.settings(format))

            #expect(output.format == format)
            let map = try #require(Self.map(in: output.data, source.kind), "\(format.rawValue) lost the map")
            #expect(map.width == 128 && map.height == 96, "\(format.rawValue)")
            #expect(Self.headroom(of: output.data) > 1, "\(format.rawValue) no longer shows as HDR")
        }
    }

    @Test("With Preserve HDR off, the gain map is left out", arguments: sources)
    func gainMapDropped(source: Source) async throws {
        let data = try Self.photo(source, orientation: .right)
        for format in Self.holdingFormats {
            let output = try await ImageOptimizer().optimize(
                data: data, sourceType: source.sourceType, settings: Self.settings(format, preserve: false))

            #expect(output.format == format)
            #expect(!Self.hasGainMap(output.data), "\(format.rawValue) kept the map")
        }
    }

    @Test("A rotated photo keeps its orientation, and the map still lies on the picture",
          arguments: sources, [CGImagePropertyOrientation.down, .right, .left])
    func rotatedPhoto(source: Source, orientation: CGImagePropertyOrientation) async throws {
        let data = try Self.photo(source, orientation: orientation)
        for format in Self.holdingFormats {
            let output = try await ImageOptimizer().optimize(
                data: data, sourceType: source.sourceType, settings: Self.settings(format))

            let geometry = try Self.geometry(of: output.data)
            let map = try #require(Self.map(in: output.data, source.kind), "\(format.rawValue) lost the map")
            // AVIF cannot keep the tag, so its pixels are turned upright.
            let turned = format == .avif && (orientation == .right || orientation == .left)
            #expect(geometry.orientation == (format == .avif ? 1 : orientation.rawValue), "\(format.rawValue)")
            #expect(geometry.width == (turned ? 192 : 256), "\(format.rawValue)")
            #expect(map.width == (turned ? 96 : 128), "\(format.rawValue) map does not match the picture")
            #expect(map.height == (turned ? 128 : 96), "\(format.rawValue)")
            let (bright, half) = format == .avif ? Self.landing(orientation) : (0, 1)
            #expect(abs(map.corner(bright) - 240) < 25, "\(format.rawValue)")
            #expect(abs(map.corner(half) - 130) < 25, "\(format.rawValue)")
        }
    }

    /// Where the stored top-left and top-right corners are shown, from the EXIF
    /// definition of each orientation. Corners as in `Map.corner`.
    nonisolated private static func landing(_ orientation: CGImagePropertyOrientation) -> (Int, Int) {
        switch orientation {
        case .up: (0, 1)
        case .upMirrored: (1, 0)
        case .down: (2, 3)
        case .downMirrored: (3, 2)
        case .leftMirrored: (0, 3)
        case .right: (1, 2)
        case .rightMirrored: (2, 1)
        case .left: (3, 0)
        }
    }

    @Test("A map turned upright lands where each EXIF orientation puts it", arguments: 1...8)
    func mapTurning(rawOrientation: Int) async throws {
        let orientation = try #require(CGImagePropertyOrientation(rawValue: UInt32(rawOrientation)))
        let data = try Self.photo(Source(kind: .apple, container: "heic"))
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let maps = try #require(GainMaps(source: source).transformed(for: orientation))

        let swaps = rawOrientation >= 5
        let picture = try MediaFixtures.noise(
            width: swaps ? 192 : 256, height: swaps ? 256 : 192, seed: 8)
        let output = try maps.encode(as: UTType.heic.identifier as CFString) {
            CGImageDestinationAddImage($0, picture, nil)
        }

        let map = try #require(Self.map(in: output, .apple))
        #expect(map.width == (swaps ? 96 : 128) && map.height == (swaps ? 128 : 96))
        let (bright, half) = Self.landing(orientation)
        #expect(abs(map.corner(bright) - 240) < 25)
        #expect(abs(map.corner(half) - 130) < 25)
    }

    @Test("An odd-sized photo cropped for AVIF keeps its gain map at even dimensions",
          .enabled(if: OutputFormat.avif.isAvailable),
          arguments: [CGImagePropertyOrientation.up, .right])
    func oddSizedAVIF(orientation: CGImagePropertyOrientation) async throws {
        // Map 127 × 95: odd, like the picture.
        let data = try Self.photo(
            Source(kind: .apple, container: "heic"), width: 255, height: 191, orientation: orientation)

        let output = try await ImageOptimizer().optimize(
            data: data, sourceType: .heif, settings: Self.settings(.avif))

        let geometry = try Self.geometry(of: output.data)
        let turned = orientation == .right
        #expect(output.format == .avif)
        #expect(geometry.width == (turned ? 190 : 254))
        #expect(geometry.height == (turned ? 254 : 190))
        #expect(geometry.orientation == 1)
        let map = try #require(Self.map(in: output.data, .apple))
        #expect(map.width == (turned ? 94 : 126))
        #expect(map.height == (turned ? 126 : 94))
        #expect(Self.headroom(of: output.data) > 1)
    }

    @Test("A photo with only an ISO map comes out with its HDR, or not at all")
    func isoMapOnAnySystem() async throws {
        for format in Self.holdingFormats {
            let output = try await ImageOptimizer().optimize(
                data: Self.macISOPhoto, sourceType: .heif, settings: Self.settings(format))

            if Self.writesISOMaps {
                #expect(Self.map(in: output.data, .iso) != nil, "\(format.rawValue) lost the map")
            } else {
                // Never an SDR copy, and not an error either: the original.
                #expect(output.data == Self.macISOPhoto, "\(format.rawValue)")
                #expect(output.fileExtension == "heic")
            }
        }
        let sdr = try await ImageOptimizer().optimize(
            data: Self.macISOPhoto, sourceType: .heif, settings: Self.settings(preserve: false))
        #expect(sdr.data != Self.macISOPhoto)
        #expect(!Self.hasGainMap(sdr.data))
    }

    @Test("A photo with both maps keeps its HDR through whichever this system writes")
    func bothMaps() async throws {
        let apple = try Self.photo(Source(kind: .apple, container: "heic"))
        let appleSource = try #require(CGImageSourceCreateWithData(apple as CFData, nil))
        let isoSource = try #require(CGImageSourceCreateWithData(Self.macISOPhoto as CFData, nil))
        let picture = try #require(CGImageSourceCreateImageAtIndex(appleSource, 0, nil))
        // Both attached by hand: where ISO cannot be written, the source itself
        // cannot be made either.
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(
            output, UTType.heic.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, picture, nil)
        for (source, kind) in [(appleSource, Kind.apple), (isoSource, Kind.iso)] {
            let info = try #require(CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kind.type))
            CGImageDestinationAddAuxiliaryDataInfo(destination, kind.type, info)
        }
        guard CGImageDestinationFinalize(destination) else {
            #expect(!Self.writesISOMaps)
            return
        }

        let result = try await ImageOptimizer().optimize(
            data: output as Data, sourceType: .heif, settings: Self.settings())

        #expect(Self.hasGainMap(result.data))
    }

    @Test("Visually lossless keeps the gain map too")
    func visuallyLossless() async throws {
        var settings = Self.settings(.jpeg)
        settings.visuallyLosslessImages = true
        let data = try Self.photo(Source(kind: .apple, container: "heic"))

        let output = try await ImageOptimizer().optimize(data: data, sourceType: .heif, settings: settings)

        #expect(Self.hasGainMap(output.data))
    }

    @Test("WebP cannot hold a gain map, and is still written as WebP",
          .enabled(if: OutputFormat.webp.isAvailable))
    func webPIsSDR() async throws {
        let output = try await ImageOptimizer().optimize(
            data: try Self.photo(Source(kind: .apple, container: "jpeg")),
            sourceType: .jpeg, settings: Self.settings(.webp))

        #expect(output.fileExtension == "webp")
        #expect(!Self.hasGainMap(output.data))
    }

    @Test("A rendering handed over as RAW keeps its gain map only with Preserve HDR on",
          arguments: [true, false])
    func renderingOnTheRAWRoute(preserve: Bool) async throws {
        let directory = try MediaFixtures.directory("gain-map-rendering")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("edited.heic")
        try Self.photo(Source(kind: .apple, container: "heic"), orientation: .right).write(to: url)
        for format in Self.holdingFormats {
            let output = try await ImageOptimizer().optimizeRAW(
                at: url, settings: Self.settings(format, preserve: preserve))

            #expect(output.format == format)
            #expect(Self.hasGainMap(output.data) == preserve, "\(format.rawValue)")
        }
    }

    @Test("Turning off 10-bit RAW in Quick Optimization leaves other photos their HDR")
    func tenBitChoiceIsOnlyForRAW() async throws {
        var settings = Self.settings()
        settings.tenBitRAWOverride = false
        #expect(!settings.tenBitRAW)

        let output = try await ImageOptimizer().optimize(
            data: try Self.photo(Source(kind: .apple, container: "jpeg")),
            sourceType: .jpeg, settings: settings)

        #expect(Self.hasGainMap(output.data))
    }

    @Test("Re-pairing a Live Photo keeps the still's gain map", arguments: sources)
    func livePhotoStill(source: Source) throws {
        let directory = try MediaFixtures.directory("gain-map-live")
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = directory.appendingPathComponent("still." + source.container)
        let paired = directory.appendingPathComponent("paired." + source.container)
        try Self.photo(source, orientation: .right).write(to: original)

        try LivePhotoService.writeStill(copying: original, to: paired, identifier: "SAMI-TEST")

        let data = try Data(contentsOf: paired)
        #expect(Self.map(in: data, source.kind) != nil)
        #expect(try Self.geometry(of: data).orientation == CGImagePropertyOrientation.right.rawValue)
        #expect(Self.headroom(of: data) > 1)
    }
}

// MARK: - Video

@MainActor
@Suite("Video optimizer — codec, caps and audio", .serialized)
struct VideoOptimizerCorrectnessTests {

    private static func settings(
        codec: VideoCodec, resolution: VideoResolution = .fhd1080, frameRate: MaxFrameRate = .unlimited
    ) -> OptimizationSettings {
        var settings = OptimizationSettings()
        settings.videoCodec = codec
        settings.maxVideoResolution = resolution
        settings.maxFrameRate = frameRate
        settings.visuallyLosslessVideoStored = false
        return settings
    }

    private static func encode(
        _ options: MediaFixtures.ClipOptions, settings: OptimizationSettings
    ) async throws -> (source: URL, output: URL, directory: URL) {
        let directory = try MediaFixtures.directory("video-opt")
        let source = try await MediaFixtures.encodedClip(options, in: directory)
        let output = try await VideoOptimizer().optimizeVideo(
            at: source, settings: settings, outputDirectory: directory)
        return (source, output, directory)
    }

    @Test("H.264 is written as H.264 in an MP4, with the audio kept")
    func h264() async throws {
        var options = MediaFixtures.ClipOptions()
        options.codec = .hevc
        let run = try await Self.encode(options, settings: Self.settings(codec: .h264))
        defer { try? FileManager.default.removeItem(at: run.directory) }

        #expect(run.output.pathExtension == "mp4")
        let readback = try await MediaFixtures.readBack(run.output)
        #expect(readback.codec == kCMVideoCodecType_H264)
        #expect(readback.hasAudio, "the soundtrack must survive")
        #expect(readback.decodedFrames == 60)
        #expect(abs(readback.duration - 2.0) < 0.1)
    }

    @Test("HEVC is written as HEVC in a QuickTime movie")
    func hevc() async throws {
        let run = try await Self.encode(MediaFixtures.ClipOptions(), settings: Self.settings(codec: .hevc))
        defer { try? FileManager.default.removeItem(at: run.directory) }

        #expect(run.output.pathExtension == "mov")
        let readback = try await MediaFixtures.readBack(run.output)
        #expect(readback.codec == kCMVideoCodecType_HEVC)
        #expect(readback.hasAudio)
    }

    @Test("A clip larger than the resolution cap is scaled to fit, keeping its shape")
    func resolutionCap() async throws {
        var options = MediaFixtures.ClipOptions()
        options.width = 1280
        options.height = 720
        options.frames = 30
        let run = try await Self.encode(options, settings: Self.settings(codec: .hevc, resolution: .sd480))
        defer { try? FileManager.default.removeItem(at: run.directory) }

        let size = try await MediaFixtures.readBack(run.output).naturalSize
        #expect(size.height == 480)
        #expect(size.width >= 852 && size.width <= 854)
    }

    @Test("A re-encoded video keeps the date it was recorded", arguments: [VideoCodec.hevc, .h264])
    func creationDateKept(codec: VideoCodec) async throws {
        let directory = try MediaFixtures.directory("video-date")
        defer { try? FileManager.default.removeItem(at: directory) }
        let plain = try await MediaFixtures.encodedClip(MediaFixtures.ClipOptions(), in: directory)
        // Stamp it the way a camera does: a QuickTime creation date.
        let dated = directory.appendingPathComponent("dated.mov")
        let export = try #require(AVAssetExportSession(
            asset: AVURLAsset(url: plain), presetName: AVAssetExportPresetPassthrough))
        let item = AVMutableMetadataItem()
        item.keySpace = .quickTimeMetadata
        item.key = AVMetadataKey.quickTimeMetadataKeyCreationDate as NSString
        item.value = "2019-07-14T10:00:00+0200" as NSString
        export.metadata = [item]
        try await export.export(to: dated, as: .mov)
        let recorded = try await AVURLAsset(url: dated).load(.creationDate)?.load(.dateValue)
        try #require(recorded != nil, "fixture has no creation date")

        let output = try await VideoOptimizer().optimizeVideo(
            at: dated, settings: Self.settings(codec: codec), outputDirectory: directory)

        let kept = try await AVURLAsset(url: output).load(.creationDate)?.load(.dateValue)
        // transcodeVideo used to drop the source's metadata, so a folder video
        // re-encoded in place was dated by the day it was compressed.
        #expect(kept == recorded)
    }

    @Test("A clip already under the cap keeps its size")
    func underCapKeepsSize() async throws {
        let run = try await Self.encode(MediaFixtures.ClipOptions(), settings: Self.settings(codec: .hevc, resolution: .hd720))
        defer { try? FileManager.default.removeItem(at: run.directory) }

        #expect(try await MediaFixtures.readBack(run.output).naturalSize == CGSize(width: 320, height: 240))
    }

    @Test("A 60 fps clip capped at 30 fps comes out at 30 fps and the same length")
    func frameRateCap() async throws {
        var options = MediaFixtures.ClipOptions()
        options.fps = 60
        options.frames = 120
        let run = try await Self.encode(options, settings: Self.settings(codec: .hevc, frameRate: .fps30))
        defer { try? FileManager.default.removeItem(at: run.directory) }

        let readback = try await MediaFixtures.readBack(run.output)
        let track = try #require(try await AVURLAsset(url: run.output).loadTracks(withMediaType: .video).first)
        let rate = try await track.load(.nominalFrameRate)
        #expect(abs(rate - 30) < 1.5, "nominal frame rate \(rate)")
        #expect(readback.sampleCount >= 58 && readback.sampleCount <= 62, "frames: \(readback.sampleCount)")
        #expect(abs(readback.duration - 2.0) < 0.1)
    }

    @Test("A portrait recording keeps its rotation")
    func portraitKeepsRotation() async throws {
        var options = MediaFixtures.ClipOptions()
        options.portrait = true
        let run = try await Self.encode(options, settings: Self.settings(codec: .hevc))
        defer { try? FileManager.default.removeItem(at: run.directory) }

        let readback = try await MediaFixtures.readBack(run.output)
        let shown = readback.naturalSize.applying(readback.transform)
        #expect(abs(shown.width) < abs(shown.height), "still displays portrait")
    }

    @Test("A clip with no picture is refused")
    func audioOnlyRefused() async throws {
        let directory = try MediaFixtures.directory("video-noaudio")
        defer { try? FileManager.default.removeItem(at: directory) }
        let audio = try await MediaFixtures.audio(in: directory)

        await #expect(throws: VideoOptimizerError.self) {
            _ = try await VideoOptimizer().optimizeVideo(
                at: audio, settings: Self.settings(codec: .hevc), outputDirectory: directory)
        }
    }

    @Test("Progress is reported and ends at 100%")
    func progressReported() async throws {
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var values: [Double] = []
        }
        let box = Box()
        let directory = try MediaFixtures.directory("video-progress")
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try await MediaFixtures.encodedClip(MediaFixtures.ClipOptions(), in: directory)

        _ = try await VideoOptimizer().optimizeVideo(
            at: source, settings: Self.settings(codec: .h264), outputDirectory: directory
        ) { value in box.lock.withLock { box.values.append(value) } }

        let values = box.lock.withLock { box.values }
        #expect(!values.isEmpty)
        #expect(values.last == 1.0)
        #expect(values.allSatisfy { $0 >= 0 && $0 <= 1 })
    }

    @Test("A folder video whose result is not smaller keeps the original file")
    func notSmallerKeepsOriginalVideo() async throws {
        let directory = try MediaFixtures.directory("video-not-smaller")
        defer { try? FileManager.default.removeItem(at: directory) }
        // A tiny, low-bitrate source: the minimum bitrate the optimizer
        // allows is far above what this clip needs.
        var options = MediaFixtures.ClipOptions()
        options.width = 64
        options.height = 48
        options.audio = false
        let clip = try await MediaFixtures.encodedClip(options, in: directory)
        let url = directory.appendingPathComponent("tiny.mov")
        try FileManager.default.moveItem(at: clip, to: url)
        let before = try Data(contentsOf: url)
        var settings = Self.settings(codec: .h264)
        settings.autoVideoQuality = false
        settings.videoQuality = 1.0

        let result = try await FolderService().optimizeFileInPlace(
            at: url, settings: settings, imageOptimizer: ImageOptimizer(),
            videoOptimizer: VideoOptimizer(), pdfOptimizer: PDFOptimizer(), backupService: nil,
            parentFolderAccessed: true)

        #expect(result.success)
        #expect(result.optimizedSize == result.originalSize, "the re-encode is not smaller, so it is not kept")
        #expect(try Data(contentsOf: url) == before, "the original must be untouched")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(leftovers == ["tiny.mov"], "no staging files left beside it: \(leftovers)")
    }

    @Test("The preview sample is a 5-second cut from the middle, encoded with the task's settings")
    func previewSample() async throws {
        let directory = try MediaFixtures.directory("video-sample")
        defer { try? FileManager.default.removeItem(at: directory) }
        var options = MediaFixtures.ClipOptions()
        options.frames = 360  // 12 s at 30 fps
        let source = try await MediaFixtures.encodedClip(options, in: directory)
        var config = TaskOptimizationConfig()
        config.videoCodec = .h264
        config.visuallyLosslessVideo = false

        let sample = try await VideoSampleOptimizer().generateOptimizedSample(
            asset: AVURLAsset(url: source), settings: config, progressCallback: { _ in })
        defer {
            try? FileManager.default.removeItem(at: sample.originalSampleURL)
            try? FileManager.default.removeItem(at: sample.optimizedSampleURL)
        }

        let original = try await MediaFixtures.readBack(sample.originalSampleURL)
        let optimized = try await MediaFixtures.readBack(sample.optimizedSampleURL)
        #expect(abs(original.duration - VideoSampleOptimizer.sampleDuration) < 0.5, "cut \(original.duration)s")
        #expect(abs(optimized.duration - original.duration) < 0.25)
        #expect(optimized.codec == kCMVideoCodecType_H264)
        #expect((optimized.decodedFrames ?? 0) > 0)
        #expect(sample.compressionRatio > 0)
        let full = try #require(try source.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(sample.estimatedFullSize == Int64(Double(full) * sample.compressionRatio))
    }

    @Test("A clip shorter than the sample length is used whole")
    func shortClipSample() async throws {
        let directory = try MediaFixtures.directory("video-sample-short")
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try await MediaFixtures.encodedClip(MediaFixtures.ClipOptions(), in: directory)  // 2 s

        let sample = try await VideoSampleOptimizer().generateOptimizedSample(
            asset: AVURLAsset(url: source), settings: TaskOptimizationConfig(), progressCallback: { _ in })
        defer {
            try? FileManager.default.removeItem(at: sample.originalSampleURL)
            try? FileManager.default.removeItem(at: sample.optimizedSampleURL)
        }

        #expect(abs(try await MediaFixtures.readBack(sample.originalSampleURL).duration - 2.0) < 0.15)
    }
}

// MARK: - PDF

@MainActor
@Suite("PDF optimizer")
struct PDFOptimizerTests {

    /// Pages of photographic noise: what a scanned document looks like to a
    /// compressor, and what a re-encode at lower quality actually shrinks.
    private static func imagePDF(pages: Int) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        let consumer = try #require(CGDataConsumer(data: data as CFMutableData))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        for page in 0..<pages {
            context.beginPDFPage(nil)
            context.draw(try MediaFixtures.noise(width: 600, height: 800, seed: UInt64(page + 1)), in: box)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    @Test("A photo-heavy PDF comes out smaller, valid, with the same pages at the same size")
    func optimizeKeepsPages() async throws {
        let source = try Self.imagePDF(pages: 3)

        let output = try await PDFOptimizer().optimizePDF(data: source, quality: 0.5)

        #expect(output.count < source.count)
        let document = try #require(PDFDocument(data: output))
        #expect(document.pageCount == 3)
        let original = try #require(PDFDocument(data: source)?.page(at: 0)?.bounds(for: .mediaBox))
        let page = try #require(document.page(at: 0)?.bounds(for: .mediaBox))
        #expect(abs(page.width - original.width) < 1 && abs(page.height - original.height) < 1,
                "page size \(page.size) vs original \(original.size)")
        // Whatever its size, the shape is kept.
        #expect(abs(page.width / page.height - original.width / original.height) < 0.01)
    }

    @Test("Lower quality never gives a bigger file")
    func qualityOrdering() async throws {
        let source = try Self.imagePDF(pages: 1)
        let low = try await PDFOptimizer().optimizePDF(data: source, quality: 0.2)
        let high = try await PDFOptimizer().optimizePDF(data: source, quality: 0.9)
        #expect(low.count <= high.count)
    }

    @Test("Optimizing a PDF file in place rewrites it with the same page count")
    func optimizeFileInPlace() async throws {
        let directory = try MediaFixtures.directory("pdf-file")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("scan.pdf")
        let source = try Self.imagePDF(pages: 2)
        try source.write(to: url)

        try await PDFOptimizer().optimizePDF(at: url, quality: 0.4)

        let rewritten = try Data(contentsOf: url)
        #expect(rewritten != source)
        #expect(PDFDocument(data: rewritten)?.pageCount == 2)
    }

    @Test("Analysis counts pages and estimates a 40% saving")
    func analysis() async throws {
        let source = try Self.imagePDF(pages: 2)

        let analysis = try await PDFOptimizer().analyzePDF(data: source)

        #expect(analysis.pageCount == 2)
        #expect(analysis.currentSize == Int64(source.count))
        #expect(analysis.estimatedSize == Int64(Double(source.count) * 0.6))
        #expect(analysis.potentialSavings == analysis.currentSize - analysis.estimatedSize)
        #expect(abs(analysis.savingsPercentage - 40) < 0.01)

        let directory = try MediaFixtures.directory("pdf-analyze")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("a.pdf")
        try source.write(to: url)
        let fromFile = try await PDFOptimizer().analyzePDF(at: url)
        #expect(fromFile.pageCount == 2 && fromFile.currentSize == analysis.currentSize)
    }

    @Test("Savings math handles an empty file")
    func emptySavings() {
        let analysis = PDFAnalysis(pageCount: 0, currentSize: 0, estimatedSize: 0)
        #expect(analysis.savingsPercentage == 0)
        #expect(analysis.potentialSavings == 0)
    }

    @Test("Data that is not a PDF is refused")
    func invalidData() async {
        await #expect(throws: PDFOptimizerError.self) {
            _ = try await PDFOptimizer().optimizePDF(data: Data("hello".utf8), quality: 0.5)
        }
        await #expect(throws: PDFOptimizerError.self) {
            _ = try await PDFOptimizer().analyzePDF(data: Data("hello".utf8))
        }
    }

    @Test("A folder PDF is replaced by its smaller version")
    func folderPDF() async throws {
        let directory = try MediaFixtures.directory("pdf-folder")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("scan.pdf")
        try Self.imagePDF(pages: 2).write(to: url)
        var settings = OptimizationSettings()
        settings.pdfImageQuality = 0.4

        let result = try await FolderService().optimizeFileInPlace(
            at: url, settings: settings, imageOptimizer: ImageOptimizer(),
            videoOptimizer: VideoOptimizer(), pdfOptimizer: PDFOptimizer(), backupService: nil,
            parentFolderAccessed: true)

        #expect(result.success)
        #expect(result.resourceType == .pdf)
        #expect(result.optimizedSize < result.originalSize)
        #expect(PDFDocument(url: url)?.pageCount == 2)
    }
}
