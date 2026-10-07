//
//  AudioConversionTests.swift
//  SamiTests
//
//  Turning audio into a different kind of audio.
//
//  Every test here reads the file that was produced and asks the decoder what
//  it is, rather than trusting that a call which did not throw wrote what it
//  was asked for. The three traps these exist to hold down — a refused
//  lossy-to-lossy re-encode, a discarded larger-but-correct lossless output,
//  and a bitrate handed to a codec that has no bitrate — all fail in exactly
//  that way: silently, with a plausible-looking return value.
//

import AVFoundation
import Foundation
import MachO
import Lathe
import LatheAudio
import Testing

@testable import Sami

@Suite("Audio conversion")
struct AudioConversionTests {

    // MARK: - Fixtures

    /// A two-second mono clip with a silent track on it.
    ///
    /// Synthesised rather than checked in, for the reason the extraction suite
    /// gives: a binary in the repository is a thing to keep, and everything
    /// needed here can be generated in about a second. Mono on purpose — one of
    /// the tests below is that a conversion does not inflate it to stereo.
    private static func makeClip() async throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("convert-\(UUID().uuidString).mov")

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

        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: 320, kCVPixelBufferHeightKey: 240,
        ] as CFDictionary, &pool)
        let pixelPool = try #require(pool)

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

    /// A buffer of silent 16-bit mono PCM, as a `CMSampleBuffer`.
    ///
    /// Built by hand for the reason the extraction suite gives: there is no
    /// initializer that turns an `AVAudioPCMBuffer` into one.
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

    /// An audio-only AAC file, which is what most of these convert *from*.
    private static func makeAudioSource() async throws -> URL {
        let clip = try await makeClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        let m4a = FileManager.default.temporaryDirectory
            .appendingPathComponent("source-\(UUID().uuidString).m4a")
        return try await LatheExtraction.audio(from: clip, to: m4a)
    }

    // MARK: - Reading the result back

    /// What the encoder actually wrote, asked of the file.
    private static func streamDescription(
        of url: URL
    ) async throws -> AudioStreamBasicDescription {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let track = try #require(tracks.first, "no audio track in \(url.lastPathComponent)")
        let descriptions = try await track.load(.formatDescriptions)
        let description = try #require(descriptions.first)
        let basic = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(description))
        return basic.pointee
    }

    private static func byteCount(of url: URL) throws -> Int {
        try #require(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
    }

    private static func temporary(_ ext: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("out-\(UUID().uuidString).\(ext)")
    }

    // MARK: - The formats

    @Test("a video's soundtrack becomes an AAC file and nothing else")
    func convertsToAAC() async throws {
        let clip = try await Self.makeClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        let out = Self.temporary("m4a")
        defer { try? FileManager.default.removeItem(at: out) }

        try await AudioConversion.convert(from: clip, to: out, format: .aac)

        let description = try await Self.streamDescription(of: out)
        #expect(description.mFormatID == kAudioFormatMPEG4AAC)

        // The picture is not carried along: this is an audio file now.
        let asset = AVURLAsset(url: out)
        #expect(try await asset.loadTracks(withMediaType: .video).isEmpty)

        let duration = try await asset.load(.duration).seconds
        #expect(abs(duration - 2) < 0.3, "expected about two seconds, got \(duration)")
    }

    @Test("an Apple Lossless conversion really is Apple Lossless")
    func convertsToAppleLossless() async throws {
        let source = try await Self.makeAudioSource()
        defer { try? FileManager.default.removeItem(at: source) }
        let out = Self.temporary("m4a")
        defer { try? FileManager.default.removeItem(at: out) }

        try await AudioConversion.convert(from: source, to: out, format: .appleLossless)

        let description = try await Self.streamDescription(of: out)
        #expect(description.mFormatID == kAudioFormatAppleLossless)
    }

    /// The encoder call, end to end, through the framework the app ships.
    ///
    /// MP3 was written and switched off for a long time, so nothing had ever
    /// encoded one from inside Sami. This goes through the real
    /// `lame.framework` embedded in the app bundle — the same dynamic library
    /// a user could replace — and reads the result back as MP3.
    @Test("an MP3 conversion really is MP3", .enabled(if: AudioConversion.Format.isMP3Linked))
    func convertsToMP3() async throws {
        let source = try await Self.makeAudioSource()
        defer { try? FileManager.default.removeItem(at: source) }
        let out = Self.temporary("mp3")
        defer { try? FileManager.default.removeItem(at: out) }

        try await AudioConversion.convert(from: source, to: out, format: .mp3)

        let description = try await Self.streamDescription(of: out)
        #expect(description.mFormatID == kAudioFormatMPEGLayer3)

        // An MPEG audio stream opens with either an ID3 tag or a frame sync.
        let head = try FileHandle(forReadingFrom: out).read(upToCount: 3) ?? Data()
        let isID3 = head.starts(with: Array("ID3".utf8))
        let isSync = head.count >= 2 && head[head.startIndex] == 0xFF
            && (head[head.startIndex + 1] & 0xE0) == 0xE0
        #expect(isID3 || isSync, "the output does not start like an MP3")
    }

    /// The LGPL arrangement, checked in the running app rather than asserted
    /// in a document: LAME has to come from its own dynamic library, loaded
    /// from the bundle, so that it can be replaced.
    @Test("LAME is loaded from its own framework, not built into the app",
          .enabled(if: AudioConversion.Format.isMP3Linked))
    func lameIsASeparateLibrary() throws {
        let loaded = (0..<_dyld_image_count()).compactMap { index -> String? in
            guard let name = _dyld_get_image_name(index) else { return nil }
            return String(cString: name)
        }
        let lame = loaded.first { $0.contains("lame.framework") }
        #expect(lame != nil, "lame.framework is not loaded as its own image")

        // Where it was loaded from says nothing: a Debug run in the simulator
        // loads frameworks from the build folder. What ships is what is in the
        // bundle.
        let embedded = Bundle.main.privateFrameworksURL?
            .appendingPathComponent("lame.framework")
        #expect(embedded.map { FileManager.default.fileExists(atPath: $0.path) } == true,
                "lame.framework is not embedded in \(Bundle.main.bundleURL.lastPathComponent)")
    }

    @Test("a WAV conversion produces linear PCM at the source's own rate")
    func convertsToWAV() async throws {
        let source = try await Self.makeAudioSource()
        defer { try? FileManager.default.removeItem(at: source) }
        let out = Self.temporary("wav")
        defer { try? FileManager.default.removeItem(at: out) }

        try await AudioConversion.convert(from: source, to: out, format: .wav)

        let description = try await Self.streamDescription(of: out)
        #expect(description.mFormatID == kAudioFormatLinearPCM)
        #expect(description.mSampleRate == 44_100)

        let duration = try await AVURLAsset(url: out).load(.duration).seconds
        #expect(abs(duration - 2) < 0.3, "expected about two seconds, got \(duration)")
    }

    /// The no-upsampling rule, which `AudioTranscoder` enforces for the formats
    /// it handles and the WAV path has to enforce for itself.
    @Test("a mono source is not inflated to stereo")
    func keepsChannelCount() async throws {
        let source = try await Self.makeAudioSource()
        defer { try? FileManager.default.removeItem(at: source) }
        let out = Self.temporary("wav")
        defer { try? FileManager.default.removeItem(at: out) }

        try await AudioConversion.convert(from: source, to: out, format: .wav)

        let description = try await Self.streamDescription(of: out)
        #expect(description.mChannelsPerFrame == 1,
                "a mono source came back with \(description.mChannelsPerFrame) channels")
    }

    // MARK: - The traps

    /// `AudioTranscodeRequest.keepLargerOutput` defaults to `false`, which for
    /// an optimiser is right and for a conversion throws away the answer. A
    /// lossless conversion of a lossy file is *supposed* to be bigger.
    @Test("a lossless conversion is kept even though it is larger")
    func keepsLargerLosslessOutput() async throws {
        let source = try await Self.makeAudioSource()
        defer { try? FileManager.default.removeItem(at: source) }
        let out = Self.temporary("wav")
        defer { try? FileManager.default.removeItem(at: out) }

        try await AudioConversion.convert(from: source, to: out, format: .wav)

        let before = try Self.byteCount(of: source)
        let after = try Self.byteCount(of: out)
        #expect(after > before,
                "uncompressed PCM (\(after)) should exceed the AAC it came from (\(before))")
    }

    /// `LossySourceRule` refuses a lossy-to-lossy re-encode unless the target is
    /// much smaller. That protects a library from an automatic pass; it must not
    /// overrule a conversion the user asked for by name.
    @Test("converting a lossy file to the same lossy codec is allowed")
    func allowsLossyToLossy() async throws {
        let source = try await Self.makeAudioSource()
        defer { try? FileManager.default.removeItem(at: source) }
        let out = Self.temporary("m4a")
        defer { try? FileManager.default.removeItem(at: out) }

        // Same codec, and a *higher* bitrate than the 64 kbps source — the case
        // the default rule refuses outright.
        try await AudioConversion.convert(
            from: source, to: out, format: .aac, fidelity: .maximum)

        #expect(FileManager.default.fileExists(atPath: out.path))
        let description = try await Self.streamDescription(of: out)
        #expect(description.mFormatID == kAudioFormatMPEG4AAC)
    }

    /// Apple Lossless refuses a bitrate rather than ignoring one, so the
    /// fidelity choice has to be dropped for it instead of translated.
    @Test("a fidelity choice does not derail a lossless conversion")
    func fidelityIsIgnoredForLossless() async throws {
        let source = try await Self.makeAudioSource()
        defer { try? FileManager.default.removeItem(at: source) }
        let out = Self.temporary("m4a")
        defer { try? FileManager.default.removeItem(at: out) }

        try await AudioConversion.convert(
            from: source, to: out, format: .appleLossless, fidelity: .compact)

        let description = try await Self.streamDescription(of: out)
        #expect(description.mFormatID == kAudioFormatAppleLossless)
    }

    // MARK: - Refusals

    @Test("a conversion will not overwrite the file it is reading")
    func refusesToOverwriteSource() async throws {
        let source = try await Self.makeAudioSource()
        defer { try? FileManager.default.removeItem(at: source) }

        await #expect(throws: (any Error).self) {
            try await AudioConversion.convert(from: source, to: source, format: .aac)
        }
    }

    @Test("a file with no audio track is not convertible")
    func refusesFilesWithoutAudio() async throws {
        let notMedia = Self.temporary("m4a")
        defer { try? FileManager.default.removeItem(at: notMedia) }
        try Data("this is not a media file".utf8).write(to: notMedia)

        #expect(await !AudioConversion.canConvert(notMedia))

        let out = Self.temporary("wav")
        defer { try? FileManager.default.removeItem(at: out) }
        await #expect(throws: (any Error).self) {
            try await AudioConversion.convert(from: notMedia, to: out, format: .wav)
        }
    }

    // MARK: - Naming

    /// Converting `song.m4a` to AAC would otherwise want to write `song.m4a`,
    /// over its own input — which both encoders refuse outright.
    @Test("the destination name steps aside when it would collide with the source")
    func destinationAvoidsTheSource() async throws {
        let source = URL(fileURLWithPath: "/tmp/song.m4a")

        let collides = AudioConversion.destination(for: source, format: .aac)
        #expect(collides.lastPathComponent != "song.m4a")
        #expect(collides.pathExtension == "m4a")

        // A format that changes the extension needs no disambiguation.
        let distinct = AudioConversion.destination(for: source, format: .wav)
        #expect(distinct.lastPathComponent == "song.wav")
    }

    // MARK: - Metadata

    @Test("tags survive a conversion into a format that can carry them")
    func preservesMetadata() async throws {
        let source = try await Self.makeAudioSource()
        defer { try? FileManager.default.removeItem(at: source) }

        var tags = MediaMetadata()
        tags.title = "A Converted Recording"
        try await LatheMetadata.write(tags, to: source)

        let out = Self.temporary("m4a")
        defer { try? FileManager.default.removeItem(at: out) }
        try await AudioConversion.convert(from: source, to: out, format: .appleLossless)

        let read = try await LatheMetadata.read(out)
        #expect(read.title == "A Converted Recording")
    }

    /// WAV is the one format that cannot carry tags, and the interface promises
    /// as much so that nobody discovers it in their music library later.
    @Test("the formats declare honestly whether they carry tags")
    func declaresMetadataSupport() {
        #expect(AudioConversion.Format.aac.preservesMetadata)
        #expect(AudioConversion.Format.appleLossless.preservesMetadata)
        #expect(!AudioConversion.Format.wav.preservesMetadata)
    }

    // MARK: - What this build can do

    /// MP3 needs LAME, which is LGPL, and Sami ships on two App Stores. The
    /// encoder call is written and switched off; what must never happen is the
    /// picker offering a format this binary cannot write.
    @Test("MP3 is offered only when the app was built to link LAME")
    func mp3MatchesWhatIsLinked() {
        // Asked of the app, not of this target's own compile flags — see
        // `isMP3Linked` for why those disagree.
        #expect(
            AudioConversion.Format.available.contains(.mp3)
                == AudioConversion.Format.isMP3Linked,
            "the picker's MP3 option does not match whether LAME is linked")

        // Whatever the build, everything offered must be writable.
        #expect(AudioConversion.Format.available.contains(.aac))
        #expect(AudioConversion.Format.available.contains(.wav))
        #expect(AudioConversion.Format.available.contains(.appleLossless))
    }

    /// The bug this was written for: the AAC encoder's applicable bitrate range
    /// narrows with the channel count — 64...320 kbps for stereo, but only
    /// 32...256 for mono — and exceeding it does not round down. It fails the
    /// encode outright with "Cannot Encode Media", so picking the top of the
    /// fidelity menu for a mono voice memo used to produce no file at all.
    @Test("a bitrate above what mono AAC accepts is clamped rather than failing")
    func clampsBitrateToWhatTheEncoderAccepts() async throws {
        let source = try await Self.makeAudioSource()
        defer { try? FileManager.default.removeItem(at: source) }
        let out = Self.temporary("m4a")
        defer { try? FileManager.default.removeItem(at: out) }

        // 320 kbps, which mono AAC cannot do at any sample rate.
        try await AudioConversion.convert(
            from: source, to: out, format: .aac, fidelity: .maximum)

        // It exists, it decodes, and it is mono AAC.
        let description = try await Self.streamDescription(of: out)
        #expect(description.mFormatID == kAudioFormatMPEG4AAC)
        #expect(description.mChannelsPerFrame == 1)

        // And it landed inside the range the encoder actually offers.
        let track = try #require(
            try await AVURLAsset(url: out).loadTracks(withMediaType: .audio).first)
        let rate = try await track.load(.estimatedDataRate)
        #expect(rate <= 256_000 * 1.1,
                "mono AAC came back at \(rate) bps, above the 256 kbps ceiling")
    }

    @Test("only the lossy formats take a bitrate")
    func fidelityAppliesOnlyToLossyFormats() {
        #expect(AudioConversion.Format.aac.honoursFidelity)
        #expect(AudioConversion.Format.mp3.honoursFidelity)
        #expect(!AudioConversion.Format.appleLossless.honoursFidelity)
        #expect(!AudioConversion.Format.wav.honoursFidelity)
    }
}
