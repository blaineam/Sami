import Foundation
import ImageIO
import UniformTypeIdentifiers
import Testing
import Lathe
@testable import Sami

/// What the still-image formats actually produce.
///
/// Every assertion here looks at the *bytes*, not at the setting that asked
/// for them. The bug this suite exists to prevent is the one that was already
/// shipping: a file named `.jpg` holding HEIF, because the format was a
/// setting nobody honoured.
@Suite("Image output formats")
struct ImageFormatTests {

    /// A small opaque gradient, as PNG. Opaque on purpose — the PNG path keeps
    /// PNG for anything with alpha, which is a different branch.
    private func sampleImage(width: Int = 64, height: Int = 64) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for x in 0..<width {
            context.setFillColor(red: Double(x) / Double(width), green: 0.4, blue: 0.8, alpha: 1)
            context.fill(CGRect(x: x, y: 0, width: 1, height: height))
        }
        let image = try #require(context.makeImage())
        let out = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(
            out as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return out as Data
    }

    /// What ImageIO says a blob is, which is the only opinion that matters —
    /// the extension is our claim, this is the file's.
    private func identifiedType(of data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceGetType(source) as String?
    }

    private func settings(_ format: OutputFormat) -> OptimizationSettings {
        var settings = OptimizationSettings()
        settings.rawOutputFormat = format
        settings.imageQuality = 0.8
        return settings
    }

    // MARK: - The vocabulary

    @Test("every format names a distinct extension")
    func extensionsAreDistinct() {
        let extensions = OutputFormat.allCases.map(\.fileExtension)
        // HEIF MAX and HEIF High are the same container at different
        // qualities, so they share one — everything else is its own.
        #expect(Set(extensions).count == OutputFormat.allCases.count - 1)
        #expect(OutputFormat.webp.fileExtension == "webp")
        #expect(OutputFormat.avif.fileExtension == "avif")
    }

    @Test("WebP is available, because Lathe brings its own encoder")
    func webPIsAvailable() {
        // Not a probe of the OS: ImageIO has no WebP encoder on any Apple
        // platform. This is available because libwebp is linked, so a failure
        // here means the dependency stopped being built in.
        #expect(OutputFormat.webp.isAvailable)
    }

    @Test("HEIF and JPEG are always offered")
    func baselineFormatsAreOffered() {
        #expect(OutputFormat.heifMax.isAvailable)
        #expect(OutputFormat.heifHigh.isAvailable)
        #expect(OutputFormat.jpeg.isAvailable)
        #expect(OutputFormat.availableCases.contains(.heifMax))
    }

    @Test("only encodable formats are offered")
    func availableCasesAreEncodable() {
        for format in OutputFormat.availableCases {
            #expect(format.isAvailable, "\(format.rawValue) was offered but cannot be encoded")
        }
    }

    // MARK: - What comes out

    @Test("choosing WebP produces WebP")
    func webPRoundTrip() async throws {
        let output = try await ImageOptimizer().optimize(
            data: try sampleImage(), sourceType: .jpeg, settings: settings(.webp))

        #expect(output.fileExtension == "webp")
        #expect(output.format == .webp)
        #expect(identifiedType(of: output.data) == "org.webmproject.webp")
    }

    @Test("choosing JPEG produces JPEG, not HEIF")
    func jpegRoundTrip() async throws {
        // This is the bug that was shipping: the format governed only the
        // quality number, and the destination was HEIC no matter what.
        let output = try await ImageOptimizer().optimize(
            data: try sampleImage(), sourceType: .jpeg, settings: settings(.jpeg))

        #expect(output.fileExtension == "jpg")
        #expect(identifiedType(of: output.data) == UTType.jpeg.identifier)
    }

    @Test("choosing HEIF produces HEIF")
    func heifRoundTrip() async throws {
        let output = try await ImageOptimizer().optimize(
            data: try sampleImage(), sourceType: .jpeg, settings: settings(.heifMax))

        #expect(output.fileExtension == "heic")
        let type = identifiedType(of: output.data)
        #expect(type == "public.heic" || type == "public.heif")
    }

    @Test("choosing AVIF produces AVIF, where the system can write it")
    func avifRoundTrip() async throws {
        // AVIF has no declared availability anywhere in the SDK, so this is
        // conditional by necessity rather than by laziness — and when the
        // system says no, the point is that nothing offered it.
        guard OutputFormat.avif.isAvailable else {
            #expect(!OutputFormat.availableCases.contains(.avif))
            return
        }

        let output = try await ImageOptimizer().optimize(
            data: try sampleImage(), sourceType: .jpeg, settings: settings(.avif))

        #expect(output.fileExtension == "avif")
        #expect(identifiedType(of: output.data) == "public.avif")
    }

    @Test("AVIF is written at even dimensions, so every browser can open it")
    func avifEvenDimensions() async throws {
        // ImageIO alone writes an odd-sized AVIF that libavif (Chrome, Firefox)
        // decodes a pixel too large or refuses as an invalid grid. Sami goes
        // through Lathe, which crops the last column and row instead.
        guard OutputFormat.avif.isAvailable else { return }
        let output = try await ImageOptimizer().optimize(
            data: try sampleImage(width: 601, height: 401), sourceType: .jpeg, settings: settings(.avif))
        let source = try #require(CGImageSourceCreateWithData(output.data as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == 600)
        #expect(properties[kCGImagePropertyPixelHeight] as? Int == 400)
        #expect(identifiedType(of: output.data) == "public.avif")
    }

    @Test("a PNG with alpha stays a PNG whatever format is chosen")
    func alphaKeepsPNG() async throws {
        let out = NSMutableData()
        let context = try #require(CGContext(
            data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 0.5)
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithData(
            out as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))

        let output = try await ImageOptimizer().optimize(
            data: out as Data, sourceType: .png, settings: settings(.webp))

        // Transparency has to survive, and this build's WebP encoder writes
        // stills from a source it re-decodes — the PNG path keeps its own
        // container instead, and says so rather than claiming .webp.
        #expect(output.fileExtension == "png")
        #expect(output.format == nil)
        #expect(identifiedType(of: output.data) == UTType.png.identifier)
    }

    // MARK: - The photo library

    @Test("a photo library never receives WebP or AVIF")
    func photoLibraryCoercesFormat() {
        for format in [OutputFormat.webp, .avif] {
            #expect(settings(format).forPhotosLibrary.rawOutputFormat == .heifMax)
        }
        // A format the library can hold is left exactly as chosen.
        for format in [OutputFormat.heifMax, .heifHigh, .jpeg] {
            #expect(settings(format).forPhotosLibrary.rawOutputFormat == format)
        }
    }

    @Test("an unavailable format degrades to HEIF rather than failing")
    func unavailableFormatDegrades() async throws {
        guard !OutputFormat.avif.isAvailable else { return }

        let output = try await ImageOptimizer().optimize(
            data: try sampleImage(), sourceType: .jpeg, settings: settings(.avif))

        // The person asked for a smaller file, not for an error.
        #expect(output.fileExtension == "heic")
    }
}
