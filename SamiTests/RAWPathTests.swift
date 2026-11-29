//
//  RAWPathTests.swift
//  SamiTests
//
//  Every route a camera RAW can take besides Quick Optimization: library tasks
//  and Shortcuts (which hold bytes) and folder tasks (which replace a file).
//  The real-RAW tests need one:
//  `TEST_RUNNER_SAMI_RAW_FIXTURE=/path/to/IMG.cr3 xcodebuild test …`
//

import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Sami

private let rawFixture = ProcessInfo.processInfo.environment["SAMI_RAW_FIXTURE"]

private func scratch() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("raw-paths-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func settings() -> OptimizationSettings {
    var settings = OptimizationSettings()
    settings.createBackup = false
    settings.visuallyLosslessImagesStored = false
    settings.visuallyLosslessVideoStored = false
    settings.rawOutputFormat = .heifMax
    return settings
}

private func properties(of data: Data) throws -> [CFString: Any] {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
}

/// The width and height as the picture is shown.
private func shownSize(_ properties: [CFString: Any]) -> (Int, Int) {
    let width = properties[kCGImagePropertyPixelWidth] as? Int ?? 0
    let height = properties[kCGImagePropertyPixelHeight] as? Int ?? 0
    let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
    return orientation > 4 ? (height, width) : (width, height)
}

/// What Photos hands over for an edited RAW: a rendering, here one that is
/// stored on its side and says where and when it was taken.
private func editedRendering() throws -> Data {
    let context = try #require(CGContext(
        data: nil, width: 320, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    for x in 0..<320 {
        context.setFillColor(red: CGFloat(x) / 320, green: 0.5, blue: 0.3, alpha: 1)
        context.fill(CGRect(x: x, y: 0, width: 1, height: 200))
    }
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(
        data, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), [
        kCGImagePropertyOrientation: 6,
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2024:05:06 07:08:09"],
        kCGImagePropertyGPSDictionary: [
            kCGImagePropertyGPSLatitude: 47.5, kCGImagePropertyGPSLatitudeRef: "N",
            kCGImagePropertyGPSLongitude: 122.25, kCGImagePropertyGPSLongitudeRef: "W",
        ],
    ] as CFDictionary)
    try #require(CGImageDestinationFinalize(destination))
    return data as Data
}

private func expectUprightWithItsStory(_ data: Data) throws {
    let result = try properties(of: data)
    #expect(shownSize(result) == (200, 320), "turned upright, and only once")
    let exif = try #require(result[kCGImagePropertyExifDictionary] as? [CFString: Any])
    #expect(exif[kCGImagePropertyExifDateTimeOriginal] as? String == "2024:05:06 07:08:09")
    let gps = try #require(result[kCGImagePropertyGPSDictionary] as? [CFString: Any])
    #expect(gps[kCGImagePropertyGPSLatitude] as? Double == 47.5)
    #expect(gps[kCGImagePropertyGPSLongitudeRef] as? String == "W")
}

@MainActor
@Suite("RAW outside Quick Optimization", .serialized)
struct RAWPathTests {

    private static func inFolder(_ url: URL, settings: OptimizationSettings) async throws -> OptimizationResult {
        try await FolderService().optimizeFileInPlace(
            at: url, settings: settings,
            imageOptimizer: ImageOptimizer(), videoOptimizer: VideoOptimizer(),
            pdfOptimizer: PDFOptimizer(), backupService: nil,
            parentFolderAccessed: true)
    }

    @Test("bytes marked RAW that are an edited rendering keep their turn, date and place")
    func editedRenderingAsRAW() async throws {
        let output = try await ImageOptimizer().optimize(
            data: try editedRendering(), sourceType: .raw, settings: settings())

        #expect(output.fileExtension == "heic")
        try expectUprightWithItsStory(output.data)
    }

    @Test("bytes that are no picture are refused")
    func garbageAsRAW() async {
        await #expect(throws: ImageOptimizerError.self) {
            _ = try await ImageOptimizer().optimize(
                data: Data("not a raw".utf8), sourceType: .raw, settings: settings())
        }
    }

    @Test("a folder task leaves a RAW it cannot read exactly where it was")
    func unreadableRAWStays() async throws {
        let directory = try scratch()
        let url = directory.appendingPathComponent("broken.cr3")
        let bytes = Data(repeating: 0x5A, count: 200_000)
        try bytes.write(to: url)

        let result = try? await Self.inFolder(url, settings: settings())

        #expect(result?.success != true)
        #expect(try Data(contentsOf: url) == bytes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["broken.cr3"])
    }

    // MARK: A real camera RAW

    private static func expectFullPicture(_ data: Data) throws {
        let result = try properties(of: data)
        let (width, height) = shownSize(result)
        #expect(max(width, height) > 3000, "a preview-sized result would mean the RAW was not developed")
        let exif = try #require(result[kCGImagePropertyExifDictionary] as? [CFString: Any])
        #expect(exif[kCGImagePropertyExifDateTimeOriginal] != nil)
        let tiff = try #require(result[kCGImagePropertyTIFFDictionary] as? [CFString: Any])
        #expect(tiff[kCGImagePropertyTIFFModel] != nil)
    }

    @Test("library tasks and Shortcuts develop a RAW at the format's own quality",
          .enabled(if: rawFixture != nil), arguments: [false, true])
    func realRAWFromBytes(background: Bool) async throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: try #require(rawFixture)))
        var low = settings()
        low.imageQuality = 0.1  // the photo slider: never was the RAW quality here

        let output = try await ImageOptimizer(softwareRendering: background)
            .optimize(data: data, sourceType: .raw, settings: low)

        #expect(output.fileExtension == "heic")
        #expect(output.data.count < data.count)
        #expect(output.data.count > data.count / 10, "0.1 would be far smaller than the format's 0.95")
        try Self.expectFullPicture(output.data)
    }

    @Test("the Shortcuts action takes a real RAW", .enabled(if: rawFixture != nil))
    func realRAWThroughShortcuts() async throws {
        let source = URL(fileURLWithPath: try #require(rawFixture))
        let data = try Data(contentsOf: source)

        let output = try await SamiOnTheFlyOptimizer().optimize(
            data: data, filename: source.lastPathComponent, settings: settings())

        #expect(output.filename.hasSuffix("(optimized).heic"))
        try Self.expectFullPicture(output.data)
    }

    @Test("a folder task replaces a real RAW with its full-size picture", .enabled(if: rawFixture != nil))
    func realRAWInFolder() async throws {
        let source = URL(fileURLWithPath: try #require(rawFixture))
        let directory = try scratch()
        let url = directory.appendingPathComponent(source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: url)

        let result = try await Self.inFolder(url, settings: settings())

        #expect(result.success)
        #expect(result.optimizedSize < result.originalSize)
        let final = url.deletingPathExtension().appendingPathExtension("heic")
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == [final.lastPathComponent])
        try Self.expectFullPicture(try Data(contentsOf: final))
    }

    @Test("a RAW cut short is refused or developed whole, never swapped for its preview",
          .enabled(if: rawFixture != nil))
    func truncatedRAW() async throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: try #require(rawFixture)))

        do {
            let output = try await ImageOptimizer().optimize(
                data: data.prefix(data.count / 8), sourceType: .raw, settings: settings())
            try Self.expectFullPicture(output.data)
        } catch is ImageOptimizerError {
            // Refused: the original stays.
        }
    }
}
