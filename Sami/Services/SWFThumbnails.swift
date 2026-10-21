import CoreGraphics
import Foundation
import Lathe
import LatheCore
import LatheImage
import LatheSWF
import LatheSWFRender
import UniformTypeIdentifiers

/// Still thumbnails of Flash movies, cut by Ruffle through Lathe's
/// `SWFThumbnailer`.
///
/// Where ``SWFConversion/capture(_:settings:into:progress:)`` records a movie
/// as an animation, this takes one picture per movie, which is what a library
/// of old games wants for its icons. Playing a movie to reach the picture
/// takes real time, so ``ThumbnailSettings/position`` is also the price of
/// each thumbnail.
extension SWFConversion {

    /// The formats offered, in the order they are offered. WebP leads: it is
    /// small, keeps transparency, and opens nearly everywhere. Only those
    /// this device can write are shown.
    nonisolated static var thumbnailFormats: [ImageFormat] {
        [.webp, .avif, .jpeg, .png, .heic].filter { EncodeSupport.shared.canEncode($0) }
    }

    nonisolated enum ThumbnailPosition: Hashable, Sendable, CaseIterable, Identifiable {
        case start, oneSecond, threeSeconds, tenSeconds

        nonisolated var id: Self { self }

        nonisolated var label: String {
            switch self {
            case .start: String(localized: "First frame")
            case .oneSecond: String(localized: "After 1 second")
            case .threeSeconds: String(localized: "After 3 seconds")
            case .tenSeconds: String(localized: "After 10 seconds")
            }
        }

        nonisolated var seconds: Double {
            switch self {
            case .start: 0
            case .oneSecond: 1
            case .threeSeconds: 3
            case .tenSeconds: 10
            }
        }
    }

    nonisolated struct ThumbnailSettings: Equatable, Sendable {
        var format: ImageFormat = .webp
        /// Nil keeps the movie's own stage size.
        var longestSide: Int? = 640
        var position: ThumbnailPosition = .oneSecond
        /// Quality for the lossy formats, 0.5…1.
        var quality: Double = 0.85
        var transparentBackground = true
        /// Keep looking, past the chosen position, for a frame that is not
        /// mostly one colour: a title card rather than an empty stage.
        var skipPlainFrames = false
        /// How long past the position to keep looking.
        var searchSeconds: Double = 10

        nonisolated var options: SWFThumbnailOptions {
            SWFThumbnailOptions(
                format: format,
                quality: .quality(quality),
                longestSide: longestSide,
                position: position == .start ? .start : .seconds(position.seconds),
                background: transparentBackground ? .transparent : .white,
                // 5% of the picture differing from its main colour is a title
                // card or a character; an empty stage is under 1%.
                minimumDetail: skipPlainFrames ? 0.05 : 0,
                searchSeconds: searchSeconds)
        }
    }

    /// The most seconds a batch of `count` movies will spend playing, before
    /// encoding. A search for a detailed frame is the worst case; it stops
    /// being paid for only by a movie that is cut short.
    nonisolated static func thumbnailSeconds(count: Int, settings: ThumbnailSettings) -> Double {
        // A little over the position for the player to start, per movie.
        Double(count) * (settings.position.seconds + 1
                         + (settings.skipPlainFrames ? settings.searchSeconds : 0))
    }

    /// Cuts one thumbnail per movie into `directory`.
    ///
    /// A movie that cannot be played fails by itself, in words; the others
    /// still run.
    @MainActor
    static func thumbnails(
        of movies: [URL], settings: ThumbnailSettings, into directory: URL,
        progress: @escaping (SWFThumbnailProgress) -> Void
    ) async throws -> [SWFThumbnailOutcome] {
        try await SWFThumbnailer().thumbnails(
            of: movies, into: directory, options: settings.options, progress: progress)
    }
}

extension SWFConversion {

    /// The Flash movies among dropped items, copied out of the drop.
    ///
    /// Matched by extension on the file the provider hands over, since a
    /// dropped `.swf` reaches a view as whichever type the sender gave it.
    /// Copied before the callback returns: an in-place URL is only promised
    /// for its duration. Items that are not movies are left out.
    nonisolated static func movies(in providers: [NSItemProvider]) async -> [URL] {
        await withTaskGroup(of: URL?.self) { group in
            for provider in providers {
                group.addTask {
                    await withCheckedContinuation { continuation in
                        _ = provider.loadInPlaceFileRepresentation(
                            forTypeIdentifier: UTType.item.identifier
                        ) { url, _, _ in
                            guard let url, isMovie(url) else {
                                continuation.resume(returning: nil)
                                return
                            }
                            let copy = FileManager.default.temporaryDirectory
                                .appendingPathComponent("sami-flash-drop-\(UUID().uuidString)")
                                .appendingPathComponent(url.lastPathComponent)
                            do {
                                try FileManager.default.createDirectory(
                                    at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                                try FileManager.default.copyItem(at: url, to: copy)
                                continuation.resume(returning: copy)
                            } catch {
                                continuation.resume(returning: nil)
                            }
                        }
                    }
                }
            }
            var urls: [URL] = []
            for await url in group { if let url { urls.append(url) } }
            return urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }
    }
}
