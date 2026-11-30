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

    // MARK: HDR

    /// An SDR HEIC carrying an Apple HDR gain map, as an iPhone writes it.
    /// Written with ImageIO: on the iOS 27.2 Simulator, Core Image's
    /// `heifRepresentation(options: [.hdrGainMapImage:])` leaves the map out.
    private static func gainMapHEIC() throws -> Data? {
        let base = try MediaFixtures.noise(width: 256, height: 192, seed: 8)
        let (width, height) = (128, 96)
        let gain = Data((0..<width * height).map { UInt8($0 % 251) })
        let info: [CFString: Any] = [
            kCGImageAuxiliaryDataInfoData: gain,
            kCGImageAuxiliaryDataInfoDataDescription: [
                "Width": width, "Height": height, "BytesPerRow": width,
                "PixelFormat": Int(kCVPixelFormatType_OneComponent8),
            ],
        ]
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, UTType.heic.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, base, nil)
        CGImageDestinationAddAuxiliaryDataInfo(destination, kCGImageAuxiliaryDataTypeHDRGainMap, info as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    private static func hasGainMap(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeHDRGainMap) != nil
            || CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeISOGainMap) != nil
    }

    @Test("With Preserve HDR on, a photo's HDR gain map survives compression")
    func gainMapPreserved() async throws {
        guard let source = try Self.gainMapHEIC(), Self.hasGainMap(source) else {
            Issue.record("could not build a gain-map fixture on this system")
            return
        }
        var settings = Self.settings()
        settings.preserveImageHDR = true

        // The Live Photo still path sends HEIF through the JPEG/HEIF encoder.
        let output = try await ImageOptimizer().optimize(data: source, sourceType: .heif, settings: settings)

        withKnownIssue("""
            ImageOptimizer never reads preserveImageHDR: stills are re-encoded from \
            CGImageSourceCreateImageAtIndex with no auxiliary data, so an iPhone photo's \
            HDR gain map is dropped whatever the setting says.
            """) {
            #expect(Self.hasGainMap(output.data))
        }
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
