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

        // Each track pulls its own samples from `requestMediaDataWhenReady`.
        // Feeding both from one loop that polls `isReadyForMoreMediaData`
        // hangs now and then: the writer holds one track back until the other
        // catches up, and a loop waiting on the held-back track never gets to
        // feed the other. The same trap `FrameMediaFixtures` documents.
        let steps = Int((seconds * 10).rounded())
        let format = try silentFormat()
        // Each of these is only touched from its own track's serial queue.
        nonisolated(unsafe) let sound = audio == nil
            ? [] : try (0..<steps).map { try silence(at: $0 * 4410, format: format) }
        nonisolated(unsafe) let pool = try #require(adaptor.pixelBufferPool)
        nonisolated(unsafe) let pixels = adaptor
        nonisolated(unsafe) let picture = video
        nonisolated(unsafe) let soundInput = audio

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await feed(picture, label: "fixture.clip.video", count: steps) { step in
                    var buffer: CVPixelBuffer?
                    CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
                    guard let frame = buffer else { return }
                    CVPixelBufferLockBaseAddress(frame, [])
                    memset(CVPixelBufferGetBaseAddress(frame), Int32(step % 200 + 30),
                           CVPixelBufferGetDataSize(frame))
                    CVPixelBufferUnlockBaseAddress(frame, [])
                    pixels.append(frame, withPresentationTime: CMTime(value: CMTimeValue(step), timescale: 10))
                }
            }
            if soundInput != nil {
                group.addTask {
                    await feed(soundInput!, label: "fixture.clip.audio", count: sound.count) { step in
                        soundInput!.append(sound[step])
                    }
                }
            }
        }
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
        nonisolated(unsafe) let sound = try (0..<Int((seconds * 10).rounded()))
            .map { try silence(at: $0 * 4410, format: format) }
        nonisolated(unsafe) let track = input
        await feed(track, label: "fixture.audio", count: sound.count) { step in
            track.append(sound[step])
        }
        await writer.finishWriting()
        #expect(writer.status == .completed, "fixture failed: \(String(describing: writer.error))")
        return url
    }

    // MARK: - Pieces

    /// Appends `count` samples to `input` as fast as it will take them, then
    /// marks it finished.
    private static func feed(
        _ input: AVAssetWriterInput, label: String, count: Int,
        append: @escaping @Sendable (Int) -> Void
    ) async {
        // Only touched from the track's own serial queue.
        nonisolated(unsafe) let track = input
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let next = Position()
            track.requestMediaDataWhenReady(on: DispatchQueue(label: label)) {
                while track.isReadyForMoreMediaData, next.value < count {
                    append(next.value)
                    next.value += 1
                }
                if next.value >= count, !next.finished {
                    next.finished = true
                    track.markAsFinished()
                    done.resume()
                }
            }
        }
    }

    /// Where a feed has got to. Only touched from that feed's serial queue.
    private final class Position: @unchecked Sendable {
        var value = 0
        var finished = false
    }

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
