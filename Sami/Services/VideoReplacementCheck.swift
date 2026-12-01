import Foundation
@preconcurrency import AVFoundation
import CoreMedia
import Lathe
import VideoToolbox

/// What has to be true before a re-encoded video may take an original's place.
///
/// "It got smaller" is no test on its own: a file also gets smaller by losing
/// an audio track, its subtitles or its last half. The encoders keep one video
/// and one audio track, so a source with more than that is refused, before the
/// encode where the loss is certain, and the finished file is compared with
/// the source before anything is replaced.
nonisolated enum VideoReplacementCheck {

    /// The parts of a video that a re-encode can lose.
    struct Inventory: Equatable, Sendable {
        var videoTracks: Int
        /// Channel count of each audio track.
        var audioChannels: [Int]
        /// Subtitle, caption and text tracks, chapter tracks not included.
        var subtitleTracks: Int
        var chapters: Int
        var isStereoscopic: Bool
        /// The longest video and audio track. Zero when there is none.
        var videoSeconds: Double
        var audioSeconds: Double
    }

    enum Loss: Equatable, Sendable {
        case videoTracks, spatialVideo, audioTracks, surroundSound, subtitles, chapters

        var name: String {
            switch self {
            case .videoTracks: return String(localized: "extra video tracks")
            case .spatialVideo: return String(localized: "3D video")
            case .audioTracks: return String(localized: "audio tracks")
            case .surroundSound: return String(localized: "surround sound")
            case .subtitles: return String(localized: "subtitles")
            case .chapters: return String(localized: "chapters")
            }
        }
    }

    enum Failure: LocalizedError, Equatable {
        case wouldDrop([Loss])
        case shorter
        case unplayable

        var errorDescription: String? {
            switch self {
            case .wouldDrop(let losses):
                let list = ListFormatter.localizedString(byJoining: losses.map(\.name))
                return String(localized: "Original kept. Compressing this video would lose: \(list).")
            case .shorter:
                return String(localized: "Original kept. The compressed video came out shorter than the original.")
            case .unplayable:
                return String(localized: "Original kept. The compressed video could not be played back.")
            }
        }
    }

    // MARK: - Reading a file

    static func inventory(of asset: AVAsset) async throws -> Inventory {
        let video = try await asset.loadTracks(withMediaType: .video)
        let audio = try await asset.loadTracks(withMediaType: .audio)

        var channels: [Int] = []
        for track in audio {
            let format = try await track.load(.formatDescriptions).first
            let count = format.flatMap {
                CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mChannelsPerFrame
            }
            channels.append(Int(count ?? 0))
        }

        // A chapter list is stored as a text track. It is counted as chapters.
        var chapterTrackIDs: Set<CMPersistentTrackID> = []
        for track in video + audio {
            let associated = (try? await track.loadAssociatedTracks(ofType: .chapterList)) ?? []
            chapterTrackIDs.formUnion(associated.map(\.trackID))
        }
        var subtitles = 0
        for type in [AVMediaType.subtitle, .text, .closedCaption] {
            let tracks = try await asset.loadTracks(withMediaType: type)
            subtitles += tracks.filter { !chapterTrackIDs.contains($0.trackID) }.count
        }

        let stereo = try await asset.loadTracks(withMediaCharacteristic: .containsStereoMultiviewVideo)

        return Inventory(
            videoTracks: video.count,
            audioChannels: channels,
            subtitleTracks: subtitles,
            chapters: await ChapterTrack.read(from: asset).count,
            isStereoscopic: !stereo.isEmpty,
            videoSeconds: try await longest(video),
            audioSeconds: try await longest(audio))
    }

    private static func longest(_ tracks: [AVAssetTrack]) async throws -> Double {
        var seconds = 0.0
        for track in tracks {
            let range = try await track.load(.timeRange)
            if range.duration.isNumeric { seconds = max(seconds, range.duration.seconds) }
        }
        return seconds
    }

    // MARK: - Comparing

    /// What `output` has less of than `source`.
    static func losses(from source: Inventory, to output: Inventory) -> [Loss] {
        var losses: [Loss] = []
        if output.videoTracks < source.videoTracks { losses.append(.videoTracks) }
        if source.isStereoscopic && !output.isStereoscopic { losses.append(.spatialVideo) }
        if output.audioChannels.count < source.audioChannels.count { losses.append(.audioTracks) }
        let kept = output.audioChannels.sorted(by: >)
        let had = source.audioChannels.sorted(by: >)
        if zip(had, kept).contains(where: { $0 > $1 }) { losses.append(.surroundSound) }
        if output.subtitleTracks < source.subtitleTracks { losses.append(.subtitles) }
        if output.chapters < source.chapters { losses.append(.chapters) }
        return losses
    }

    /// What the encoders are certain to drop, so that nobody waits through an
    /// encode whose result would be thrown away.
    static func certainLosses(of source: Inventory, codec: VideoCodec) -> [Loss] {
        var best = source
        best.videoTracks = min(source.videoTracks, 1)
        best.isStereoscopic = false
        best.audioChannels = Array(source.audioChannels.prefix(1))
        // H.264 and HEVC write stereo. AV1 can pass audio through untouched.
        if codec != .av1 { best.audioChannels = best.audioChannels.map { min($0, 2) } }
        best.subtitleTracks = 0
        best.chapters = 0
        return losses(from: source, to: best)
    }

    static func isShorter(_ output: Inventory, than source: Inventory) -> Bool {
        // Frame and packet boundaries move the end by a fraction of a second.
        func short(_ result: Double, _ original: Double) -> Bool {
            result < original - max(0.5, original * 0.005)
        }
        return short(output.videoSeconds, source.videoSeconds)
            || (!output.audioChannels.isEmpty && short(output.audioSeconds, source.audioSeconds))
    }

    // MARK: - Gates

    /// Throws when encoding `source` with `codec` is bound to lose something.
    static func requireEncodable(_ source: AVAsset, codec: VideoCodec) async throws {
        let losses = certainLosses(of: try await inventory(of: source), codec: codec)
        guard losses.isEmpty else { throw Failure.wouldDrop(losses) }
    }

    /// Throws unless `output` has everything `source` had, runs as long, and
    /// decodes.
    static func verify(_ output: URL, replaces source: AVAsset) async throws {
        let result = AVURLAsset(url: output)
        let original = try await inventory(of: source)
        let encoded: Inventory
        do {
            encoded = try await inventory(of: result)
        } catch {
            throw Failure.unplayable
        }
        guard encoded.videoTracks > 0 else { throw Failure.unplayable }
        let losses = losses(from: original, to: encoded)
        guard losses.isEmpty else { throw Failure.wouldDrop(losses) }
        guard !isShorter(encoded, than: original) else { throw Failure.shorter }
        try await requireDecodable(result, seconds: encoded.videoSeconds)
    }

    /// Decodes a frame from the start, the middle and near the end.
    private static func requireDecodable(_ asset: AVURLAsset, seconds: Double) async throws {
        guard let track = try await asset.loadTracks(withMediaType: .video).first,
              let format = try await track.load(.formatDescriptions).first
        else { throw Failure.unplayable }
        // Sami can write AV1 on devices that cannot decode it. There the
        // track and duration checks are all that can be done.
        if CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_AV1,
           !VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) {
            return
        }
        guard try await asset.load(.isPlayable) else { throw Failure.unplayable }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 320, height: 320)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
        for moment in [0, seconds / 2, max(seconds - 0.5, 0)] {
            do {
                _ = try await generator.image(at: CMTime(seconds: moment, preferredTimescale: 600))
            } catch {
                throw Failure.unplayable
            }
        }
    }
}
