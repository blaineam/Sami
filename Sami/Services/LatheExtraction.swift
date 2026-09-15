import Foundation
import AVFoundation
// The umbrella re-exports every media-processing module. It deliberately
// excludes the network-ingest module, which is what makes it safe to link in
// an App Store target.
import Lathe
// Named explicitly because Sami has an `AudioCodec` of its own, for its
// settings UI, and an unqualified reference is ambiguous between the two.
import LatheAudio

/// Taking something *out* of a video: its frames, or its sound.
///
/// # Why this is not an optimization
///
/// Everything else in Sami takes a file and gives back the same file, smaller.
/// These take a file and give back a **different kind of file** — a folder of
/// stills, or an audio track. Nothing about the size settings applies: there is
/// no "did it get smaller" to report, no original to compare against, and
/// keeping the larger output is always right because the output is the point.
///
/// Routing them through `OptimizationResult` would mean a result type where
/// half the fields are meaningless and a saved-bytes figure that is a
/// comparison between a video and a JPEG.
///
/// # What each one costs
///
/// **Frames** decode. There is no way around it — a still is a decoded frame —
/// but only the requested timestamps are decoded, not the whole file, and one
/// generator serves the run. Asking for a frame every second of a two-hour film
/// is 7,200 decodes and should be presented as the long operation it is.
///
/// **Audio** does not decode the video at all. The audio track is read and
/// re-encoded, and the picture is never touched, which is why it is fast enough
/// to feel instant on anything short.
enum LatheExtraction {

    /// What a video can be turned into.
    enum Product: Equatable, Sendable {
        /// A folder of stills.
        case frames(count: Int)
        /// One still every so many seconds.
        case framesEvery(seconds: Double)
        /// The soundtrack.
        case audio
    }

    /// Whether this file is something to extract from.
    ///
    /// Asked of the file rather than its extension: a `.mov` with no video
    /// track is an audio file wearing a video suit, and offering to take frames
    /// out of it would fail later for a reason nobody could act on.
    static func canExtract(from url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .video) else { return false }
        return !tracks.isEmpty
    }

    /// Whether this file has sound to take.
    static func hasAudio(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio) else { return false }
        return !tracks.isEmpty
    }

    /// Stills from a video, written into a folder of their own.
    ///
    /// - Returns: the files written, in order. Their names are zero-padded, so
    ///   anything that sorts a folder by name shows them in the order they
    ///   occur rather than putting frame 10 between frames 1 and 2.
    @discardableResult
    static func frames(
        from source: URL,
        into directory: URL,
        product: Product,
        format: ImageFormat = .jpeg,
        maxWidth: Int = 1920,
        quality: Double = 0.85,
        progress: ProgressHandle = .ignoring()
    ) async throws -> [URL] {
        let selection: FrameExtractor.FrameSelection
        switch product {
        case .frames(let count): selection = .count(count)
        case .framesEvery(let seconds): selection = .everySeconds(seconds)
        case .audio:
            throw LatheError.invalidConfiguration(
                reason: "that product is audio, not frames")
        }

        return try await FrameExtractor().frames(
            from: source,
            into: directory,
            selection: selection,
            format: format,
            basename: source.deletingPathExtension().lastPathComponent,
            maxWidth: maxWidth,
            quality: .quality(quality),
            progress: progress)
    }

    /// The soundtrack of a video, as an audio file.
    ///
    /// `lossySources: .allow` because the source here is *always* lossy — it is
    /// the AAC in an MP4 — and the rule that normally protects against
    /// re-encoding lossy audio would refuse every single call. The protection
    /// is right for "make this audio file smaller" and wrong for "give me the
    /// audio out of this video", which is a request that cannot be satisfied
    /// any other way.
    @discardableResult
    static func audio(
        from source: URL,
        to destination: URL,
        codec: LatheAudio.AudioCodec = .aac,
        quality: Double = 0.8,
        progress: ProgressHandle = .ignoring()
    ) async throws -> URL {
        guard await hasAudio(source) else {
            throw LatheError.invalidConfiguration(
                reason: "\(source.lastPathComponent) has no audio track")
        }

        var request = AudioTranscodeRequest(
            source: source, destination: destination, codec: codec)
        request.quality = .quality(quality)
        request.lossySources = .allow

        let result = try await AudioTranscoder().transcode(request, progress: progress)
        guard let output = result.output else {
            throw LatheError.invalidConfiguration(
                reason: "the audio could not be written")
        }
        return output
    }

    /// A sensible extension for the chosen codec, so the caller does not have
    /// to keep that mapping in step.
    ///
    /// No `default`: both codecs land in an MPEG-4 audio container today, and
    /// writing the switch exhaustively means that a codec added later is a
    /// compile error here rather than a `.m4a` file containing something that
    /// is not one.
    static func fileExtension(for codec: LatheAudio.AudioCodec) -> String {
        switch codec {
        case .aac: return "m4a"
        case .appleLossless: return "m4a"
        }
    }
}
