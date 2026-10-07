//
//  LatheExtractionTests.swift
//  SamiTests
//
//  Turning a video into something else: its frames, or its sound.
//
//  These do real work on a real file — a short clip synthesised here rather
//  than checked in, so the suite carries no fixture and still exercises the
//  decode and encode paths rather than only the arithmetic.
//

import AVFoundation
import Foundation
import Lathe
import LatheAudio
import Testing

@testable import Sami

@Suite("Lathe extraction")
struct LatheExtractionTests {

    /// A two-second clip with a tone on it.
    ///
    /// Written with AVAssetWriter rather than shipped as a fixture: a binary in
    /// the repository is a thing to keep, and everything this needs — a video
    /// track to take frames from and an audio track to take sound from — can be
    /// generated in about a second.
    private static func makeClip() async throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("extract-\(UUID().uuidString).mov")

        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 320, AVVideoHeightKey: 240,
        ])
        videoInput.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput, sourcePixelBufferAttributes: nil)

        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
        ])
        audioInput.expectsMediaDataInRealTime = false

        writer.add(videoInput)
        writer.add(audioInput)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        // 60 frames at 30fps — two seconds.
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: 320, kCVPixelBufferHeightKey: 240,
        ] as CFDictionary, &pool)
        let pixelPool = try #require(pool)

        // Silence is still an audio track, and a track existing to be
        // extracted is the whole point.
        // The whole soundtrack goes in first, as one sample, and is finished
        // before any picture: the writer interleaves its tracks, and fed video
        // first it could hold the picture back waiting for sound that this
        // loop had not yet given it — a spin that never ended, now and then.
        let sample = try #require(Self.silence(seconds: 2))
        while !audioInput.isReadyForMoreMediaData { await Task.yield() }
        audioInput.append(sample)
        audioInput.markAsFinished()

        for frame in 0..<60 {
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pixelPool, &buffer)
            let pixels = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            if let base = CVPixelBufferGetBaseAddress(pixels) {
                // A changing grey, so consecutive frames are not identical and
                // a JPEG of one is not a JPEG of any other.
                memset(base, Int32(40 + frame * 3),
                       CVPixelBufferGetBytesPerRow(pixels) * 240)
            }
            CVPixelBufferUnlockBaseAddress(pixels, [])
            while !videoInput.isReadyForMoreMediaData { await Task.yield() }
            adaptor.append(pixels, withPresentationTime:
                CMTime(value: CMTimeValue(frame), timescale: 30))
        }
        videoInput.markAsFinished()

        await writer.finishWriting()
        return url
    }

    /// A buffer of silent 16-bit PCM, as a `CMSampleBuffer`.
    ///
    /// Built by hand because there is no initializer that turns an
    /// `AVAudioPCMBuffer` into one — the conversion goes through a block buffer
    /// and a format description, and writing it out is shorter than the
    /// scaffolding needed to avoid it. Interleaved Int16 rather than the
    /// standard float format so `mBytesPerFrame` is unambiguous.
    private static func silence(seconds: Double) -> CMSampleBuffer? {
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatInt16, sampleRate: 44_100,
            channels: 1, interleaved: true) else { return nil }

        var description = format.streamDescription.pointee
        var formatDescription: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &description,
            layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
            extensions: nil, formatDescriptionOut: &formatDescription) == noErr,
            let formatDescription else { return nil }

        let frames = Int(44_100 * seconds)
        let bytes = frames * Int(description.mBytesPerFrame)

        var blockBuffer: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
            offsetToData: 0, dataLength: bytes, flags: 0,
            blockBufferOut: &blockBuffer) == noErr,
            let blockBuffer else { return nil }
        // A freshly allocated block is not zeroed, and uninitialised memory
        // encoded as audio is noise rather than silence.
        guard CMBlockBufferFillDataBytes(
            with: 0, blockBuffer: blockBuffer,
            offsetIntoDestination: 0, dataLength: bytes) == noErr else { return nil }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 44_100),
            presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreate(
            allocator: kCFAllocatorDefault, dataBuffer: blockBuffer, dataReady: true,
            makeDataReadyCallback: nil, refcon: nil,
            formatDescription: formatDescription, sampleCount: CMItemCount(frames),
            sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 0, sampleSizeArray: nil,
            sampleBufferOut: &sample) == noErr else { return nil }
        return sample
    }

    @Test("a video yields the frames that were asked for")
    func extractsFrames() async throws {
        let clip = try await Self.makeClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("frames-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }

        let files = try await LatheExtraction.frames(
            from: clip, into: directory, product: .frames(count: 4), maxWidth: 160)

        #expect(files.count == 4)
        for file in files {
            let size = try #require(
                try file.resourceValues(forKeys: [.fileSizeKey]).fileSize)
            #expect(size > 0, "\(file.lastPathComponent) is empty")
        }
    }

    /// Names have to sort the way the frames occur, because everything that
    /// shows a folder of images sorts by name.
    @Test("frame names sort into playback order")
    func framesSortCorrectly() async throws {
        let clip = try await Self.makeClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("frames-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }

        let files = try await LatheExtraction.frames(
            from: clip, into: directory, product: .frames(count: 12), maxWidth: 160)

        let names = files.map(\.lastPathComponent)
        #expect(names == names.sorted(), "written order and sorted order differ")
    }

    @Test("an interval walks the clip")
    func extractsEverySecond() async throws {
        let clip = try await Self.makeClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("frames-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }

        let files = try await LatheExtraction.frames(
            from: clip, into: directory, product: .framesEvery(seconds: 1), maxWidth: 160)
        // Two seconds, one a second, from zero.
        #expect(files.count == 2)
    }

    @Test("a video yields its soundtrack")
    func extractsAudio() async throws {
        let clip = try await Self.makeClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("sound-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: output) }

        let written = try await LatheExtraction.audio(from: clip, to: output)
        let size = try #require(
            try written.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(size > 0)

        // What came out is audio, and only audio.
        let asset = AVURLAsset(url: written)
        #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
        #expect(try await asset.loadTracks(withMediaType: .video).isEmpty)
    }

    /// Asked of the file, not its extension: offering to take frames out of
    /// something with no picture fails later for a reason nobody can act on.
    @Test("a file with no video track is not extractable")
    func rejectsAudioOnlyFiles() async throws {
        let clip = try await Self.makeClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        let audioOnly = FileManager.default.temporaryDirectory
            .appendingPathComponent("sound-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: audioOnly) }
        _ = try await LatheExtraction.audio(from: clip, to: audioOnly)

        #expect(await LatheExtraction.canExtract(from: clip))
        #expect(await !LatheExtraction.canExtract(from: audioOnly))
        #expect(await LatheExtraction.hasAudio(audioOnly))
    }
}
