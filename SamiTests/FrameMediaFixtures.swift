// Image and encoded-video fixtures, added beside `MediaFixtures` by the
// frame-combination work. Its clip builder is `encodedClip` rather than a
// second `clip`: both had every parameter defaulted before `in:`, so a
// bare `clip(in:)` would have been ambiguous between them.

//
//  MediaFixtures.swift
//  SamiTests
//
//  Images and clips built on demand, so the suites that read media back carry
//  no binary fixtures.
//

@preconcurrency import AVFoundation
import CoreGraphics
@preconcurrency import CoreVideo
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import VideoToolbox

extension MediaFixtures {

    static func directory(_ prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A picture that differs per `seed`: a coloured field with a bar across
    /// it, so no two frames are the same and orientation is visible.
    static func image(width: Int, height: Int, seed: Int, alpha: Bool = false) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedFirst : .noneSkipFirst).rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue))
        let shade = Double((seed * 37) % 256) / 255
        context.setFillColor(CGColor(red: shade, green: 1 - shade, blue: 0.4, alpha: alpha ? 0.5 : 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        let barY = (seed * 7) % max(1, height - 4)
        context.fill(CGRect(x: 0, y: barY, width: width, height: max(2, height / 10)))
        return try #require(context.makeImage())
    }

    /// Deterministic noise: detail an encoder cannot throw away for free, so a
    /// lower quality setting visibly produces a smaller file.
    static func noise(width: Int, height: Int, seed: UInt64) throws -> CGImage {
        var state = seed | 1
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            for channel in 0..<3 {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                pixels[index + channel] = UInt8(truncatingIfNeeded: state >> 56)
            }
        }
        let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
        return try #require(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    /// Writes one still through ImageIO. WebP is not among the things ImageIO
    /// writes; see `WebPFixtures`.
    @discardableResult
    static func writeImage(
        _ image: CGImage, to url: URL, type: UTType,
        properties: [CFString: Any] = [:]
    ) throws -> URL {
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    /// A numbered run of stills — `frame-1.png` … — deliberately *unpadded*,
    /// because a plain string sort gets that order wrong.
    static func frames(
        count: Int, width: Int = 64, height: Int = 48,
        type: UTType = .png, ext: String = "png", in directory: URL
    ) throws -> [URL] {
        try (1...count).map { index in
            try writeImage(
                image(width: width, height: height, seed: index),
                to: directory.appendingPathComponent("frame-\(index).\(ext)"), type: type)
        }
    }

    /// Frame count and duration of an animated image, read back with ImageIO.
    static func animation(at url: URL) throws -> (frames: Int, duration: Double, loop: Int?) {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let count = CGImageSourceGetCount(source)
        var total = 0.0
        let keys: [(CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime),
            (kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSUnclampedDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime),
        ]
        for index in 0..<count {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
            for (container, key) in keys {
                if let dictionary = properties[container] as? [CFString: Any],
                   let delay = dictionary[key] as? Double {
                    total += delay
                    break
                }
            }
        }
        var loop: Int?
        let file = CGImageSourceCopyProperties(source, nil) as? [CFString: Any] ?? [:]
        let loopKeys: [(CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFLoopCount),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGLoopCount),
            (kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSLoopCount),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPLoopCount),
        ]
        for (container, key) in loopKeys {
            if let dictionary = file[container] as? [CFString: Any], let value = dictionary[key] as? Int {
                loop = value
            }
        }
        return (count, total, loop)
    }

    // MARK: - Video

    struct ClipOptions {
        var width = 320
        var height = 240
        var frames = 60
        var fps: Int32 = 30
        var audio = true
        var codec: AVVideoCodecType = .h264
        /// Rotates the display 90°, as a portrait phone recording is stored.
        var portrait = false
        /// A 10-bit HLG HEVC clip, as an iPhone records HDR.
        var hdr = false
    }

    /// A clip with moving content and, optionally, a tone.
    static func encodedClip(_ options: ClipOptions = ClipOptions(), in directory: URL) async throws -> URL {
        let url = directory.appendingPathComponent("clip-\(UUID().uuidString.prefix(6)).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)

        var settings: [String: Any] = [
            AVVideoCodecKey: options.hdr ? AVVideoCodecType.hevc : options.codec,
            AVVideoWidthKey: options.width, AVVideoHeightKey: options.height,
        ]
        if options.hdr {
            settings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ]
            settings[AVVideoCompressionPropertiesKey] = [
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String,
            ]
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        if options.portrait {
            input.transform = CGAffineTransform(rotationAngle: .pi / 2)
        }
        let format = options.hdr
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            : kCVPixelFormatType_32BGRA
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: format,
                kCVPixelBufferWidthKey as String: options.width,
                kCVPixelBufferHeightKey as String: options.height,
            ])
        writer.add(input)

        var audioInput: AVAssetWriterInput?
        if options.audio {
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 64_000,
            ])
            audio.expectsMediaDataInRealTime = false
            writer.add(audio)
            audioInput = audio
        }

        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        // Both tracks fed from `requestMediaDataWhenReady`, each on its own
        // queue. Polling `isReadyForMoreMediaData` from a loop that feeds them
        // in turn stalls intermittently — the writer holds one track back
        // until the other catches up, on a schedule the loop cannot see.
        // Each of these is only touched from its own track's serial queue.
        nonisolated(unsafe) let pool = try #require(adaptor.pixelBufferPool)
        nonisolated(unsafe) let frameAdaptor = adaptor
        nonisolated(unsafe) let picture = input
        nonisolated(unsafe) let tone = options.audio
            ? try toneSamples(seconds: Double(options.frames) / Double(options.fps))
            : []
        let frames = options.frames, fps = options.fps
        let width = options.width, height = options.height

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    let next = Counter()
                    picture.requestMediaDataWhenReady(on: DispatchQueue(label: "fixture.video")) {
                        while picture.isReadyForMoreMediaData, next.value < frames {
                            let frame = next.value
                            var buffer: CVPixelBuffer?
                            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
                            guard let pixels = buffer else { break }
                            fill(pixels, frame: frame, width: width, height: height)
                            frameAdaptor.append(pixels, withPresentationTime:
                                CMTime(value: CMTimeValue(frame), timescale: fps))
                            next.value += 1
                        }
                        if next.value >= frames {
                            picture.markAsFinished()
                            done.resume()
                        }
                    }
                }
            }
            if let audioInput {
                nonisolated(unsafe) let soundInput = audioInput
                group.addTask {
                    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                        let next = Counter()
                        soundInput.requestMediaDataWhenReady(on: DispatchQueue(label: "fixture.audio")) {
                            while soundInput.isReadyForMoreMediaData, next.value < tone.count {
                                soundInput.append(tone[next.value])
                                next.value += 1
                            }
                            if next.value >= tone.count {
                                soundInput.markAsFinished()
                                done.resume()
                            }
                        }
                    }
                }
            }
        }

        await writer.finishWriting()
        #expect(writer.status == .completed, "fixture clip failed: \(String(describing: writer.error))")
        return url
    }

    /// A position shared with a writer's callback queue, which only ever
    /// touches it from that one serial queue.
    private final class Counter: @unchecked Sendable {
        var value = 0
    }

    private static func fill(_ pixels: CVPixelBuffer, frame: Int, width: Int, height: Int) {
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        if CVPixelBufferGetPlaneCount(pixels) == 2 {
            // 10-bit, MSB-aligned: a horizontal ramp that moves.
            let y = CVPixelBufferGetBaseAddressOfPlane(pixels, 0)!.assumingMemoryBound(to: UInt16.self)
            let yStride = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0) / 2
            for row in 0..<height {
                for col in 0..<width {
                    let value = UInt16(64 + ((col + frame * 4) % width) * 800 / width)
                    y[row * yStride + col] = value << 6
                }
            }
            let uv = CVPixelBufferGetBaseAddressOfPlane(pixels, 1)!.assumingMemoryBound(to: UInt16.self)
            let uvStride = CVPixelBufferGetBytesPerRowOfPlane(pixels, 1) / 2
            for row in 0..<(height / 2) {
                for col in 0..<(width / 2) {
                    uv[row * uvStride + col * 2] = UInt16(512 + (row % 64)) << 6
                    uv[row * uvStride + col * 2 + 1] = UInt16(512 - (col % 64)) << 6
                }
            }
            return
        }
        let base = CVPixelBufferGetBaseAddress(pixels)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        for row in 0..<height {
            for col in 0..<width {
                let offset = row * stride + col * 4
                base[offset] = UInt8((col + frame * 5) & 0xFF)
                base[offset + 1] = UInt8((row * 2 + frame) & 0xFF)
                base[offset + 2] = UInt8((col ^ row) & 0xFF)
                base[offset + 3] = 0xFF
            }
        }
    }

    private static func toneSamples(seconds: Double) throws -> [CMSampleBuffer] {
        let rate = 44_100.0
        var format = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2,
            mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        var description: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &format, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil,
            formatDescriptionOut: &description)
        let audioFormat = try #require(description)

        let chunk = 1470
        let total = Int(seconds * rate)
        var written = 0
        var result: [CMSampleBuffer] = []
        while written < total {
            let count = min(chunk, total - written)
            var samples = [Int16](repeating: 0, count: count)
            for i in 0..<count {
                samples[i] = Int16(sin(Double(written + i) * 2 * .pi * 440 / rate) * 8000)
            }
            var block: CMBlockBuffer?
            CMBlockBufferCreateWithMemoryBlock(
                allocator: nil, memoryBlock: nil, blockLength: count * 2,
                blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                dataLength: count * 2, flags: kCMBlockBufferAssureMemoryNowFlag,
                blockBufferOut: &block)
            let blockBuffer = try #require(block)
            samples.withUnsafeBytes {
                _ = CMBlockBufferReplaceDataBytes(
                    with: $0.baseAddress!, blockBuffer: blockBuffer,
                    offsetIntoDestination: 0, dataLength: count * 2)
            }
            var sample: CMSampleBuffer?
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: nil, dataBuffer: blockBuffer, formatDescription: audioFormat,
                sampleCount: count,
                presentationTimeStamp: CMTime(value: CMTimeValue(written), timescale: 44_100),
                packetDescriptions: nil, sampleBufferOut: &sample)
            result.append(try #require(sample))
            written += count
        }
        return result
    }

    /// Every decoded video frame of `url`, counted, plus what the track says
    /// about itself.
    struct VideoReadback {
        var codec: FourCharCode
        /// Samples in the track, counted without decoding.
        var sampleCount: Int
        /// Frames that decoded, or nil where this machine has no decoder for
        /// the codec — AV1 on the iOS Simulator and on Macs before M3.
        var decodedFrames: Int?
        var duration: Double
        var naturalSize: CGSize
        var transform: CGAffineTransform
        var hasAudio: Bool
        var transfer: String?
        /// The `av1C` box, for an AV1 track.
        var av1Config: Data?
    }

    static func readBack(_ url: URL) async throws -> VideoReadback {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let format = try #require(try await track.load(.formatDescriptions).first)
        let extensions = CMFormatDescriptionGetExtensions(format) as? [CFString: Any] ?? [:]

        let passthrough = try AVAssetReader(asset: asset)
        let raw = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        passthrough.add(raw)
        #expect(passthrough.startReading())
        var samples = 0
        while let sample = raw.copyNextSampleBuffer() {
            samples += CMSampleBufferGetNumSamples(sample)
        }
        #expect(passthrough.status == .completed)

        let codec = CMFormatDescriptionGetMediaSubType(format)
        var decoded: Int?
        if codec != kCMVideoCodecType_AV1 || VTIsHardwareDecodeSupported(codec) {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            ])
            reader.add(output)
            #expect(reader.startReading())
            var count = 0
            while let sample = output.copyNextSampleBuffer() {
                if CMSampleBufferGetImageBuffer(sample) != nil { count += 1 }
            }
            #expect(reader.status == .completed, "decode failed: \(String(describing: reader.error))")
            decoded = count
        }

        return VideoReadback(
            codec: codec,
            sampleCount: samples,
            decodedFrames: decoded,
            duration: try await asset.load(.duration).seconds,
            naturalSize: try await track.load(.naturalSize),
            transform: try await track.load(.preferredTransform),
            hasAudio: !(try await asset.loadTracks(withMediaType: .audio)).isEmpty,
            transfer: extensions[kCMFormatDescriptionExtension_TransferFunction] as? String,
            av1Config: (extensions[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms]
                as? [String: Any])?["av1C"] as? Data)
    }
}
