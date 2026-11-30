import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import Photos
import UniformTypeIdentifiers

/// Live Photos, in and out.
///
/// A Live Photo is not a file. It is **two** files — a still and a short video —
/// that the system treats as one thing because they carry the same identifier
/// in two places nobody would guess:
///
/// * the still has a `kCGImagePropertyMakerAppleDictionary` entry under the key
///   `"17"`, whose value is a UUID string;
/// * the video has a top-level `com.apple.quicktime.content.identifier`
///   metadata item holding *the same string*, **and** a metadata track carrying
///   a `com.apple.quicktime.still-image-time` sample.
///
/// # The trap, which is the whole reason this file is careful
///
/// **Getting the identifier wrong fails silently.** A still and a video with
/// mismatched identifiers — or with no still-image-time track — are accepted by
/// `PHAssetCreationRequest` without complaint, saved to the library without
/// complaint, and appear in Photos as an ordinary photo next to an ordinary
/// video. There is no error anywhere. The only way to know is to ask
/// `PHLivePhoto` to load the pair and see whether it hands back a live photo or
/// `nil`, which is exactly what ``isValidPair(_:)`` does and what the tests
/// assert on. Do not "verify" a pair by checking that the save succeeded.
///
/// # Why the still-image-time key is a string literal
///
/// AVFoundation exports `AVMetadataIdentifier.quickTimeMetadataContentIdentifier`
/// for the first half of the pairing, so that one is written with the typed
/// constant. It exports **nothing** for still-image-time: there is no
/// identifier, no key, and no data-type constant for it in any SDK header. The
/// literals below are therefore load-bearing, and a typo in one of them
/// produces a file that looks correct and does not animate.
///
/// # Why every member here is `nonisolated`
///
/// This target builds with `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`. Every
/// function below reads or writes files, some of them large. See
/// ``LatheMetadata`` for the longer form of the same explanation.
enum LivePhotoService {

    // MARK: - The pair

    /// A still and its video, sharing an identifier.
    nonisolated struct Pair: Sendable, Equatable {
        var still: URL
        var video: URL
        /// The UUID written into both halves.
        var identifier: String
    }

    /// The key the Apple maker-note dictionary uses for the identifier.
    ///
    /// A string, and `"17"`, because the maker-note dictionary is a numbered
    /// vendor blob rather than a named one. It is not documented by Apple; it
    /// is simply what the format does.
    private nonisolated static let makerAppleIdentifierKey = "17"

    /// The metadata key naming the frame that the still corresponds to.
    ///
    /// No SDK constant exists for this. See the note on the type.
    private nonisolated static let stillImageTimeKey = "com.apple.quicktime.still-image-time"

    // MARK: - Reading what a file claims

    /// The identifier written into a still, if it has one.
    nonisolated static func contentIdentifier(ofStill url: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any],
              let maker = properties[kCGImagePropertyMakerAppleDictionary] as? [String: Any]
        else { return nil }
        return maker[makerAppleIdentifierKey] as? String
    }

    /// The identifier written into a video, if it has one.
    nonisolated static func contentIdentifier(ofVideo url: URL) async -> String? {
        guard let items = try? await AVURLAsset(url: url).load(.metadata) else { return nil }
        let match = AVMetadataItem.metadataItems(
            from: items, filteredByIdentifier: .quickTimeMetadataContentIdentifier)
        return try? await match.first?.load(.stringValue) ?? nil
    }

    /// Whether the video carries the still-image-time track.
    ///
    /// The identifier alone is not enough: a video with a matching identifier
    /// and no such track is still not half of a Live Photo.
    nonisolated static func hasStillImageTimeTrack(_ url: URL) async -> Bool {
        guard let tracks = try? await AVURLAsset(url: url)
            .loadTracks(withMediaType: .metadata) else { return false }
        for track in tracks {
            guard let descriptions = try? await track.load(.formatDescriptions) else { continue }
            for description in descriptions {
                let identifiers = CMMetadataFormatDescriptionGetIdentifiers(description)
                    as? [String] ?? []
                if identifiers.contains(where: { $0.contains("still-image-time") }) {
                    return true
                }
            }
        }
        return false
    }

    /// When the still was taken, as a time in the video, if the video says.
    ///
    /// The first sample of the still-image-time track. Read so a video that
    /// is re-encoded can be marked at the same moment again.
    @concurrent
    nonisolated static func stillImageTime(of url: URL) async -> CMTime? {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .metadata) else { return nil }
        for track in tracks {
            guard let descriptions = try? await track.load(.formatDescriptions) else { continue }
            let marksStill = descriptions.contains { description in
                (CMMetadataFormatDescriptionGetIdentifiers(description) as? [String] ?? [])
                    .contains { $0.contains("still-image-time") }
            }
            guard marksStill, let reader = try? AVAssetReader(asset: asset) else { continue }
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            guard reader.canAdd(output) else { continue }
            reader.add(output)
            guard reader.startReading() else { continue }
            defer { reader.cancelReading() }
            if let sample = output.copyNextSampleBuffer() {
                let time = CMSampleBufferGetPresentationTimeStamp(sample)
                if time.isValid { return time }
            }
        }
        return nil
    }

    /// Whether these two files really are a Live Photo, asked of the system.
    ///
    /// The only honest check there is. `PHLivePhoto` reads both files, compares
    /// the identifiers itself, and returns `nil` when they do not match — which
    /// is the failure that nothing else reports. Everything that builds a pair
    /// in this file is tested through here rather than by inspecting the
    /// metadata it just wrote, because inspecting your own output only proves
    /// you wrote what you meant to write.
    nonisolated static func isValidPair(_ pair: Pair) async -> Bool {
        await withCheckedContinuation { continuation in
            var resumed = false
            PHLivePhoto.request(
                withResourceFileURLs: [pair.still, pair.video],
                placeholderImage: nil, targetSize: .zero, contentMode: .aspectFit
            ) { livePhoto, info in
                // The handler is called more than once — a degraded result
                // first, then the final one — and resuming a continuation twice
                // is a crash rather than a warning.
                let isDegraded = (info[PHLivePhotoInfoIsDegradedKey] as? NSNumber)?.boolValue
                    ?? false
                guard !isDegraded, !resumed else { return }
                resumed = true
                continuation.resume(returning: livePhoto != nil)
            }
        }
    }

    // MARK: - Still + video → Live Photo

    /// Writes a still and a video as a genuine Live Photo pair.
    ///
    /// Neither input is modified: both are rewritten into `directory` with the
    /// identifier added, because the identifier has to be *inside* the files
    /// for the library to pair them.
    ///
    /// - Parameter identifier: shared by both halves. Defaults to a fresh UUID,
    ///   which is what it should be — reusing one across two different Live
    ///   Photos is how a library ends up pairing the wrong still with the wrong
    ///   video.
    @discardableResult
    @concurrent
    nonisolated static func makePair(
        still: URL,
        video: URL,
        into directory: URL,
        identifier: String = UUID().uuidString,
        stillImageTime: CMTime = .zero
    ) async throws -> Pair {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)

        // The still keeps its own format — `writeStill(copying:)` copies the
        // encoded image rather than converting it — so it keeps its own
        // extension too. A JPEG named `.heic` is a file that lies about itself.
        let stillOut = directory.appendingPathComponent(identifier)
            .appendingPathExtension(stillExtension(of: still))
        let videoOut = directory.appendingPathComponent("\(identifier).mov")

        try writeStill(copying: still, to: stillOut, identifier: identifier)
        try await writeVideo(
            copying: video, to: videoOut, identifier: identifier, stillImageTime: stillImageTime)

        return Pair(still: stillOut, video: videoOut, identifier: identifier)
    }

    /// The extension for a still's actual encoded type, HEIC when unknown.
    nonisolated static func stillExtension(of url: URL) -> String {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source),
              let ext = UTType(type as String)?.preferredFilenameExtension
        else { return "heic" }
        return ext
    }

    // MARK: - Animated image → Live Photo

    /// Turns an animated GIF, APNG, animated WebP or HEICS into a Live Photo.
    ///
    /// - Parameter stillFrameIndex: which frame becomes the still. Frame zero by
    ///   default, which is the sensible guess and often the wrong one — the
    ///   first frame of an animation is frequently a fade-in or a blank plate,
    ///   so the caller can choose.
    /// - Parameter longestEdge: caps the frames' longer side. See
    ///   ``AnimatedImage/defaultLongestEdge`` for why there is a cap at all.
    ///
    /// The video is built at the animation's *own* timing rather than a fixed
    /// frame rate: an animated image stores a delay per frame and they are
    /// routinely unequal, so resampling to 30fps changes how it plays.
    ///
    /// `@concurrent` because it decodes every frame: under approachable
    /// concurrency a plain `nonisolated async` function runs on its caller's
    /// actor, which for the quick task is the main one.
    @discardableResult
    @concurrent
    nonisolated static func makePair(
        fromAnimated url: URL,
        into directory: URL,
        stillFrameIndex: Int = 0,
        longestEdge: Int = AnimatedImage.defaultLongestEdge,
        identifier: String = UUID().uuidString
    ) async throws -> Pair {
        let frames = try AnimatedImage.decode(url, longestEdge: longestEdge)
        // More than one, not merely more than none. A single-frame "animation"
        // is a photograph, and pairing it with a video of itself produces a
        // Live Photo that is valid, saves cleanly, and does nothing when you
        // press it — which looks like a bug in the app rather than the empty
        // request it was.
        guard frames.count > 1 else {
            throw Failure.notAnimated(url.lastPathComponent)
        }
        let index = min(max(stillFrameIndex, 0), frames.count - 1)

        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        let stillOut = directory.appendingPathComponent("\(identifier).heic")
        let videoOut = directory.appendingPathComponent("\(identifier).mov")

        try writeStill(frames[index].image, to: stillOut, identifier: identifier)
        try await writeVideo(frames: frames, to: videoOut, identifier: identifier,
                             stillFrameIndex: index)

        return Pair(still: stillOut, video: videoOut, identifier: identifier)
    }

    // MARK: - Live Photo → animated image

    /// Turns a Live Photo's paired video into an animated image.
    ///
    /// - Parameter longestEdge: the cap on the longer side, defaulting to
    ///   ``AnimatedImage/defaultLongestEdge`` — **480 points**. Stated here
    ///   because the default matters: a full-resolution GIF of a three-second
    ///   Live Photo is hundreds of megabytes, which is never what was wanted.
    /// - Parameter frameRate: frames per second to sample at. `nil` uses the
    ///   video's own nominal rate, which is the point — a Live Photo is not
    ///   always 30fps, and assuming one speeds the result up or slows it down.
    ///
    /// `@concurrent` for the same reason as ``makePair(fromAnimated:into:stillFrameIndex:longestEdge:identifier:)``.
    @discardableResult
    @concurrent
    nonisolated static func animatedImage(
        fromVideo url: URL,
        to destination: URL,
        format: AnimatedImage.Format = .gif,
        longestEdge: Int = AnimatedImage.defaultLongestEdge,
        frameRate: Double? = nil
    ) async throws -> URL {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw Failure.noVideoTrack(url.lastPathComponent)
        }

        let duration = try await asset.load(.duration).seconds
        guard duration > 0 else { throw Failure.noVideoTrack(url.lastPathComponent) }

        let nominal = Double(try await track.load(.nominalFrameRate))
        // A track can report zero — an image sequence, or a file whose header
        // is unhelpful — and dividing by it yields an infinite frame count.
        let fps = frameRate ?? (nominal > 0 ? nominal : 30)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        // Without both tolerances at zero the generator is free to return the
        // same keyframe for several requested times, and the animation comes
        // back juddering or static.
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = CGSize(width: longestEdge, height: longestEdge)

        let step = 1.0 / fps
        var times: [NSValue] = []
        var at = 0.0
        while at < duration {
            times.append(NSValue(time: CMTime(seconds: at, preferredTimescale: 600)))
            at += step
        }
        guard !times.isEmpty else { throw Failure.noVideoTrack(url.lastPathComponent) }

        var frames: [AnimatedImage.Frame] = []
        frames.reserveCapacity(times.count)
        for value in times {
            // One frame that cannot be generated is not a reason to abandon the
            // animation; a gap of one frame at 30fps is invisible.
            guard let image = try? await generator.image(at: value.timeValue).image else {
                continue
            }
            frames.append(AnimatedImage.Frame(image: image, delay: step))
        }
        guard !frames.isEmpty else { throw Failure.noVideoTrack(url.lastPathComponent) }

        try AnimatedImage.encode(frames, to: destination, format: format)
        return destination
    }

    // MARK: - Writing the still

    /// Copies a still, adding the identifier and keeping everything else.
    ///
    /// `CGImageDestinationAddImageFromSource` rather than a decode and re-encode:
    /// it carries the original's EXIF, its orientation and its pixels across
    /// untouched, so the still of a Live Photo is the photo that was taken
    /// rather than a re-compressed copy of it.
    nonisolated static func writeStill(
        copying source: URL, to destination: URL, identifier: String
    ) throws {
        guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil),
              CGImageSourceGetCount(imageSource) > 0
        else { throw Failure.notAnImage(source.lastPathComponent) }

        let type = CGImageSourceGetType(imageSource)
            ?? UTType.heic.identifier as CFString
        var properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil)
            as? [CFString: Any] ?? [:]
        properties[kCGImagePropertyMakerAppleDictionary] =
            makerAppleDictionary(mergingInto: properties, identifier: identifier)

        // The gain maps are not carried by `AddImageFromSource`. Whether an
        // optimized still has any was already settled by Preserve HDR.
        do {
            try GainMaps(source: imageSource).encode(as: type) {
                CGImageDestinationAddImageFromSource(
                    $0, imageSource, 0, properties as CFDictionary)
            }.write(to: destination)
        } catch is GainMaps.WriteError {
            throw Failure.cannotWriteStill
        }
    }

    /// Writes a decoded frame as the still, with the identifier on it.
    nonisolated static func writeStill(
        _ image: CGImage, to destination: URL, identifier: String
    ) throws {
        guard let imageDestination = CGImageDestinationCreateWithURL(
            destination as CFURL, UTType.heic.identifier as CFString, 1, nil)
        else { throw Failure.cannotWriteStill }

        let properties: [CFString: Any] = [
            kCGImagePropertyMakerAppleDictionary: [makerAppleIdentifierKey: identifier],
        ]
        CGImageDestinationAddImage(imageDestination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(imageDestination) else {
            throw Failure.cannotWriteStill
        }
    }

    /// The maker-note dictionary with the identifier added and anything already
    /// in it kept.
    ///
    /// A photograph from an iPhone already has a populated Apple maker note —
    /// focus distance, HDR flags, burst identifiers. Replacing the whole
    /// dictionary with a single key throws all of that away for no reason.
    private nonisolated static func makerAppleDictionary(
        mergingInto properties: [CFString: Any], identifier: String
    ) -> [String: Any] {
        var maker = properties[kCGImagePropertyMakerAppleDictionary]
            as? [String: Any] ?? [:]
        maker[makerAppleIdentifierKey] = identifier
        return maker
    }

    // MARK: - Writing the video

    /// Copies a video, adding the identifier and the still-image-time track.
    ///
    /// The picture and sound are passed through rather than re-encoded — the
    /// reader and writer are both given `nil` output settings — so this is a
    /// remux. A Live Photo's video is already H.264 or HEVC at the right size,
    /// and re-encoding it would cost quality and time to produce the same file.
    ///
    /// - Parameter stillImageTime: where in the video the still was taken. A
    ///   camera's Live Photo marks a moment mid-clip; putting it back where it
    ///   was keeps the photo and the motion lined up when the Live Photo plays.
    nonisolated static func writeVideo(
        copying source: URL, to destination: URL, identifier: String,
        stillImageTime: CMTime = .zero
    ) async throws {
        let asset = AVURLAsset(url: source)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw Failure.noVideoTrack(source.lastPathComponent)
        }
        let audioTrack = try? await asset.loadTracks(withMediaType: .audio).first

        let reader = try AVAssetReader(asset: asset)
        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
        guard reader.canAdd(videoOutput) else {
            throw Failure.noVideoTrack(source.lastPathComponent)
        }
        reader.add(videoOutput)

        var audioOutput: AVAssetReaderTrackOutput?
        if let audioTrack {
            let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
            if reader.canAdd(output) {
                reader.add(output)
                audioOutput = output
            }
        }

        let working = workingURL(beside: destination)
        defer { try? FileManager.default.removeItem(at: working) }

        let writer = try AVAssetWriter(outputURL: working, fileType: .mov)
        writer.metadata = [contentIdentifierItem(identifier)]

        let videoInput = AVAssetWriterInput(
            mediaType: .video, outputSettings: nil,
            sourceFormatHint: try await videoTrack.load(.formatDescriptions).first)
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else { throw Failure.cannotWriteVideo }
        writer.add(videoInput)

        var audioInput: AVAssetWriterInput?
        if let audioTrack, audioOutput != nil {
            let input = AVAssetWriterInput(
                mediaType: .audio, outputSettings: nil,
                sourceFormatHint: try await audioTrack.load(.formatDescriptions).first)
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) {
                writer.add(input)
                audioInput = input
            }
        }

        let stillTimeAdaptor = try addStillImageTimeInput(to: writer)

        guard writer.startWriting() else { throw Failure.cannotWriteVideo }
        writer.startSession(atSourceTime: .zero)
        try appendStillImageTime(
            using: stillTimeAdaptor,
            at: stillImageTime.isValid && stillImageTime >= .zero ? stillImageTime : .zero)
        guard reader.startReading() else { throw Failure.cannotWriteVideo }

        // Both tracks are fed together. The writer interleaves them, so once it
        // holds enough video it stops taking more until the audio catches up:
        // writing every video sample before any audio waits on a buffer that
        // can no longer drain, and spins there forever.
        var videoDone = false
        var audioDone = audioInput == nil
        while !(videoDone && audioDone) {
            var fed = false
            if !videoDone, videoInput.isReadyForMoreMediaData {
                if let sample = videoOutput.copyNextSampleBuffer(), videoInput.append(sample) {
                    fed = true
                } else {
                    videoInput.markAsFinished()
                    videoDone = true
                }
            }
            if !audioDone, let audioInput, let audioOutput, audioInput.isReadyForMoreMediaData {
                if let sample = audioOutput.copyNextSampleBuffer(), audioInput.append(sample) {
                    fed = true
                } else {
                    audioInput.markAsFinished()
                    audioDone = true
                }
            }
            if writer.status == .failed { break }
            if !fed { try await Task.sleep(for: .milliseconds(2)) }
        }

        await writer.finishWriting()
        guard writer.status == .completed else { throw Failure.cannotWriteVideo }
        try replace(destination, with: working)
    }

    /// Builds a video out of decoded frames, at the frames' own timing.
    nonisolated static func writeVideo(
        frames: [AnimatedImage.Frame],
        to destination: URL,
        identifier: String,
        stillFrameIndex: Int = 0
    ) async throws {
        guard let first = frames.first else { throw Failure.cannotWriteVideo }

        // H.264 cannot encode an odd width or height, and a GIF is under no
        // obligation to have even dimensions. Rounding down by a pixel is
        // invisible; failing to encode is not.
        let width = first.image.width - (first.image.width % 2)
        let height = first.image.height - (first.image.height % 2)
        guard width > 0, height > 0 else { throw Failure.cannotWriteVideo }

        let working = workingURL(beside: destination)
        defer { try? FileManager.default.removeItem(at: working) }

        let writer = try AVAssetWriter(outputURL: working, fileType: .mov)
        writer.metadata = [contentIdentifierItem(identifier)]

        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else { throw Failure.cannotWriteVideo }
        writer.add(videoInput)

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ])

        let stillTimeAdaptor = try addStillImageTimeInput(to: writer)

        guard writer.startWriting() else { throw Failure.cannotWriteVideo }
        writer.startSession(atSourceTime: .zero)

        // A timescale of 600 divides evenly by every frame rate an animation is
        // likely to use, so a 1/30s delay is exactly 20 units rather than a
        // rounding error that accumulates over ninety frames.
        let timescale: CMTimeScale = 600
        var elapsed = CMTime.zero
        var stillTime = CMTime.zero

        for (index, frame) in frames.enumerated() {
            if index == stillFrameIndex { stillTime = elapsed }
            while !videoInput.isReadyForMoreMediaData { await Task.yield() }
            guard let buffer = pixelBuffer(
                from: frame.image, width: width, height: height,
                pool: adaptor.pixelBufferPool)
            else { continue }
            adaptor.append(buffer, withPresentationTime: elapsed)
            elapsed = CMTimeAdd(elapsed, CMTime(
                seconds: max(frame.delay, AnimatedImage.minimumDelay),
                preferredTimescale: timescale))
        }
        videoInput.markAsFinished()

        // Appended after the session is under way but before finishing, and at
        // the time of the frame the still was taken from — so the Live Photo
        // settles on the same image it shows at rest.
        try appendStillImageTime(using: stillTimeAdaptor, at: stillTime)

        await writer.finishWriting()
        guard writer.status == .completed else { throw Failure.cannotWriteVideo }
        try replace(destination, with: working)
    }

    // MARK: - The two metadata pieces

    /// The top-level content identifier item.
    private nonisolated static func contentIdentifierItem(_ identifier: String)
        -> AVMetadataItem
    {
        let item = AVMutableMetadataItem()
        item.identifier = .quickTimeMetadataContentIdentifier
        item.value = identifier as NSString
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        return item
    }

    /// Adds the still-image-time metadata track to a writer and returns the
    /// adaptor that feeds it.
    ///
    /// The format description has to be built by hand from a metadata
    /// specification — there is no convenience initializer — and the two
    /// strings in it are the undocumented ones. `kCMMetadataFormatType_Boxed`
    /// is what a QuickTime metadata track holds.
    private nonisolated static func addStillImageTimeInput(
        to writer: AVAssetWriter
    ) throws -> AVAssetWriterInputMetadataAdaptor {
        let specification: [String: Any] = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String:
                "mdta/\(stillImageTimeKey)",
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String:
                kCMMetadataBaseDataType_SInt8 as String,
        ]

        var description: CMFormatDescription?
        let status = CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
            allocator: kCFAllocatorDefault,
            metadataType: kCMMetadataFormatType_Boxed,
            metadataSpecifications: [specification] as CFArray,
            formatDescriptionOut: &description)
        guard status == noErr, let description else { throw Failure.cannotWriteVideo }

        let input = AVAssetWriterInput(
            mediaType: .metadata, outputSettings: nil, sourceFormatHint: description)
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { throw Failure.cannotWriteVideo }
        writer.add(input)
        return AVAssetWriterInputMetadataAdaptor(assetWriterInput: input)
    }

    /// Writes the one still-image-time sample.
    private nonisolated static func appendStillImageTime(
        using adaptor: AVAssetWriterInputMetadataAdaptor, at time: CMTime
    ) throws {
        let item = AVMutableMetadataItem()
        item.key = stillImageTimeKey as NSString
        item.keySpace = .quickTimeMetadata
        item.value = 0 as NSNumber
        item.dataType = kCMMetadataBaseDataType_SInt8 as String

        // A duration rather than an instant: a zero-length timed metadata group
        // is dropped, and the sample then does not exist at all.
        let range = CMTimeRange(
            start: time, duration: CMTime(value: 1, timescale: 30))
        guard adaptor.append(AVTimedMetadataGroup(items: [item], timeRange: range)) else {
            throw Failure.cannotWriteVideo
        }
    }

    // MARK: - Photo library

    /// Saves a pair into the photo library as one Live Photo.
    ///
    /// The two resources go into a *single* creation request — that, plus the
    /// matching identifiers inside the files, is what makes the library treat
    /// them as one asset. Two separate requests produce a photo and a video
    /// that happen to look alike.
    @discardableResult
    nonisolated static func save(_ pair: Pair) async throws -> String {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw Failure.notAuthorized
        }

        return try await withCheckedThrowingContinuation { continuation in
            var identifier: String?
            PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                request.addResource(with: .photo, fileURL: pair.still, options: options)
                request.addResource(with: .pairedVideo, fileURL: pair.video, options: options)
                identifier = request.placeholderForCreatedAsset?.localIdentifier
            } completionHandler: { success, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if success, let identifier {
                    continuation.resume(returning: identifier)
                } else {
                    continuation.resume(throwing: Failure.saveFailed)
                }
            }
        }
    }

    /// Saves a pair only once the system has agreed it is one.
    ///
    /// ``save(_:)`` alone would put a mismatched pair into the library as a
    /// photo and a video without a word — the silent failure this type exists
    /// to avoid. Asking first turns it into an error someone can read.
    @discardableResult
    nonisolated static func saveVerified(_ pair: Pair) async throws -> String {
        guard await isValidPair(pair) else { throw Failure.notAPair }
        return try await save(pair)
    }

    /// Exports a Live Photo already in the library back into two files.
    ///
    /// Deliberately thin: it checks the asset is a Live Photo, wraps its
    /// resources, and hands them to
    /// ``exportComponents(from:named:into:)``, which is where every decision
    /// is made and which the tests drive with resources that are files on disk.
    /// What is left here — `PHAsset`, `PHAssetResource`,
    /// `PHAssetResourceManager` — needs a real photo library with a real Live
    /// Photo in it, and there is no honest way to fake one.
    @discardableResult
    @concurrent
    nonisolated static func exportComponents(
        of asset: PHAsset, into directory: URL
    ) async throws -> Pair {
        guard asset.mediaSubtypes.contains(.photoLive) else {
            throw Failure.notALivePhoto
        }
        let resources = PHAssetResource.assetResources(for: asset)
            .map(LibraryResource.init)
        return try await exportComponents(
            from: resources, named: asset.localIdentifier, into: directory)
    }

    /// Writes the still and video halves out of a set of resources.
    ///
    /// Both halves come from the resources rather than from
    /// `requestImageDataAndOrientation`: that returns a rendered still with
    /// the maker note stripped, which is to say a still that is no longer half
    /// of a Live Photo. A resource is the file as stored.
    ///
    /// The **original** still and video are preferred over the full-size
    /// (edited) ones. The identifiers that pair the two halves are written at
    /// capture, into the originals; an edit renders new files that are not
    /// guaranteed to carry them, and a pair that has lost them exports as a
    /// photo and a video that no longer know each other. The edited versions
    /// are used only when there is no original.
    ///
    /// - Parameter name: the basis for both filenames. A library identifier
    ///   contains slashes, which are replaced.
    @discardableResult
    nonisolated static func exportComponents(
        from resources: [any LivePhotoResource], named name: String, into directory: URL
    ) async throws -> Pair {
        func first(_ kinds: [LivePhotoResourceKind]) -> (any LivePhotoResource)? {
            for kind in kinds {
                if let match = resources.first(where: { $0.kind == kind }) { return match }
            }
            return nil
        }
        guard let photo = first([.photo, .fullSizePhoto]),
              let video = first([.pairedVideo, .fullSizePairedVideo])
        else { throw Failure.notALivePhoto }

        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)

        let base = fileSafe(name)
        let stillOut = directory.appendingPathComponent(base)
            .appendingPathExtension(pathExtension(of: photo, fallback: "heic"))
        var videoOut = directory.appendingPathComponent(base)
            .appendingPathExtension(pathExtension(of: video, fallback: "mov"))
        // Two resources with the same extension would otherwise write one
        // over the other, and the pair would be a single file.
        if videoOut == stillOut {
            videoOut = directory.appendingPathComponent(base + "-video")
                .appendingPathExtension(videoOut.pathExtension)
        }

        try await write(photo, to: stillOut)
        try await write(video, to: videoOut)

        let identifier: String
        if let still = contentIdentifier(ofStill: stillOut) {
            identifier = still
        } else if let moving = await contentIdentifier(ofVideo: videoOut) {
            identifier = moving
        } else {
            identifier = name
        }
        return Pair(still: stillOut, video: videoOut, identifier: identifier)
    }

    private nonisolated static func write(
        _ resource: any LivePhotoResource, to url: URL
    ) async throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        try await resource.write(to: url)
        // A resource that "wrote" nothing is an iCloud download that did not
        // happen, and an empty file named like a photo is worse than an error.
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 0 else {
            try? FileManager.default.removeItem(at: url)
            throw Failure.resourceUnavailable(resource.originalFilename)
        }
    }

    private nonisolated static func pathExtension(
        of resource: any LivePhotoResource, fallback: String
    ) -> String {
        let ext = URL(fileURLWithPath: resource.originalFilename).pathExtension
        return ext.isEmpty ? fallback : ext.lowercased()
    }

    nonisolated static func fileSafe(_ name: String) -> String {
        let cleaned = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? String(localized: "Live Photo") : cleaned
    }

    // MARK: - What to take out of a pair

    /// What the person asked for from a Live Photo.
    nonisolated enum Product: Hashable, Sendable {
        case still
        case video
        /// Both halves, as they are — the pair, still carrying its identifier,
        /// so it can be imported again as a Live Photo.
        case both
        case animated(AnimatedImage.Format, longestEdge: Int)
    }

    /// The files for `product`, taken from an exported pair.
    ///
    /// The pair's own files are returned as they are for the first three; the
    /// animation is written into `directory`, named after the still.
    nonisolated static func deliverables(
        from pair: Pair, product: Product, into directory: URL
    ) async throws -> [URL] {
        switch product {
        case .still:
            return [pair.still]
        case .video:
            return [pair.video]
        case .both:
            return [pair.still, pair.video]
        case let .animated(format, longestEdge):
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            let destination = directory
                .appendingPathComponent(pair.still.deletingPathExtension().lastPathComponent)
                .appendingPathExtension(format.fileExtension)
            return [try await animatedImage(
                fromVideo: pair.video, to: destination,
                format: format, longestEdge: longestEdge)]
        }
    }

    // MARK: - Odds and ends

    private nonisolated static func workingURL(beside destination: URL) -> URL {
        destination.deletingLastPathComponent()
            .appendingPathComponent(".sami-live-\(UUID().uuidString).mov")
    }

    private nonisolated static func replace(_ destination: URL, with working: URL) throws {
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: working, to: destination)
    }

    /// A pixel buffer holding `image`, scaled to fill the given size.
    private nonisolated static func pixelBuffer(
        from image: CGImage, width: Int, height: Int, pool: CVPixelBufferPool?
    ) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        if let pool {
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        } else {
            CVPixelBufferCreate(
                kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                [kCVPixelBufferCGImageCompatibilityKey: true,
                 kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary,
                &buffer)
        }
        guard let pixels = buffer else { return nil }

        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }

        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(pixels),
            width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixels),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }

        // Filled black first: a frame with transparency in it would otherwise
        // show whatever the pool last left in the buffer, which is the previous
        // frame and looks like ghosting.
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pixels
    }

    // MARK: - Failures

    enum Failure: LocalizedError, Equatable {
        case notAnImage(String)
        case notAnimated(String)
        case noVideoTrack(String)
        case cannotWriteStill
        case cannotWriteVideo
        case notALivePhoto
        case notAuthorized
        case saveFailed
        case resourceUnavailable(String)
        case notAPair

        var errorDescription: String? {
            switch self {
            case let .notAnImage(name):
                return "\(name) is not an image this app can read."
            case let .notAnimated(name):
                return "\(name) has no frames to make a Live Photo from."
            case let .noVideoTrack(name):
                return "\(name) has no video in it."
            case .cannotWriteStill:
                return String(localized: "The Live Photo's still could not be written.")
            case .cannotWriteVideo:
                return String(localized: "The Live Photo's video could not be written.")
            case .notALivePhoto:
                return String(localized: "That asset is not a Live Photo.")
            case .notAuthorized:
                return String(localized: "Sami needs permission to add to your photo library.")
            case .saveFailed:
                return String(localized: "The Live Photo could not be saved to your library.")
            case let .resourceUnavailable(name):
                return "\(name) could not be read out of your library. If it is "
                    + "stored in iCloud, check that you are online and try again."
            case .notAPair:
                return String(localized: "The photo and video were written, but the system does not accept them as one Live Photo, so nothing was saved.")
            }
        }
    }
}

// MARK: - Resources

/// Which half of a Live Photo a resource is.
///
/// Sami's own names, so the export logic can be exercised without
/// `PHAssetResourceType`, whose values only come from a real library.
nonisolated enum LivePhotoResourceKind: Sendable, Equatable {
    case photo
    case fullSizePhoto
    case pairedVideo
    case fullSizePairedVideo
    case other

    init(_ type: PHAssetResourceType) {
        switch type {
        case .photo: self = .photo
        case .fullSizePhoto: self = .fullSizePhoto
        case .pairedVideo: self = .pairedVideo
        case .fullSizePairedVideo: self = .fullSizePairedVideo
        default: self = .other
        }
    }
}

/// One stored file of an asset, able to write itself somewhere.
///
/// The seam between the export decisions and the photo library.
/// ``LibraryResource`` is the real one; the tests supply files on disk.
nonisolated protocol LivePhotoResource {
    var kind: LivePhotoResourceKind { get }
    var originalFilename: String { get }
    func write(to url: URL) async throws
}

/// A `PHAssetResource`, written through the resource manager.
nonisolated struct LibraryResource: LivePhotoResource {
    let resource: PHAssetResource

    init(_ resource: PHAssetResource) { self.resource = resource }

    var kind: LivePhotoResourceKind { LivePhotoResourceKind(resource.type) }
    var originalFilename: String { resource.originalFilename }

    func write(to url: URL) async throws {
        let options = PHAssetResourceRequestOptions()
        // A Live Photo kept in iCloud has no local bytes, and refusing the
        // download would make "export" fail for most of a modern library.
        options.isNetworkAccessAllowed = true
        try await PHAssetResourceManager.default().writeData(
            for: resource, toFile: url, options: options)
    }
}
