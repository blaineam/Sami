//
//  FrameCompositionTests.swift
//  SamiTests
//
//  Many images in, one file out. Every test reads the output back with a
//  reader that is not the writer — ImageIO for animations, AVFoundation for
//  video, Core Graphics for PDF, a hand-rolled ZIP directory walk for CBZ — and
//  checks what a person would: how many frames, how long, which way up, and in
//  what order.
//

@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Sami

@Suite("Combining frames")
struct FrameCompositionTests {

    private func options(
        _ output: FrameComposition.Output, _ configure: (inout FrameComposition.Options) -> Void = { _ in }
    ) -> FrameComposition.Options {
        var options = FrameComposition.Options()
        options.output = output
        options.longestEdge = nil
        configure(&options)
        return options
    }

    /// A solid, saturated colour per index, so the order can be read back off
    /// the pixels — saturated primaries survive a GIF palette recognisably.
    private static let palette: [(UInt8, UInt8, UInt8)] = [
        (255, 0, 0), (0, 255, 0), (0, 0, 255), (255, 255, 0), (0, 255, 255), (255, 0, 255),
    ]

    private func solid(_ index: Int, width: Int = 40, height: Int = 30) throws -> CGImage {
        let (r, g, b) = Self.palette[index % Self.palette.count]
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(
            red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    /// The centre pixel of `image`, as RGB.
    private func centre(_ image: CGImage) throws -> (UInt8, UInt8, UInt8) {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(
            x: -CGFloat(image.width) / 2, y: -CGFloat(image.height) / 2,
            width: CGFloat(image.width), height: CGFloat(image.height)))
        return (pixel[0], pixel[1], pixel[2])
    }

    private func close(_ a: (UInt8, UInt8, UInt8), _ b: (UInt8, UInt8, UInt8)) -> Bool {
        // Loose: a GIF palette and a colour-space round trip move a channel by
        // a few dozen, and the palette entries are 255 apart.
        abs(Int(a.0) - Int(b.0)) < 80 && abs(Int(a.1) - Int(b.1)) < 80 && abs(Int(a.2) - Int(b.2)) < 80
    }

    // MARK: - Order

    @Test("names sort the way people read them")
    func naturalOrder() {
        let names = ["frame-10.png", "frame-2.png", "frame-1.png", "Frame-3.png"]
        let sorted = FrameComposition.naturalOrder(names.map { URL(fileURLWithPath: "/x/\($0)") })
        #expect(sorted.map(\.lastPathComponent) == ["frame-1.png", "frame-2.png", "Frame-3.png", "frame-10.png"])
    }

    @Test("a folder lists its images in reading order and nothing else")
    func folderListing() throws {
        let directory = try MediaFixtures.directory("combine-folder")
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try MediaFixtures.frames(count: 11, in: directory)
        try Data("notes".utf8).write(to: directory.appendingPathComponent("notes.txt"))
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("sub"), withIntermediateDirectories: true)

        let images = try FrameComposition.images(inFolder: directory)
        #expect(images.count == 11)
        #expect(images.first?.lastPathComponent == "frame-1.png")
        #expect(images[1].lastPathComponent == "frame-2.png")
        #expect(images.last?.lastPathComponent == "frame-11.png")
    }

    @Test("the output takes the order given, not the order on disk")
    func orderIsTheCallers() async throws {
        let directory = try MediaFixtures.directory("combine-order")
        defer { try? FileManager.default.removeItem(at: directory) }
        let urls = try (0..<4).map { index in
            try MediaFixtures.writeImage(
                solid(index), to: directory.appendingPathComponent("f\(index).png"), type: .png)
        }
        let reversed = Array(urls.reversed())

        let outcome = try await FrameComposition.compose(
            reversed, into: directory.appendingPathComponent("out"), name: "order",
            options: options(.gif))

        let source = try #require(CGImageSourceCreateWithURL(outcome.url as CFURL, nil))
        #expect(CGImageSourceGetCount(source) == 4)
        for (position, inputIndex) in [3, 2, 1, 0].enumerated() {
            let frame = try #require(CGImageSourceCreateImageAtIndex(source, position, nil))
            let got = try centre(frame)
            #expect(close(got, Self.palette[inputIndex]),
                    "frame \(position) is \(got), expected input \(inputIndex)")
        }
    }

    @Test("names come from what the inputs share")
    func combinedName() {
        let urls = ["holiday-001.jpg", "holiday-002.jpg", "holiday-010.jpg"]
            .map { URL(fileURLWithPath: "/x/\($0)") }
        #expect(QuickTaskView.combinedName(for: urls) == "holiday")
        let unrelated = ["a.png", "b.png"].map { URL(fileURLWithPath: "/x/\($0)") }
        #expect(QuickTaskView.combinedName(for: unrelated) == "Combined")
    }

    // MARK: - Animations

    @Test("a GIF has a frame per image, the frame rate's timing and the loop count asked for")
    func gif() async throws {
        let directory = try MediaFixtures.directory("combine-gif")
        defer { try? FileManager.default.removeItem(at: directory) }
        let urls = try MediaFixtures.frames(count: 12, in: directory)

        let outcome = try await FrameComposition.compose(
            urls, into: directory.appendingPathComponent("out"), name: "clip",
            options: options(.gif) {
                $0.timing = .framesPerSecond(10)
                $0.loopCount = 3
            })

        #expect(outcome.url.lastPathComponent == "clip.gif")
        #expect(outcome.itemCount == 12)
        let back = try MediaFixtures.animation(at: outcome.url)
        #expect(back.frames == 12)
        #expect(abs(back.duration - 1.2) < 0.02, "duration \(back.duration)")
        #expect(back.loop == 3)
    }

    @Test("an APNG takes a fixed delay and loops forever by default")
    func apng() async throws {
        let directory = try MediaFixtures.directory("combine-apng")
        defer { try? FileManager.default.removeItem(at: directory) }
        let urls = try MediaFixtures.frames(count: 5, in: directory)

        let outcome = try await FrameComposition.compose(
            urls, into: directory.appendingPathComponent("out"), name: "clip",
            options: options(.apng) { $0.timing = .delay(seconds: 0.25) })

        #expect(outcome.url.pathExtension == "png")
        let back = try MediaFixtures.animation(at: outcome.url)
        #expect(back.frames == 5)
        #expect(abs(back.duration - 1.25) < 0.02, "duration \(back.duration)")
        #expect(back.loop == 0)
    }

    @Test("an animated WebP holds every frame, with the delay and loops asked for",
          .enabled(if: FrameComposition.Output.webp.isAvailable))
    func animatedWebP() async throws {
        let directory = try MediaFixtures.directory("combine-webp")
        defer { try? FileManager.default.removeItem(at: directory) }
        let urls = try MediaFixtures.frames(count: 4, in: directory)

        let outcome = try await FrameComposition.compose(
            urls, into: directory.appendingPathComponent("out"), name: "clip",
            options: options(.webp) {
                $0.timing = .delay(seconds: 0.25)
                $0.loopCount = 2
            })

        #expect(outcome.url.lastPathComponent == "clip.webp")
        let back = try MediaFixtures.animation(at: outcome.url)
        #expect(back.frames == 4)
        #expect(abs(back.duration - 1.0) < 0.02, "duration \(back.duration)")
        #expect(back.loop == 2)
    }

    @Test("a HEIC sequence holds every frame",
          .enabled(if: FrameComposition.Output.heics.isAvailable))
    func heics() async throws {
        let directory = try MediaFixtures.directory("combine-heics")
        defer { try? FileManager.default.removeItem(at: directory) }
        let urls = try MediaFixtures.frames(count: 6, in: directory)

        let outcome = try await FrameComposition.compose(
            urls, into: directory.appendingPathComponent("out"), name: "clip",
            options: options(.heics) { $0.timing = .framesPerSecond(12) })

        #expect(outcome.url.pathExtension == "heics")
        let back = try MediaFixtures.animation(at: outcome.url)
        #expect(back.frames == 6)
        #expect(abs(back.duration - 0.5) < 0.02, "duration \(back.duration)")
    }

    @Test("the longest edge caps the canvas, keeping its shape")
    func longestEdge() async throws {
        let directory = try MediaFixtures.directory("combine-edge")
        defer { try? FileManager.default.removeItem(at: directory) }
        let urls = try MediaFixtures.frames(count: 3, width: 400, height: 300, in: directory)

        let outcome = try await FrameComposition.compose(
            urls, into: directory.appendingPathComponent("out"), name: "small",
            options: options(.gif) { $0.longestEdge = 100 })

        let source = try #require(CGImageSourceCreateWithURL(outcome.url as CFURL, nil))
        let properties = try #require(CGImageSourceCopyProperties(source, nil) as? [CFString: Any])
        let gif = try #require(properties[kCGImagePropertyGIFDictionary] as? [CFString: Any])
        #expect(gif[kCGImagePropertyGIFCanvasPixelWidth] as? Int == 100)
        #expect(gif[kCGImagePropertyGIFCanvasPixelHeight] as? Int == 75)
    }

    @Test("mixed sizes are fitted by default and refused when asked")
    func mixedSizes() async throws {
        let directory = try MediaFixtures.directory("combine-mixed")
        defer { try? FileManager.default.removeItem(at: directory) }
        let big = try MediaFixtures.writeImage(
            MediaFixtures.image(width: 80, height: 60, seed: 1),
            to: directory.appendingPathComponent("a.png"), type: .png)
        let small = try MediaFixtures.writeImage(
            MediaFixtures.image(width: 30, height: 30, seed: 2),
            to: directory.appendingPathComponent("b.png"), type: .png)

        let fitted = try await FrameComposition.compose(
            [big, small], into: directory.appendingPathComponent("out"), name: "fit",
            options: options(.apng))
        let fittedSource = try #require(CGImageSourceCreateWithURL(fitted.url as CFURL, nil))
        #expect(CGImageSourceGetCount(fittedSource) == 2)
        let second = try #require(CGImageSourceCreateImageAtIndex(fittedSource, 1, nil))
        #expect(second.width == 80 && second.height == 60)

        await #expect(throws: (any Error).self) {
            _ = try await FrameComposition.compose(
                [big, small], into: directory.appendingPathComponent("out"), name: "refuse",
                options: options(.apng) { $0.sizeMismatch = .refuse })
        }
    }

    @Test("an animated input keeps its own frames and delays")
    func animatedInputExpands() async throws {
        let directory = try MediaFixtures.directory("combine-anim")
        defer { try? FileManager.default.removeItem(at: directory) }
        // Four frames alternating 0.05 s and 0.1 s: 0.3 s.
        let animation = directory.appendingPathComponent("loop.gif")
        try AnimatedImage.encode(
            try (0..<4).map { index in
                AnimatedImage.Frame(
                    image: try MediaFixtures.image(width: 50, height: 40, seed: index),
                    delay: index.isMultiple(of: 2) ? 0.05 : 0.1)
            },
            to: animation, format: .gif)
        let still = try MediaFixtures.writeImage(
            MediaFixtures.image(width: 50, height: 40, seed: 9),
            to: directory.appendingPathComponent("still.png"), type: .png)

        let outcome = try await FrameComposition.compose(
            [animation, still], into: directory.appendingPathComponent("out"), name: "mixed",
            options: options(.apng) { $0.timing = .keepSource(fallback: 0.5) })

        let back = try MediaFixtures.animation(at: outcome.url)
        #expect(back.frames == 5)
        #expect(abs(back.duration - 0.8) < 0.02, "duration \(back.duration)")
    }

    // MARK: - Video

    @Test("a video has every frame, at the rate asked for",
          arguments: FrameComposition.FrameVideoCodec.allCases)
    func video(codec: FrameComposition.FrameVideoCodec) async throws {
        let directory = try MediaFixtures.directory("combine-video")
        defer { try? FileManager.default.removeItem(at: directory) }
        let urls = try MediaFixtures.frames(count: 10, width: 160, height: 120, in: directory)

        let outcome = try await FrameComposition.compose(
            urls, into: directory.appendingPathComponent("out"), name: "clip",
            options: options(.video) {
                $0.videoCodec = codec
                $0.timing = .framesPerSecond(5)
            })

        #expect(outcome.url.pathExtension == "mp4")
        let back = try await MediaFixtures.readBack(outcome.url)
        #expect(back.codec == (codec == .h264 ? kCMVideoCodecType_H264 : kCMVideoCodecType_HEVC))
        #expect(back.sampleCount == 10)
        #expect(back.decodedFrames == 10)
        #expect(abs(back.duration - 2.0) < 0.05, "duration \(back.duration)")
        #expect(back.naturalSize == CGSize(width: 160, height: 120))
    }

    // MARK: - Documents

    @Test("a PDF has a page per image, sized as asked, with photos upright")
    func pdf() async throws {
        let directory = try MediaFixtures.directory("combine-pdf")
        defer { try? FileManager.default.removeItem(at: directory) }
        var urls = try MediaFixtures.frames(count: 3, width: 64, height: 48, in: directory)
        // A JPEG stored landscape with "rotate 90° clockwise" in its EXIF, as a
        // phone stores a portrait photo. Upright, it is 48 wide and 64 tall.
        let sideways = try MediaFixtures.writeImage(
            MediaFixtures.image(width: 64, height: 48, seed: 4),
            to: directory.appendingPathComponent("portrait.jpg"), type: .jpeg,
            properties: [kCGImagePropertyOrientation: 6])
        urls.append(sideways)

        let pixels = try await FrameComposition.compose(
            urls, into: directory.appendingPathComponent("out"), name: "doc",
            options: options(.pdf))
        #expect(pixels.itemCount == 4)
        let document = try #require(CGPDFDocument(pixels.url as CFURL))
        #expect(document.numberOfPages == 4)
        let first = try #require(document.page(at: 1)).getBoxRect(.mediaBox)
        #expect(first.size == CGSize(width: 64, height: 48))
        let last = try #require(document.page(at: 4)).getBoxRect(.mediaBox)
        #expect(last.size == CGSize(width: 48, height: 64), "the portrait page is \(last.size)")

        let letter = try await FrameComposition.compose(
            urls, into: directory.appendingPathComponent("out"), name: "letter",
            options: options(.pdf) { $0.pageSize = .letter })
        let letterDocument = try #require(CGPDFDocument(letter.url as CFURL))
        #expect(letterDocument.numberOfPages == 4)
        for index in 1...4 {
            let box = try #require(letterDocument.page(at: index)).getBoxRect(.mediaBox)
            #expect(box.size == CGSize(width: 612, height: 792))
        }
    }

    @Test("a comic archive has a member per page, named in order, in formats readers show")
    func cbz() async throws {
        let directory = try MediaFixtures.directory("combine-cbz")
        defer { try? FileManager.default.removeItem(at: directory) }
        var urls = try MediaFixtures.frames(count: 10, in: directory)
        let heic = try MediaFixtures.writeImage(
            MediaFixtures.image(width: 64, height: 48, seed: 20),
            to: directory.appendingPathComponent("scan.heic"), type: .heic)
        urls.insert(heic, at: 2)
        let webp = directory.appendingPathComponent("panel.webp")
        try await WebPFixtures.still(try MediaFixtures.image(width: 64, height: 48, seed: 21)).write(to: webp)
        urls.append(webp)

        let outcome = try await FrameComposition.compose(
            urls, into: directory.appendingPathComponent("out"), name: "issue",
            options: options(.cbz))

        #expect(outcome.url.pathExtension == "cbz")
        #expect(outcome.itemCount == 12)
        let names = try Self.zipMemberNames(Data(contentsOf: outcome.url))
        #expect(names.count == 12)
        #expect(names == names.sorted(), "members sort in page order: \(names)")
        // The HEIC became a JPEG; PNG and WebP went in as themselves.
        #expect(names[2].hasSuffix(".jpg"), "\(names[2])")
        #expect(names[0].hasSuffix(".png"))
        #expect(names[11].hasSuffix(".webp"))
        #expect(!names.contains { $0.hasSuffix(".heic") })
    }

    @Test("nothing to combine is an error, not an empty file")
    func empty() async throws {
        let directory = try MediaFixtures.directory("combine-empty")
        defer { try? FileManager.default.removeItem(at: directory) }
        await #expect(throws: FrameComposition.Failure.nothingToCombine) {
            _ = try await FrameComposition.compose(
                [], into: directory, name: "none", options: options(.gif))
        }
    }

    @Test("an existing output is never overwritten")
    func uniqueNames() async throws {
        let directory = try MediaFixtures.directory("combine-names")
        defer { try? FileManager.default.removeItem(at: directory) }
        let urls = try MediaFixtures.frames(count: 2, in: directory)
        let out = directory.appendingPathComponent("out")

        let first = try await FrameComposition.compose(urls, into: out, name: "same", options: options(.gif))
        let second = try await FrameComposition.compose(urls, into: out, name: "same", options: options(.gif))
        #expect(first.url.lastPathComponent == "same.gif")
        #expect(second.url.lastPathComponent == "same 2.gif")
    }

    // MARK: - ZIP

    /// Member names from a ZIP's central directory, in directory order.
    static func zipMemberNames(_ data: Data) throws -> [String] {
        let bytes = [UInt8](data)
        func u16(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
        func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }

        var end = bytes.count - 22
        while end >= 0, u32(end) != 0x0605_4B50 { end -= 1 }
        #expect(end >= 0, "no end-of-central-directory record")
        guard end >= 0 else { return [] }

        let count = u16(end + 10)
        var offset = u32(end + 16)
        var names: [String] = []
        for _ in 0..<count {
            #expect(u32(offset) == 0x0201_4B50)
            let nameLength = u16(offset + 28)
            let extraLength = u16(offset + 30)
            let commentLength = u16(offset + 32)
            names.append(String(decoding: bytes[(offset + 46)..<(offset + 46 + nameLength)], as: UTF8.self))
            offset += 46 + nameLength + extraLength + commentLength
        }
        return names
    }
}
