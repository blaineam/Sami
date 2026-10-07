//
//  SWFFixtures.swift
//  Sami (DEBUG only — the unit tests and the UI-test fixtures share it)
//
//  Flash movies assembled from the file format at test time.
//
//  No third-party .swf is committed, and none is needed: a SWF is a header
//  and a list of length-prefixed tags, so a movie that exercises exactly one
//  thing is a few lines of bytes. The layout follows Lathe's own fixtures
//  (Tests/LatheSWFTests/SWFFixtures.swift and
//  Tests/LatheSWFRenderTests/AnimatedSWF.swift), which cannot be imported
//  from here.
//

#if DEBUG

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

nonisolated enum SWFFixtures {

    // MARK: - Movies

    /// A red square moving across a dark stage — vector art and a timeline,
    /// nothing embedded. The smallest movie that only looks right if a real
    /// player drew it, and the one Extract has to call vector-only.
    static let squareColour: (UInt8, UInt8, UInt8) = (0xFF, 0x00, 0x00)

    static func movingSquare(
        width: Int = 160, height: Int = 120, frameRate: Double = 8, frameCount: Int = 4,
        side: Int = 30, step: Int = 36
    ) -> Data {
        var tags = [tag(9, Data([0x10, 0x18, 0x20]))]  // SetBackgroundColor
        tags.append(defineSquare(id: 1, side: side))
        for frame in 0..<frameCount {
            tags.append(placeObject2(id: 1, depth: 1, x: 10 + frame * step,
                                     y: (height - side) / 2, isMove: frame > 0))
            tags.append(tag(1))  // ShowFrame
        }
        return movie(tags: tags, version: 8, width: width, height: height,
                     frameRate: frameRate, frameCount: UInt16(frameCount))
    }

    /// A movie carrying one JPEG, one PCM sound, one ADPCM sound that cannot
    /// be decoded, and a vector shape — so an extraction has something to
    /// recover, something to skip by codec, and something to skip as art.
    static func withMedia() -> Data {
        let pcm = Data((0..<2205).flatMap { i -> [UInt8] in
            let sample = Int16(8000 * sin(Double(i) * 0.06))
            return [UInt8(truncatingIfNeeded: sample), UInt8(truncatingIfNeeded: sample >> 8)]
        })
        return movie(tags: [
            tag(21, u16(1) + jpeg()),                                   // DefineBitsJPEG2
            defineSound(id: 2, format: 3, sampleCount: 2205, data: pcm), // PCM, little-endian
            defineSound(id: 3, format: 1, sampleCount: 100,
                        data: Data(repeating: 0x55, count: 64)),         // ADPCM
            defineSquare(id: 4, side: 20),
            tag(1),
        ])
    }

    // MARK: - Pieces

    static func movie(
        tags: [Data], version: UInt8 = 6, width: Int = 160, height: Int = 120,
        frameRate: Double = 12, frameCount: UInt16 = 1
    ) -> Data {
        var body = rect(width: width * 20, height: height * 20)
        body += u16(UInt16((frameRate * 256).rounded()))
        body += u16(frameCount)
        for item in tags { body += item }
        body += tag(0)  // End
        return Data("FWS".utf8) + Data([version]) + u32(UInt32(8 + body.count)) + body
    }

    static func tag(_ code: UInt16, _ body: Data = Data()) -> Data {
        if body.count < 0x3F {
            return u16(code << 6 | UInt16(body.count)) + body
        }
        return u16(code << 6 | 0x3F) + u32(UInt32(body.count)) + body
    }

    /// `DefineSound`: format, rate index 1 (11 kHz), 16-bit, mono.
    static func defineSound(id: UInt16, format: UInt8, sampleCount: UInt32, data: Data) -> Data {
        var bits = BitWriter()
        bits.write(UInt32(format), bits: 4)
        bits.write(1, bits: 2)
        bits.write(1, bits: 1)
        bits.write(0, bits: 1)
        return tag(14, u16(id) + bits.finish() + u32(sampleCount) + data)
    }

    /// `DefineShape`: one solid red fill, a closed square.
    static func defineSquare(id: UInt16, side: Int) -> Data {
        let twips = Int32(side * 20)
        var body = u16(id) + rect(width: Int(twips), height: Int(twips))
        body += Data([1, 0x00, squareColour.0, squareColour.1, squareColour.2])
        body += Data([0])     // no line styles
        body += Data([0x10])  // NumFillBits 1, NumLineBits 0

        var bits = BitWriter()
        bits.write(0, bits: 1)  // non-edge
        bits.write(0, bits: 1)  // StateNewStyles
        bits.write(0, bits: 1)  // StateLineStyle
        bits.write(0, bits: 1)  // StateFillStyle1
        bits.write(1, bits: 1)  // StateFillStyle0
        bits.write(1, bits: 1)  // StateMoveTo
        bits.write(16, bits: 5)
        bits.writeSigned(0, bits: 16)
        bits.writeSigned(0, bits: 16)
        bits.write(1, bits: 1)  // FillStyle0 = 1
        for (dx, dy) in [(twips, 0), (0, twips), (-twips, 0), (0, -twips)] {
            bits.write(1, bits: 1)  // edge
            bits.write(1, bits: 1)  // straight
            bits.write(16 - 2, bits: 4)
            bits.write(1, bits: 1)  // general line
            bits.writeSigned(dx, bits: 16)
            bits.writeSigned(dy, bits: 16)
        }
        bits.write(0, bits: 6)  // EndShapeRecord
        body += bits.finish()
        return tag(2, body)
    }

    /// `PlaceObject2` with a translate-only matrix; a move after the first frame.
    static func placeObject2(id: UInt16, depth: UInt16, x: Int, y: Int, isMove: Bool) -> Data {
        var body = Data([isMove ? 0x05 : 0x06]) + u16(depth)
        if !isMove { body += u16(id) }
        var bits = BitWriter()
        bits.write(0, bits: 1)  // HasScale
        bits.write(0, bits: 1)  // HasRotate
        bits.write(16, bits: 5)
        bits.writeSigned(Int32(x * 20), bits: 16)
        bits.writeSigned(Int32(y * 20), bits: 16)
        body += bits.finish()
        return tag(26, body)
    }

    /// A genuine JPEG of a solid colour, made by ImageIO.
    static func jpeg(width: Int = 16, height: Int = 12) -> Data {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(
            output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        _ = CGImageDestinationFinalize(destination)
        return output as Data
    }

    /// A `RECT` from the origin, in twips.
    static func rect(width: Int, height: Int) -> Data {
        var bits = BitWriter()
        bits.write(20, bits: 5)
        bits.writeSigned(0, bits: 20)
        bits.writeSigned(Int32(width), bits: 20)
        bits.writeSigned(0, bits: 20)
        bits.writeSigned(Int32(height), bits: 20)
        return bits.finish()
    }

    static func u16(_ value: UInt16) -> Data {
        Data([UInt8(value & 0xFF), UInt8(value >> 8)])
    }

    static func u32(_ value: UInt32) -> Data {
        Data((0..<4).map { UInt8((value >> ($0 * 8)) & 0xFF) })
    }

    /// Bit fields, most significant bit first, the way SWF packs them.
    struct BitWriter {
        private var bytes: [UInt8] = []
        private var current: UInt8 = 0
        private var filled = 0

        mutating func write(_ value: UInt32, bits: Int) {
            for shift in stride(from: bits - 1, through: 0, by: -1) {
                current = (current << 1) | UInt8((value >> UInt32(shift)) & 1)
                filled += 1
                if filled == 8 {
                    bytes.append(current)
                    current = 0
                    filled = 0
                }
            }
        }

        mutating func writeSigned(_ value: Int32, bits: Int) {
            write(UInt32(bitPattern: value) & ((UInt32(1) << bits) - 1), bits: bits)
        }

        mutating func finish() -> Data {
            if filled > 0 { bytes.append(current << (8 - filled)) }
            return Data(bytes)
        }
    }

    // MARK: - Reading pictures back

    /// The leftmost column of clearly red pixels, or nil if there are none.
    static func squareLeftEdge(in image: CGImage) -> Int? {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var leftmost: Int?
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                // GIF palettes shift colours a little; "clearly red" allows for it.
                if pixels[i] > 180, pixels[i + 1] < 80, pixels[i + 2] < 80 {
                    leftmost = min(leftmost ?? x, x)
                }
            }
        }
        return leftmost
    }

    /// A solid-colour PNG, for writer tests that need frames but no player.
    static func png(to url: URL, gray: CGFloat, width: Int = 64, height: Int = 48) throws {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: gray, green: gray, blue: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let destination = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}

#endif
