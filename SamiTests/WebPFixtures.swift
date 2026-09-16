//
//  WebPFixtures.swift
//  SamiTests
//
//  WebP files for the tests, still and animated.
//
//  ImageIO reads WebP and writes none of it, and Lathe writes stills only —
//  it vendors libwebp's encoder, not its muxer. So an animated WebP is made
//  here by hand: encode each frame as a still with Lathe, then wrap the image
//  chunks in the RIFF container's `ANMF` frames. The container is simple and
//  documented (developers.google.com/speed/webp/docs/riff_container), and a
//  hand-built file that ImageIO decodes frame by frame is as good a fixture as
//  any.
//

import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Sami

enum WebPFixtures {

    /// PNG bytes for an image.
    static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(
            data as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// A still WebP, through the same encoder the app uses.
    static func still(_ image: CGImage, quality: Double = 0.9) async throws -> Data {
        try await LatheWebP.encode(data: try png(image), quality: quality)
    }

    /// An animated WebP of `images`, each shown for `durationMs`, looping
    /// `loopCount` times (0 = forever).
    static func animated(
        _ images: [CGImage], durationMs: Int, loopCount: Int = 0
    ) async throws -> Data {
        let width = try #require(images.first).width
        let height = try #require(images.first).height

        var body = Data("WEBP".utf8)
        // VP8X: animation flag, canvas size.
        var vp8x = Data([0x02, 0, 0, 0])
        vp8x.append(le24(width - 1))
        vp8x.append(le24(height - 1))
        body.append(chunk("VP8X", vp8x))
        // ANIM: background colour (BGRA), loop count.
        var anim = Data([0, 0, 0, 0])
        anim.append(contentsOf: [UInt8(loopCount & 0xFF), UInt8((loopCount >> 8) & 0xFF)])
        body.append(chunk("ANIM", anim))

        for image in images {
            let still = try await still(image)
            var frame = Data()
            frame.append(le24(0)) // X / 2
            frame.append(le24(0)) // Y / 2
            frame.append(le24(image.width - 1))
            frame.append(le24(image.height - 1))
            frame.append(le24(durationMs))
            frame.append(0x02) // do not blend, do not dispose
            frame.append(imageChunks(of: still))
            body.append(chunk("ANMF", frame))
        }

        var file = Data("RIFF".utf8)
        file.append(le32(body.count))
        file.append(body)
        return file
    }

    /// The `ALPH`/`VP8 `/`VP8L` chunks of a still WebP, headers included.
    private static func imageChunks(of webp: Data) -> Data {
        let bytes = [UInt8](webp)
        var out = Data()
        var offset = 12
        while offset + 8 <= bytes.count {
            let tag = String(decoding: bytes[offset..<offset + 4], as: UTF8.self)
            let size = Int(bytes[offset + 4]) | Int(bytes[offset + 5]) << 8
                | Int(bytes[offset + 6]) << 16 | Int(bytes[offset + 7]) << 24
            let end = min(bytes.count, offset + 8 + size + (size & 1))
            if ["ALPH", "VP8 ", "VP8L"].contains(tag) {
                out.append(contentsOf: bytes[offset..<end])
            }
            offset = end
        }
        return out
    }

    private static func chunk(_ tag: String, _ payload: Data) -> Data {
        var data = Data(tag.utf8)
        data.append(le32(payload.count))
        data.append(payload)
        if payload.count % 2 == 1 { data.append(0) }
        return data
    }

    private static func le24(_ value: Int) -> Data {
        Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF)])
    }

    private static func le32(_ value: Int) -> Data {
        Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF),
              UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)])
    }
}
