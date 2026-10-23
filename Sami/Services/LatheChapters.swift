import AVFoundation
import CoreMedia
import Foundation
// `LatheCore` by name: `Chapter` and `ChapterTrack` are declared there, and
// member-import visibility needs the defining module, not only the umbrella.
import Lathe
import LatheCore

/// Chapter markers: which files can have them, reading them, and writing them.
///
/// # Who does the writing
///
/// Lathe's `ChapterWriter`. A chapter list is not a tag: it is a text track
/// tied to the picture or the sound, so changing it means building a new
/// container with every sample copied across. Lathe does that, carries the
/// subtitles and tags along, and on macOS 26 writes an `.mp4` with the M4V
/// brand when the MPEG-4 type would drop its tags. What stays here is the
/// part that is Sami's: which files the editor offers chapters for, and the
/// sentences it shows when it cannot.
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
            return .unsupported(reason: String(localized: "Chapters can't be written into .m4b files yet. Rename it to .m4a to edit its chapters."))
        case "mp3":
            return .unsupported(reason: "MP3 files store chapters differently, and Sami "
                + "can only write them into MP4, M4V, MOV and M4A files.")
        case "mkv", "webm", "avi":
            return .unsupported(reason: String(localized: "Sami can only write chapters into MP4, M4V, MOV and M4A files. Convert this one first."))
        case "jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "gif", "webp", "pdf":
            return .unsupported(reason: String(localized: "Only video and audio have chapters — there is no timeline in this file to mark."))
        default:
            return .unsupported(reason: String(localized: "Chapters can only be written into MP4, M4V, MOV and M4A files."))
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
            guard let time = try? await LatheMetadata.retryingTimeouts({
                      try await AVURLAsset(url: url).load(.duration)
                  }),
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
                return String(localized: "The chapters could not be added: \(reason).")
            case let .incomplete(written, expected, reason):
                return String(localized: "Only \(written) of \(expected) chapters could be written")
                    + (reason.map { " — \($0)" } ?? "") + "."
            case .writerFailed(let reason):
                return String(localized: "The file could not be rewritten with its chapters: \(reason)")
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
        guard fileTypes[source.pathExtension.lowercased()] != nil else {
            throw Failure.unsupported(support(for: source).reason
                ?? String(localized: "Chapters can't be written into this file."))
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        do {
            _ = try await ChapterWriter().write(chapters, into: source, writingTo: destination)
        } catch let error as ChapterError {
            throw Failure(error, source: source)
        }
    }
}

extension LatheChapters.Failure {
    /// Lathe's reason, in the words the inspector shows.
    nonisolated init(_ error: ChapterError, source: URL) {
        switch error {
        case .unsupportedContainer:
            self = .unsupported(LatheChapters.support(for: source).reason
                ?? String(localized: "Chapters can't be written into this file."))
        case .noMediaTrack:
            self = .nothingToCopy(source.lastPathComponent)
        case .refused(let reason):
            self = .refused(reason)
        case let .incomplete(written, expected, reason):
            self = .incomplete(written: written, expected: expected, reason: reason)
        default:
            self = .writerFailed(error.localizedDescription)
        }
    }
}
