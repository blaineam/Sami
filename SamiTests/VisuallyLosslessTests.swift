@preconcurrency import AVFoundation
import Foundation
import ImageIO
import Lathe
import Testing
import UniformTypeIdentifiers
@testable import Sami

@Suite("Visually lossless")
struct VisuallyLosslessTests {

    /// A detailed opaque picture as JPEG at the highest quality, so there is
    /// something to save and something to damage.
    static func detailedJPEG(width: Int = 480, height: Int = 360) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for x in 0..<width {
            let t = Double(x) / Double(width)
            context.setFillColor(red: 0.2 + 0.6 * t, green: 0.3, blue: 0.9 - 0.5 * t, alpha: 1)
            context.fill(CGRect(x: x, y: 0, width: 1, height: height))
        }
        var seed: UInt64 = 7
        for _ in 0..<300 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let shade = Double(seed & 255) / 255
            context.setFillColor(red: shade, green: 1 - shade, blue: 0.4, alpha: 1)
            context.fill(CGRect(x: Int(seed >> 33) % width, y: Int(seed >> 13) % height,
                                width: 4 + Int(seed & 7), height: 3 + Int((seed >> 8) & 5)))
        }
        let image = try #require(context.makeImage())
        let out = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(
            out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return out as Data
    }

    // MARK: Settings

    @Test("settings and tasks saved before the option existed still load, with it off")
    @MainActor
    func oldSettingsDecode() throws {
        var settings = OptimizationSettings()
        settings.imageQuality = 0.6
        var json = try #require(try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(settings)) as? [String: Any])
        json.removeValue(forKey: "visuallyLosslessImagesStored")
        json.removeValue(forKey: "visuallyLosslessVideoStored")
        let decoded = try JSONDecoder().decode(
            OptimizationSettings.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.imageQuality == 0.6)
        #expect(!decoded.visuallyLosslessImages)
        #expect(!decoded.visuallyLosslessVideo)

        var config = TaskOptimizationConfig()
        config.imageQuality = 0.55
        var configJSON = try #require(try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(config)) as? [String: Any])
        configJSON.removeValue(forKey: "visuallyLosslessImages")
        let decodedConfig = try JSONDecoder().decode(
            TaskOptimizationConfig.self, from: JSONSerialization.data(withJSONObject: configJSON))
        #expect(decodedConfig.imageQuality == 0.55)
        #expect(decodedConfig.visuallyLosslessImages == nil)
    }

    @Test("the option survives a save and a task round trip")
    @MainActor
    func roundTrip() throws {
        var settings = OptimizationSettings()
        settings.visuallyLosslessImages = true
        settings.visuallyLosslessVideo = true
        let decoded = try JSONDecoder().decode(OptimizationSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.visuallyLosslessImages && decoded.visuallyLosslessVideo)

        let config = TaskOptimizationConfig.from(settings)
        #expect(config.visuallyLosslessImages == true)
        let back = config.toOptimizationSettings()
        #expect(back.visuallyLosslessImages && back.visuallyLosslessVideo)
    }

    // MARK: Images

    @Test("only single, opaque, lossy-encodable stills are searched")
    func searchable() throws {
        #expect(ImageOptimizer.canSearchQuality(data: try Self.detailedJPEG(), sourceType: .jpeg))
        #expect(!ImageOptimizer.canSearchQuality(data: Data(), sourceType: .gif))
        #expect(!ImageOptimizer.canSearchQuality(data: Data(), sourceType: .pdf))

        let context = try #require(CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 0.5)
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let out = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(
            out as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        #expect(!ImageOptimizer.canSearchQuality(data: out as Data, sourceType: .png),
                "a transparent PNG stays lossless")
    }

    @Test("a JPEG comes out smaller, and still looks the same")
    func imageSearch() async throws {
        let source = try Self.detailedJPEG()
        var settings = OptimizationSettings()
        settings.rawOutputFormat = .heifMax
        settings.visuallyLosslessImages = true
        settings.imageQuality = 1.0   // ignored while the option is on

        let output = try await ImageOptimizer().optimize(data: source, sourceType: .jpeg, settings: settings)
        #expect(output.data.count < source.count)
        let similarity = try VisualComparison.similarity(ofImageData: output.data, to: source)
        #expect(similarity.meets(.visuallyLossless), "\(similarity)")

        settings.visuallyLosslessImages = false
        let fixed = try await ImageOptimizer().optimize(data: source, sourceType: .jpeg, settings: settings)
        #expect(output.data.count < fixed.data.count, "the slider's 100% should be larger")
    }

    // MARK: Video

    @Test("the search value maps onto bitrates from 5% of the ceiling to all of it")
    func bitrateMapping() {
        #expect(VideoOptimizer.bitrate(for: 1, ceiling: 20_000_000) == 20_000_000)
        #expect(VideoOptimizer.bitrate(for: 0, ceiling: 20_000_000) == 1_000_000)
        let middle = VideoOptimizer.bitrate(for: 0.5, ceiling: 20_000_000)
        #expect(abs(middle - 4_472_135) < 2)
        #expect(VideoOptimizer.bitrate(for: 0.3, ceiling: 20_000_000)
                < VideoOptimizer.bitrate(for: 0.6, ceiling: 20_000_000))
        #expect(VideoOptimizer.bitrate(for: 0.5, ceiling: 200_000) == 200_000,
                "a ceiling below the floor is used as it is")
    }

    @Test("a video encodes at a searched bitrate and plays back")
    func videoSearch() async throws {
        let directory = try MediaFixtures.temporaryDirectory("vl-video")
        defer { try? FileManager.default.removeItem(at: directory) }
        let clip = try await MediaFixtures.clip(named: "clip.mov", seconds: 4, withAudio: false, in: directory)

        var settings = OptimizationSettings()
        settings.videoCodec = .hevc
        settings.visuallyLosslessVideo = true
        let fractions = Fractions()
        let output = try await VideoOptimizer().optimizeVideo(
            at: clip, settings: settings, outputDirectory: directory,
            progressCallback: { fractions.append($0) })

        #expect(FileManager.default.fileExists(atPath: output.path))
        #expect(output != clip)
        let duration = try await AVURLAsset(url: output).load(.duration).seconds
        #expect(abs(duration - 4) < 0.5)
        #expect((fractions.values.max() ?? 0) > 0.3, "the full encode reported past the search")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix("lathe-search-") }
        #expect(leftovers.isEmpty)
    }
}

private final class Fractions: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Double] = []
    func append(_ value: Double) { lock.lock(); stored.append(value); lock.unlock() }
    var values: [Double] { lock.lock(); defer { lock.unlock() }; return stored }
}
