//
//  MediaFixtures.swift
//  SamiTests
//
//  Short media files built at test time rather than checked in.
//

import AVFoundation
import CoreMedia
import Foundation
import Testing

enum MediaFixtures {

    static func temporaryDirectory(_ prefix: String = "fixture") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A clip of `seconds`, with a grey H.264 picture and, optionally, a
    /// silent AAC track.
    ///
    /// The audio is there on purpose: a remux with two media inputs is the
    /// case that stalls when the inputs are fed one after the other, so a
    /// fixture with only a picture would not exercise it.
    static func clip(
        named name: String = "clip.mp4",
        seconds: Double = 6,
        withAudio: Bool = true,
        in directory: URL
    ) async throws -> URL {
        let url = directory.appendingPathComponent(name)
        let fileType: AVFileType = switch url.pathExtension.lowercased() {
        case "mov": .mov
        case "m4v": .m4v
        default: .mp4
        }

        let writer = try AVAssetWriter(outputURL: url, fileType: fileType)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 160, AVVideoHeightKey: 120,
        ])
        video.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: video, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 160,
                kCVPixelBufferHeightKey as String: 120,
            ])
        writer.add(video)

        let audio = withAudio ? audioInput() : nil
        if let audio { writer.add(audio) }

        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        // Interleaved by time — a tenth of a second of picture, then a tenth
        // of sound — so neither input waits on the other.
        let steps = Int((seconds * 10).rounded())
        let format = try silentFormat()
        for step in 0..<steps {
            while !video.isReadyForMoreMediaData { await Task.yield() }
            let pool = try #require(adaptor.pixelBufferPool)
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
            let pixels = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            memset(CVPixelBufferGetBaseAddress(pixels), Int32(step % 200 + 30),
                   CVPixelBufferGetDataSize(pixels))
            CVPixelBufferUnlockBaseAddress(pixels, [])
            adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(step), timescale: 10))

            if let audio {
                while !audio.isReadyForMoreMediaData { await Task.yield() }
                audio.append(try silence(at: step * 4410, format: format))
            }
        }
        video.markAsFinished()
        audio?.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed, "fixture failed: \(String(describing: writer.error))")
        return url
    }

    /// An audio-only `.m4a` of `seconds` of silence.
    static func audio(
        named name: String = "sound.m4a", seconds: Double = 6, in directory: URL
    ) async throws -> URL {
        let url = directory.appendingPathComponent(name)
        let writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
        let input = audioInput()
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let format = try silentFormat()
        for step in 0..<Int((seconds * 10).rounded()) {
            while !input.isReadyForMoreMediaData { await Task.yield() }
            input.append(try silence(at: step * 4410, format: format))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed, "fixture failed: \(String(describing: writer.error))")
        return url
    }

    // MARK: - Pieces

    private static func audioInput() -> AVAssetWriterInput {
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
        ])
        input.expectsMediaDataInRealTime = false
        return input
    }

    private static func silentFormat() throws -> CMAudioFormatDescription {
        var description = AudioStreamBasicDescription(
            mSampleRate: 44_100, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2,
            mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &description, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil,
            formatDescriptionOut: &format)
        #expect(status == noErr)
        return try #require(format)
    }

    /// A tenth of a second of silence starting at sample `offset`.
    private static func silence(
        at offset: Int, format: CMAudioFormatDescription
    ) throws -> CMSampleBuffer {
        let frames = 4410
        let length = frames * 2
        var block: CMBlockBuffer?
        #expect(CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: length,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
            offsetToData: 0, dataLength: length,
            flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr)
        let data = try #require(block)
        CMBlockBufferFillDataBytes(
            with: 0, blockBuffer: data, offsetIntoDestination: 0, dataLength: length)

        var sample: CMSampleBuffer?
        #expect(CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: data, formatDescription: format,
            sampleCount: frames,
            presentationTimeStamp: CMTime(value: CMTimeValue(offset), timescale: 44_100),
            packetDescriptions: nil, sampleBufferOut: &sample) == noErr)
        return try #require(sample)
    }
}
