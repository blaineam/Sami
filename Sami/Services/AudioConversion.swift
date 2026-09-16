import AVFoundation
// `AudioConverterNew` and the applicable-bitrate query live here, not in
// AVFoundation. See `applicableBitrates(sampleRate:channels:)`.
import AudioToolbox
import Foundation
// The umbrella re-exports every media-processing module. It deliberately
// excludes the network-ingest module, which is what makes it safe to link in
// an App Store target.
import Lathe
// Named explicitly because this file refers to `AudioTranscodeRequest` and its
// enum cases by name, and member-import visibility needs the defining module.
import LatheAudio
import LatheMeta
// LAME, and the reason MP3 is off by default. See `Format.available`.
#if SAMI_ENABLE_MP3
import LatheMP3
#endif

/// Turning an audio file — or a video's soundtrack — into a *different audio
/// format*.
///
/// # Why this is not `LatheExtraction.audio`
///
/// Extraction answers "give me the sound out of this video", and its one
/// question is which file to take it from. Conversion answers "give me this
/// sound as an MP3", and its questions are which format, at what bitrate, and
/// what happens to the tags. They overlap in exactly one case — an AAC track
/// pulled out of an MP4 — and diverge everywhere else: conversion accepts an
/// audio file as its input, offers formats that Lathe reaches through two
/// different encoders, and has to carry metadata across a format boundary that
/// extraction never crosses.
///
/// Folding conversion into extraction would mean an `audio` product with a
/// format, a bitrate, and a tag policy hanging off it, none of which mean
/// anything for `frames`.
///
/// # The three traps in `AudioTranscodeRequest`
///
/// `AudioTranscoder` is built to *optimise* a library, and its defaults defend
/// that job. Every one of them is wrong for a conversion the user asked for by
/// name:
///
/// 1. **`lossySources` defaults to refusing.** Re-encoding a 128 kbps MP3 as
///    128 kbps AAC stacks one psychoacoustic model on another's artefacts, so
///    the transcoder declines unless the target is much smaller. That is right
///    for "make my library smaller" and absurd here — "convert this MP3 to AAC"
///    would succeed only when it happened to shrink enough.
///
/// 2. **`keepLargerOutput` defaults to `false`.** A conversion to WAV or Apple
///    Lossless is *supposed* to be bigger; that is what lossless means. Left at
///    the default the transcoder writes the file, measures it, decides it has
///    failed, and throws away exactly what was requested.
///
/// 3. **Apple Lossless accepts only `QualityTarget.lossless`.** Passing it a
///    bitrate is refused rather than ignored, so the fidelity choice has to be
///    dropped for that one codec instead of translated.
///
/// # Why every member here is `nonisolated`
///
/// This target builds with `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, so an
/// unannotated function in it runs on the main actor — including the
/// synchronous parts of one that is `async`. Every function below reads a file,
/// writes a file, or both. Doing that on the main actor freezes the interface
/// for the length of the encode, which for an album-length track is seconds.
///
/// See ``LatheMetadata`` for the longer form of the same explanation. Adding a
/// member here without `nonisolated` reintroduces the freeze.
enum AudioConversion {

    // MARK: - What can be produced

    /// An audio format Sami can write.
    ///
    /// Four cases and not five: this is what Lathe *genuinely* encodes, plus
    /// WAV, which it does not. There is no Opus, Vorbis or FLAC case, because
    /// adding one would mean a picker offering a format that fails at the point
    /// of use — `LatheAudio.AudioCodec` has two cases, `aac` and
    /// `appleLossless`, and `LatheMP3` adds the third.
    ///
    /// ``mp3`` is declared but **not offered** unless the app is built with
    /// `SAMI_ENABLE_MP3`. See ``available`` for why.
    enum Format: String, CaseIterable, Identifiable, Sendable {
        /// MPEG-1 Audio Layer III, through LAME.
        case mp3
        /// AAC in an MPEG-4 container. The default, and the right answer
        /// whenever the destination understands it.
        case aac
        /// Apple Lossless in an MPEG-4 container.
        case appleLossless
        /// Uncompressed linear PCM.
        case wav

        nonisolated var id: String { rawValue }

        /// The formats this build can actually produce.
        ///
        /// # Why MP3 is not in here by default
        ///
        /// Apple ships no MP3 encoder on any platform — only a decoder — so the
        /// only way to write one is to link LAME, and **LAME is LGPL**. Lathe
        /// quarantines it behind its own `LatheMP3` product for exactly this
        /// reason: naming that product in a manifest is how a consumer takes on
        /// the obligation, and not naming it is how a consumer proves it has
        /// not. Lathe's own `Sources/CLAME/VENDORING.md` says the App Store
        /// case is unsettled and refuses to decide it for anybody.
        ///
        /// Sami is a paid App Store app on two stores. The LGPL expects a user
        /// to be able to relink the library against their own build, and an app
        /// bundle downloaded from the App Store does not obviously let them —
        /// which is a question for a lawyer, not for this file.
        ///
        /// So the encoder call is written, tested in shape, and left switched
        /// off. Turning it on is two deliberate steps:
        ///
        /// 1. Add the `LatheMP3` product to the Sami target's package
        ///    dependencies, which is the act that links LAME.
        /// 2. Define `SAMI_ENABLE_MP3` in `SWIFT_ACTIVE_COMPILATION_CONDITIONS`.
        ///
        /// Until both happen the picker never shows MP3, so nobody can choose a
        /// format that cannot be written.
        nonisolated static var available: [Format] {
            isMP3Linked ? allCases : allCases.filter { $0 != .mp3 }
        }

        /// Whether this binary was built with LAME.
        ///
        /// A runtime value rather than a bare `#if`, because the flag is set
        /// on the APP target and the test target is compiled separately
        /// without it. A test that checked `#if SAMI_ENABLE_MP3` itself always
        /// took the "not linked" branch, whatever the app was built with — so
        /// it asserted the wrong thing once MP3 shipped, and any MP3 test
        /// gated the same way could never have run.
        nonisolated static var isMP3Linked: Bool {
            #if SAMI_ENABLE_MP3
            return true
            #else
            return false
            #endif
        }

        nonisolated var label: String {
            switch self {
            case .mp3: return "MP3"
            case .aac: return "AAC"
            case .appleLossless: return "Apple Lossless"
            case .wav: return "WAV"
            }
        }

        /// The extension, which for the MPEG-4 pair also picks the container.
        ///
        /// `.m4a` rather than `.mp4` for both: `AudioContainer` accepts either,
        /// but a `.mp4` holding only sound is a file every music application
        /// shows as a video with no picture.
        nonisolated var fileExtension: String {
            switch self {
            case .mp3: return "mp3"
            case .aac: return "m4a"
            case .appleLossless: return "m4a"
            case .wav: return "wav"
            }
        }

        /// Whether the encode throws information away.
        nonisolated var isLossy: Bool {
            switch self {
            case .mp3, .aac: return true
            case .appleLossless, .wav: return false
            }
        }

        /// Whether a ``Fidelity`` means anything for this format.
        ///
        /// It does not for the lossless pair, and the UI should stop offering
        /// the choice rather than offer one that is discarded.
        nonisolated var honoursFidelity: Bool { isLossy }

        /// Whether tags survive the trip.
        ///
        /// WAV is the odd one out and the reason this property exists. Its
        /// `LIST`/`INFO` chunk is so inconsistently honoured that Lathe does
        /// not write one at all, so a WAV conversion loses the title, the
        /// artist and the artwork. Saying so in the interface is better than a
        /// user discovering it in their music library later.
        nonisolated var preservesMetadata: Bool {
            switch self {
            case .mp3, .aac, .appleLossless: return true
            case .wav: return false
            }
        }

        /// A one-line explanation of what choosing this costs.
        nonisolated var summary: String {
            switch self {
            case .mp3:
                return "Plays on anything. Choose it for hardware that accepts "
                    + "nothing else — AAC sounds better at the same size."
            case .aac:
                return "Smaller than MP3 at the same quality, and understood by "
                    + "every Apple device."
            case .appleLossless:
                return "Every bit of the original, about half the size. Larger "
                    + "than the file you started with unless that was lossless too."
            case .wav:
                return "Uncompressed, and large. Tags are not carried — WAV has "
                    + "nowhere dependable to put them."
            }
        }
    }

    /// How many bits per second to spend, for the formats that can spend them.
    ///
    /// Named tiers rather than a free slider: the useful range for a lossy
    /// audio encoder is narrow and the endpoints are traps. Below about 96 kbps
    /// stereo music audibly falls apart, and above 320 the MP3 specification
    /// has nothing left to offer, so a 0...1 slider would spend most of its
    /// travel on values nobody should pick.
    enum Fidelity: Int, CaseIterable, Identifiable, Sendable {
        case compact = 96_000
        case standard = 128_000
        case high = 192_000
        case transparent = 256_000
        case maximum = 320_000

        nonisolated var id: Int { rawValue }

        nonisolated var bitsPerSecond: Int { rawValue }

        nonisolated var label: String {
            switch self {
            case .compact: return "96 kbps"
            case .standard: return "128 kbps"
            case .high: return "192 kbps"
            case .transparent: return "256 kbps"
            case .maximum: return "320 kbps"
            }
        }
    }

    // MARK: - Asking first

    /// Whether this file has sound in it to convert.
    ///
    /// Asked of the file rather than its extension, for the same reason
    /// ``LatheExtraction/canExtract(from:)`` is: a `.mov` with no audio track
    /// and a `.m4a` are indistinguishable by name, and offering to convert
    /// something with nothing in it fails later for a reason nobody can act on.
    nonisolated static func canConvert(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio) else { return false }
        return !tracks.isEmpty
    }

    /// Where a conversion of `source` should be written.
    ///
    /// Beside the original by default, with the format's own extension. The
    /// suffix matters: converting `song.mp3` to AAC would otherwise want to
    /// write `song.m4a`, which is fine, but converting `song.mp3` to MP3 at a
    /// different bitrate would want to write `song.mp3` — over its own input.
    /// `AudioTranscoder` and `MP3Encoder` both refuse that outright, so the
    /// name is disambiguated here instead of failing there.
    nonisolated static func destination(
        for source: URL, format: Format, in directory: URL? = nil
    ) -> URL {
        let folder = directory ?? source.deletingLastPathComponent()
        let base = source.deletingPathExtension().lastPathComponent
        let candidate = folder.appendingPathComponent(base)
            .appendingPathExtension(format.fileExtension)
        guard candidate.standardizedFileURL == source.standardizedFileURL else { return candidate }
        return folder.appendingPathComponent("\(base) (converted)")
            .appendingPathExtension(format.fileExtension)
    }

    // MARK: - Converting

    /// Converts `source` into `format`, writing to `destination`.
    ///
    /// - Parameter fidelity: ignored for the lossless formats, which have no
    ///   bitrate to set. See ``Format/honoursFidelity``.
    /// - Returns: the file written, which is `destination`.
    @discardableResult
    nonisolated static func convert(
        from source: URL,
        to destination: URL,
        format: Format,
        fidelity: Fidelity = .high,
        progress: ProgressHandle = .ignoring()
    ) async throws -> URL {
        guard source.standardizedFileURL != destination.standardizedFileURL else {
            throw LatheError.invalidInput(
                reason: "a conversion cannot overwrite the file it is reading")
        }
        guard await canConvert(source) else {
            throw LatheError.invalidInput(
                reason: "\(source.lastPathComponent) has no audio track to convert")
        }

        switch format {
        case .mp3:
            #if SAMI_ENABLE_MP3
            _ = try await MP3Encoder().encode(
                source: source, to: destination,
                quality: .averageBitrate(fidelity.bitsPerSecond),
                progress: progress)
            // LAME emits MPEG frames and nothing else — there is no tag on the
            // front of what it just wrote. The tags are copied across
            // afterwards rather than lost, which is a second pass over the file
            // and still cheaper than the encode that preceded it.
            await copyMetadata(from: source, to: destination)
            #else
            // Unreachable from the interface, which offers `Format.available`.
            // Present so that a caller reaching this case by some other route
            // is told why rather than handed a zero-byte file.
            throw LatheError.unsupportedOnThisPlatform(
                feature: "MP3 encoding is not built into this copy of Sami — "
                    + "it requires linking LAME, which is LGPL")
            #endif

        case .aac, .appleLossless:
            try await transcode(
                source: source, destination: destination, format: format,
                fidelity: fidelity, progress: progress)

        case .wav:
            try await writePCM(from: source, to: destination, progress: progress)
        }

        return destination
    }

    /// The MPEG-4 pair, through `AudioTranscoder`.
    ///
    /// Every non-default on the request is one of the three traps described on
    /// the type. None of them is a preference.
    private nonisolated static func transcode(
        source: URL,
        destination: URL,
        format: Format,
        fidelity: Fidelity,
        progress: ProgressHandle
    ) async throws {
        let codec: LatheAudio.AudioCodec = format == .appleLossless ? .appleLossless : .aac

        var request = AudioTranscodeRequest(
            source: source, destination: destination, codec: codec)
        // Apple Lossless refuses a bitrate rather than ignoring one.
        if codec == .appleLossless {
            request.quality = .lossless
        } else {
            let shape = await sourceShape(of: source)
            request.quality = .averageBitrate(acceptableBitrate(
                fidelity.bitsPerSecond,
                sampleRate: Double(shape.rate),
                channels: shape.channels))
        }
        // The user named the format. The lossy-source rule exists to stop an
        // *automatic* pass from degrading a library, not to overrule a request.
        request.lossySources = .allow
        // A lossless conversion is meant to be bigger, and the default would
        // discard it for being exactly what was asked for.
        request.keepLargerOutput = true
        // `.preserveAll` is already the default; it is named here because it is
        // load-bearing rather than incidental — it is what carries the title,
        // the artist and the artwork into the new file.
        request.metadata = .preserveAll

        let result = try await AudioTranscoder().transcode(request, progress: progress)
        guard result.output != nil else {
            // A skip is not an error to `AudioTranscoder` — it is a considered
            // refusal with a reason attached. It *is* an error here, because
            // the caller asked for a file and there is not one, so the reason
            // is surfaced instead of returning a path to nothing.
            let reason = result.outcome.skipReason.map { String(describing: $0) }
                ?? "no output was produced"
            throw LatheError.invalidConfiguration(
                reason: "the audio could not be written: \(reason)")
        }
    }

    /// Uncompressed PCM in a RIFF/WAVE container.
    ///
    /// Written here rather than through Lathe because **Lathe does not encode
    /// WAV**. `AudioContainer` has three cases — `m4a`, `mp4` and `caf` — and
    /// WAV appears in that package only in comments explaining what a WAV
    /// cannot hold. It is offered anyway because it is what every audio editor,
    /// sampler and speech tool accepts without argument, and the encoder for it
    /// is AVFoundation's, not one this app has to carry.
    ///
    /// 16-bit, and the source's own sample rate and channel count. The bit
    /// depth is fixed because 16-bit is what "a WAV" means to almost everything
    /// that opens one; the rate and channels are copied because raising either
    /// invents nothing and doubles the bytes — the same no-upsampling rule
    /// `AudioTranscoder` enforces for the formats it handles.
    private nonisolated static func writePCM(
        from source: URL, to destination: URL, progress: ProgressHandle
    ) async throws {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw LatheError.invalidInput(
                reason: "\(source.lastPathComponent) has no audio track to convert")
        }

        // Capped at stereo here rather than in `sourceShape`, because this is
        // the WAV path's own choice: uncompressed multichannel PCM is enormous,
        // and every tool that wants a WAV wants one or two channels.
        let shape = await sourceShape(of: track)
        let rate = shape.rate
        let channels = min(shape.channels, 2)

        let reader = try AVAssetReader(asset: asset)
        let readerOutput = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: channels,
        ])
        guard reader.canAdd(readerOutput) else {
            throw LatheError.decodeUnavailable(format: source.pathExtension)
        }
        reader.add(readerOutput)

        // Built beside the destination and moved into place at the end. A
        // half-written WAV that kept the destination's name would look like a
        // successful conversion to everything that checks for the file's
        // existence, which is the same reasoning `LatheMetadata.write` uses.
        let working = destination.deletingLastPathComponent()
            .appendingPathComponent(".sami-wav-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: working) }

        let writer = try AVAssetWriter(outputURL: working, fileType: .wav)
        let writerInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: channels,
        ])
        writerInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(writerInput) else {
            throw LatheError.encodeUnavailable(format: "wav")
        }
        writer.add(writerInput)

        guard writer.startWriting() else {
            throw LatheError.writeFailed(
                path: destination.lastPathComponent,
                reason: writer.error?.localizedDescription ?? "the writer would not start")
        }
        writer.startSession(atSourceTime: .zero)
        guard reader.startReading() else {
            throw LatheError.readFailed(
                path: source.lastPathComponent,
                reason: reader.error?.localizedDescription ?? "the reader would not start")
        }

        let duration = (try? await asset.load(.duration).seconds) ?? 0
        while let sample = readerOutput.copyNextSampleBuffer() {
            while !writerInput.isReadyForMoreMediaData { await Task.yield() }
            guard writerInput.append(sample) else { break }
            if duration > 0 {
                let at = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                // The return value is the cancellation signal and the only one
                // there is. Discarding it — which the compiler permits — makes
                // a long conversion impossible to stop.
                guard progress.report(
                    LatheProgress(fraction: at / duration, stage: "encode"))
                else {
                    reader.cancelReading()
                    throw LatheError.cancelled(atUnit: nil)
                }
            }
        }
        writerInput.markAsFinished()
        await writer.finishWriting()

        if reader.status == .failed {
            throw LatheError.readFailed(
                path: source.lastPathComponent,
                reason: reader.error?.localizedDescription ?? "the read failed")
        }
        guard writer.status == .completed else {
            throw LatheError.writeFailed(
                path: destination.lastPathComponent,
                reason: writer.error?.localizedDescription ?? "the write did not complete")
        }

        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: working, to: destination)
        progress.report(LatheProgress(fraction: 1, stage: "encode"))
    }

    /// The source track's sample rate and channel count, with defaults that are
    /// legal rather than merely non-zero.
    ///
    /// A track whose format description cannot be read yields 44.1 kHz stereo:
    /// an `AVAssetWriter` handed a rate or channel count of `0` fails at
    /// `startWriting` with an error that names neither.
    private nonisolated static func sourceShape(
        of track: AVAssetTrack
    ) async -> (rate: Int, channels: Int) {
        guard let descriptions = try? await track.load(.formatDescriptions),
              let description = descriptions.first,
              let basic = CMAudioFormatDescriptionGetStreamBasicDescription(description)
        else { return (44_100, 2) }

        let rate = Int(basic.pointee.mSampleRate)
        let channels = Int(basic.pointee.mChannelsPerFrame)
        return (rate > 0 ? rate : 44_100, channels > 0 ? channels : 2)
    }

    /// The same, for a file whose audio track has not been loaded yet.
    private nonisolated static func sourceShape(
        of url: URL
    ) async -> (rate: Int, channels: Int) {
        guard let track = try? await AVURLAsset(url: url)
            .loadTracks(withMediaType: .audio).first
        else { return (44_100, 2) }
        return await sourceShape(of: track)
    }

    /// The nearest bitrate the AAC encoder will actually accept for audio of
    /// this shape.
    ///
    /// # Why this is not just the number the user picked
    ///
    /// **The applicable bitrate range depends on the channel count**, and
    /// exceeding it is not rounded down — it fails the encode outright, with
    /// `AudioCodecInitialize failed` and an `AVFoundationErrorDomain -11861`
    /// that says only "Cannot Encode Media".
    ///
    /// At 44.1 kHz the system's AAC encoder accepts 64...320 kbps for stereo
    /// but only 32...256 for mono. So "convert this at 320 kbps" — a perfectly
    /// ordinary choice — cannot be honoured for a mono voice memo, and handing
    /// the request straight through means every mono file fails at the top of
    /// the fidelity menu.
    ///
    /// Note that `kAudioFormatProperty_AvailableEncodeBitRates` is **not** the
    /// property to ask: it reports the same 8...1280 kbps for one channel as
    /// for two, because it describes the format rather than an encoder
    /// configured for particular audio. `kAudioConverterApplicableEncodeBitRates`
    /// on a real converter is channel-aware, which is why this builds one.
    ///
    /// Clamping rather than refusing, because the choice was a menu of named
    /// tiers: somebody who picked "320 kbps" for a mono recording meant "the
    /// best you have", and 256 is that.
    private nonisolated static func acceptableBitrate(
        _ requested: Int, sampleRate: Double, channels: Int
    ) -> Int {
        let supported = applicableBitrates(sampleRate: sampleRate, channels: channels)
        guard !supported.isEmpty else { return requested }
        // The highest offered value that does not exceed the request, or the
        // lowest on offer when even that is above it.
        return supported.last { $0 <= requested } ?? supported[0]
    }

    /// The bitrates an AAC encoder configured for this audio will accept, in
    /// ascending order. Empty when the converter cannot be built at all, which
    /// leaves the caller to pass the request through unchanged.
    private nonisolated static func applicableBitrates(
        sampleRate: Double, channels: Int
    ) -> [Int] {
        let channelCount = UInt32(max(1, channels))
        var source = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2 * channelCount, mFramesPerPacket: 1,
            mBytesPerFrame: 2 * channelCount, mChannelsPerFrame: channelCount,
            mBitsPerChannel: 16, mReserved: 0)
        var target = AudioStreamBasicDescription()
        target.mFormatID = kAudioFormatMPEG4AAC
        target.mSampleRate = sampleRate
        target.mChannelsPerFrame = channelCount

        var converter: AudioConverterRef?
        guard AudioConverterNew(&source, &target, &converter) == noErr,
              let converter else { return [] }
        defer { AudioConverterDispose(converter) }

        var size: UInt32 = 0
        guard AudioConverterGetPropertyInfo(
            converter, kAudioConverterApplicableEncodeBitRates, &size, nil) == noErr,
            size > 0 else { return [] }

        var ranges = [AudioValueRange](
            repeating: AudioValueRange(mMinimum: 0, mMaximum: 0),
            count: Int(size) / MemoryLayout<AudioValueRange>.size)
        guard AudioConverterGetProperty(
            converter, kAudioConverterApplicableEncodeBitRates, &size, &ranges) == noErr
        else { return [] }

        // Each range is a single supported value, reported as a degenerate
        // range with the same minimum and maximum.
        return ranges.map { Int($0.mMinimum) }.filter { $0 > 0 }.sorted()
    }

    /// Carries the source's tags into a file that was written without them.
    ///
    /// Only MP3 needs this — `AudioTranscoder` preserves metadata itself, and
    /// WAV has nowhere to put any. It is deliberately best-effort: a source
    /// with no tags, or a title in a frame `ID3File` does not represent, is not
    /// a reason to fail a conversion whose audio came out perfectly. The file
    /// the user asked for exists either way.
    private nonisolated static func copyMetadata(from source: URL, to destination: URL) async {
        guard let metadata = try? await LatheMetadata.read(source) else { return }
        try? await LatheMetadata.write(metadata, to: destination)
    }
}
