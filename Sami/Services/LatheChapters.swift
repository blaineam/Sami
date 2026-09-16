import AVFoundation
import CoreMedia
import Foundation
// `LatheCore` by name: `Chapter` and `ChapterTrack` are declared there, and
// member-import visibility needs the defining module, not only the umbrella.
import Lathe
import LatheCore

/// Chapter markers: which files can have them, reading them, and writing them.
///
/// # What Lathe offers, and what it does not
///
/// Lathe has no "put these chapters in this file" call. `MediaMetadata` has no
/// chapter field, so `MetadataWriter` never writes any, and the transcoders
/// only ever carry the *source's* chapters across. What Lathe does export is
/// the part that is hard to get right: ``ChapterTrack``, whose `makeInput` and
/// `beginWriting` build the `tx3g` text track, its sample description, and the
/// `chap` track association that makes a text track a chapter list. That is
/// public API, documented for exactly this, and it is what
/// ``remux(_:to:chapters:)`` uses. The part written here is only the loop
/// around it — the samples are copied, not encoded.
///
/// # Why this is a remux and not a metadata write
///
/// A chapter list is not metadata. It is a separate text track tied to the
/// picture (or the sound) by a track reference, so changing it means writing a
/// new container with a different set of tracks. The picture and sound are
/// passed through bit for bit; only the container is rebuilt.
///
/// # Why every member here is `nonisolated`
///
/// See ``LatheMetadata``. Every function below reads or rewrites a file.
enum LatheChapters {

    // MARK: - Which files

    /// Whether a file can carry chapters, and why not when it cannot.
    nonisolated enum Support: Equatable, Sendable {
        case supported
        case unsupported(reason: String)

        var isSupported: Bool { self == .supported }

        var reason: String? {
            if case .unsupported(let reason) = self { return reason }
            return nil
        }
    }

    /// The containers a chapter track can be written into, and the writer's
    /// name for each.
    ///
    /// `.m4b` is deliberately absent even though it is the audiobook
    /// extension: AVFoundation has no file type for it, and writing one as a
    /// plain `.m4a` would change what the file claims to be.
    nonisolated static let fileTypes: [String: AVFileType] = [
        "mp4": .mp4, "m4v": .m4v, "mov": .mov, "m4a": .m4a,
    ]

    /// Decided from the name, like the rest of the editor's first look at a
    /// file, and answered in a sentence the inspector can show as it is.
    nonisolated static func support(for url: URL) -> Support {
        let ext = url.pathExtension.lowercased()
        if fileTypes[ext] != nil { return .supported }

        switch ext {
        case "m4b":
            return .unsupported(reason: "Chapters can't be written into .m4b files yet. "
                + "Rename it to .m4a to edit its chapters.")
        case "mp3":
            return .unsupported(reason: "MP3 files store chapters differently, and Sami "
                + "can only write them into MP4, M4V, MOV and M4A files.")
        case "mkv", "webm", "avi":
            return .unsupported(reason: "Sami can only write chapters into MP4, M4V, "
                + "MOV and M4A files. Convert this one first.")
        case "jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "gif", "webp", "pdf":
            return .unsupported(reason: "Only video and audio have chapters — "
                + "there is no timeline in this file to mark.")
        default:
            return .unsupported(reason: "Chapters can only be written into MP4, M4V, "
                + "MOV and M4A files.")
        }
    }

    // MARK: - Reading

    /// The chapters a file already has, in order.
    nonisolated static func read(_ url: URL) async -> [Chapter] {
        await LatheMetadata.withAccess(to: url) {
            await ChapterTrack.read(from: AVURLAsset(url: url))
                .sorted { $0.startSeconds < $1.startSeconds }
        }
    }

    /// How long the file is, in seconds, or nil when it will not say.
    nonisolated static func duration(of url: URL) async -> Double? {
        await LatheMetadata.withAccess(to: url) {
            guard let time = try? await AVURLAsset(url: url).load(.duration),
                  time.isValid, time.isNumeric
            else { return nil }
            let seconds = time.seconds
            return seconds.isFinite && seconds > 0 ? seconds : nil
        }
    }

    // MARK: - Writing

    /// Why a chapter write did not happen.
    nonisolated enum Failure: LocalizedError, Equatable {
        case unsupported(String)
        case nothingToCopy(String)
        case refused(String)
        case incomplete(written: Int, expected: Int, reason: String?)
        case writerFailed(String)

        var errorDescription: String? {
            switch self {
            case .unsupported(let reason):
                return reason
            case .nothingToCopy(let name):
                return "\(name) has no video or audio to hang chapters on."
            case .refused(let reason):
                return "The chapters could not be added: \(reason)."
            case let .incomplete(written, expected, reason):
                return "Only \(written) of \(expected) chapters could be written"
                    + (reason.map { " — \($0)" } ?? "") + "."
            case .writerFailed(let reason):
                return "The file could not be rewritten with its chapters: \(reason)"
            }
        }
    }

    /// Writes `source` to `destination` with exactly `chapters` as its chapter
    /// list — an empty list removes them — and everything else copied.
    ///
    /// `destination` must not be `source`: this builds a new file, and the
    /// caller decides how it replaces the old one. ``LatheMetadata/write(_:to:chapters:)``
    /// is the caller that does that safely inside the sandbox.
    ///
    /// What is carried: every video, audio and subtitle track, sample for
    /// sample, with its transform and language, and the file-level tags. What
    /// is not: the old chapter track (that is the point), and timed-metadata
    /// tracks, which a passthrough writer will not reliably accept.
    nonisolated static func remux(
        _ source: URL, to destination: URL, chapters: [Chapter]
    ) async throws {
        let ext = source.pathExtension.lowercased()
        guard let fileType = fileTypes[ext] else {
            throw Failure.unsupported(support(for: source).reason
                ?? "Chapters can't be written into this file.")
        }

        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration)
        let tracks = try await asset.load(.tracks)
        let copied = tracks.filter {
            [.video, .audio, .subtitle].contains($0.mediaType)
        }
        guard copied.contains(where: { $0.mediaType == .video || $0.mediaType == .audio })
        else { throw Failure.nothingToCopy(source.lastPathComponent) }

        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }

        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: destination, fileType: fileType)
        // The tags that were written a moment ago, carried across. Without
        // this a chapter edit would silently undo the title edit it was saved
        // alongside.
        writer.metadata = (try? await asset.load(.metadata)) ?? []

        var pairs: [(AVAssetReaderTrackOutput, AVAssetWriterInput)] = []
        var anchor: AVAssetWriterInput?
        for track in copied {
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { continue }

            let hint = try await track.load(.formatDescriptions).first
            let input = AVAssetWriterInput(
                mediaType: track.mediaType, outputSettings: nil, sourceFormatHint: hint)
            input.expectsMediaDataInRealTime = false
            if track.mediaType == .video {
                input.transform = try await track.load(.preferredTransform)
            }
            if let language = try? await track.load(.languageCode) {
                input.languageCode = language
            }
            if let tag = try? await track.load(.extendedLanguageTag) {
                input.extendedLanguageTag = tag
            }
            // A subtitle track that will not go in is dropped rather than
            // failing the save; the picture and sound will.
            guard writer.canAdd(input) else {
                if track.mediaType == .subtitle { continue }
                throw Failure.writerFailed(
                    "\(fileType.rawValue) will not take this file's \(track.mediaType.rawValue)")
            }
            reader.add(output)
            writer.add(input)
            pairs.append((output, input))

            // The chapter list hangs off the picture when there is one — a
            // player looks for it on the track it is showing — and off the
            // sound otherwise.
            if anchor == nil || (track.mediaType == .video && anchor?.mediaType != .video) {
                if track.mediaType != .subtitle { anchor = input }
            }
        }
        guard let anchor else { throw Failure.nothingToCopy(source.lastPathComponent) }

        let total = duration.isNumeric ? duration.seconds : nil
        let list = chapters.normalisedChapters(totalDuration: total)
        var chapterInput: AVAssetWriterInput?
        if !list.isEmpty {
            switch ChapterTrack.makeInput(for: list, writer: writer, associatedWith: anchor) {
            case .attached(let input): chapterInput = input
            case .refused(let reason): throw Failure.refused(reason)
            }
        }

        guard reader.startReading() else {
            throw Failure.writerFailed(reader.error?.localizedDescription ?? "the file could not be read")
        }
        guard writer.startWriting() else {
            throw Failure.writerFailed(writer.error?.localizedDescription ?? "the writer would not start")
        }
        writer.startSession(atSourceTime: .zero)

        // Started, not awaited: a writer drives its inputs together, and
        // waiting for the chapter samples before feeding the media waits
        // forever. See `ChapterTrack.beginWriting`.
        let chapterWrite = chapterInput.map { ChapterTrack.beginWriting(list, to: $0) }

        let boxes = pairs.map { PumpBox(output: $0.0, input: $0.1) }
        let pumped = await withTaskGroup(of: Bool.self) { group in
            for (index, box) in boxes.enumerated() {
                group.addTask { await pump(box, label: "sami.chapters.\(index)") }
            }
            var all = true
            for await ok in group { all = all && ok }
            return all
        }

        let outcome = await chapterWrite?.value
        guard pumped, reader.status != .failed else {
            writer.cancelWriting()
            throw Failure.writerFailed(
                reader.error?.localizedDescription
                    ?? writer.error?.localizedDescription
                    ?? "a sample could not be copied")
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw Failure.writerFailed(writer.error?.localizedDescription ?? "the file did not finish")
        }

        let written = outcome?.written ?? 0
        guard written == list.count else {
            throw Failure.incomplete(written: written, expected: list.count, reason: outcome?.failure)
        }
    }

    // MARK: - Pumping

    /// One reader output and the input it feeds, carried onto the queue that
    /// `requestMediaDataWhenReady` runs its block on — which is the crossing
    /// that API exists for.
    nonisolated private final class PumpBox: @unchecked Sendable {
        let output: AVAssetReaderTrackOutput
        let input: AVAssetWriterInput
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Bool, Never>?

        init(output: AVAssetReaderTrackOutput, input: AVAssetWriterInput) {
            self.output = output
            self.input = input
        }

        func arm(_ continuation: CheckedContinuation<Bool, Never>) {
            lock.lock(); self.continuation = continuation; lock.unlock()
        }

        /// The block is re-entered, and resuming twice is a crash.
        func finish(_ ok: Bool) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(returning: ok)
        }
    }

    /// Copies one track, driven by the writer rather than polled.
    ///
    /// Polling `isReadyForMoreMediaData` one track at a time stalls: the
    /// writer interleaves, and will not take more video until it has had some
    /// audio. One `requestMediaDataWhenReady` per input, all running at once,
    /// is the arrangement that finishes.
    private nonisolated static func pump(_ box: PumpBox, label: String) async -> Bool {
        await withCheckedContinuation { continuation in
            box.arm(continuation)
            let queue = DispatchQueue(label: label)
            box.input.requestMediaDataWhenReady(on: queue) {
                while box.input.isReadyForMoreMediaData {
                    guard let sample = box.output.copyNextSampleBuffer() else {
                        box.input.markAsFinished()
                        box.finish(true)
                        return
                    }
                    guard box.input.append(sample) else {
                        box.input.markAsFinished()
                        box.finish(false)
                        return
                    }
                }
            }
        }
    }
}
