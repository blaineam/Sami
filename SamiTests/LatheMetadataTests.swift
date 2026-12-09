//
//  LatheMetadataTests.swift
//  SamiTests
//
//  Reading and writing the tags a media file carries.
//
//  Hermetic: no TMDb key, no network. The lookup is a thin call into
//  LatheLookup and is tested there; what is worth testing here is the part
//  Sami owns — the keychain round trip, the merge rule, and that a write
//  replaces the file without destroying it.
//

import AVFoundation
import Foundation
import Lathe
import ImageIO
import LatheImage
import LatheMeta
import Security
import Testing

@testable import Sami

@Suite("Lathe metadata", .serialized)
@MainActor
struct LatheMetadataTests {

    /// A tiny real MP4, so the writer has a container to work on.
    private static func makeClip() async throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tags-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 160, AVVideoHeightKey: 120,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: 160, kCVPixelBufferHeightKey: 120,
        ] as CFDictionary, &pool)
        let pixelPool = try #require(pool)

        for frame in 0..<10 {
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pixelPool, &buffer)
            let pixels = try #require(buffer)
            while !input.isReadyForMoreMediaData { await Task.yield() }
            adaptor.append(pixels, withPresentationTime:
                CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return url
    }

    // MARK: - The key

    /// The key is a secret the user supplied, so it lives in the Keychain
    /// rather than in a preference file that anything running as them can read
    /// and that lands in backups as plain text.
    @Test("the API key round-trips through the keychain")
    func keyRoundTrip() {
        let original = LatheMetadata.apiKey
        defer { LatheMetadata.apiKey = original }

        LatheMetadata.apiKey = "test-key-12345"
        #expect(LatheMetadata.apiKey == "test-key-12345")
        #expect(LatheMetadata.hasAPIKey)

        // Written twice, because the second write is the one that would fail
        // if this added rather than replaced.
        LatheMetadata.apiKey = "replaced-67890"
        #expect(LatheMetadata.apiKey == "replaced-67890")

        LatheMetadata.apiKey = nil
        #expect(LatheMetadata.apiKey == nil)
        #expect(!LatheMetadata.hasAPIKey)
    }

    /// The key must not travel in a backup to another device: stored as readable after the
    /// first unlock *on this device only*, which is what the code's own comment promises.
    #if os(iOS)
    // iOS only: the Mac's file-based keychain does not record an accessibility class.
    @Test("the API key stays on this device")
    func keyIsDeviceOnly() throws {
        let original = LatheMetadata.apiKey
        defer { LatheMetadata.apiKey = original }
        LatheMetadata.apiKey = "device-only-key"

        var result: AnyObject?
        let status = SecItemCopyMatching([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.blainemiller.Sami.tmdb.unit-tests",
            kSecAttrAccount as String: "api-key",
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ] as CFDictionary, &result)
        #expect(status == errSecSuccess)
        let attributes = try #require(result as? [String: Any])
        #expect(attributes[kSecAttrAccessible as String] as? String
            == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
    }
    #endif

    @Test("an empty key is the same as no key")
    func emptyKeyIsNoKey() {
        let original = LatheMetadata.apiKey
        defer { LatheMetadata.apiKey = original }

        LatheMetadata.apiKey = ""
        #expect(LatheMetadata.apiKey == nil)
    }

    @Test("looking up without a key says so rather than failing obscurely")
    func refusesWithoutKey() async {
        let original = LatheMetadata.apiKey
        defer { LatheMetadata.apiKey = original }
        LatheMetadata.apiKey = nil

        await #expect(throws: LatheMetadata.Failure.self) {
            try await LatheMetadata.search("anything")
        }
    }

    // MARK: - Writing

    @Test("tags are written and read back")
    func writesAndReads() async throws {
        let clip = try await Self.makeClip()
        defer { try? FileManager.default.removeItem(at: clip) }

        var metadata = MediaMetadata()
        metadata.title = "A Test Recording"
        metadata.summary = "Short summary."
        metadata.kind = .tvShow
        metadata.show = ShowInfo(
            seriesName: "Example Show", seasonNumber: 2, episodeNumber: 4)

        try await LatheMetadata.write(metadata, to: clip)

        let read = try await LatheMetadata.read(clip)
        #expect(read.title == "A Test Recording")
        #expect(read.show?.seriesName == "Example Show")
        #expect(read.show?.seasonNumber == 2)
        #expect(read.show?.episodeNumber == 4)
    }

    /// The writer refuses to write in place, so the service writes beside the
    /// file and swaps. The file must still be there, and still be playable.
    @Test("writing tags leaves a working file, not a stump")
    func writeReplacesSafely() async throws {
        let clip = try await Self.makeClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        let before = try #require(
            try clip.resourceValues(forKeys: [.fileSizeKey]).fileSize)

        var metadata = MediaMetadata()
        metadata.title = "Still Playable"
        try await LatheMetadata.write(metadata, to: clip)

        #expect(FileManager.default.fileExists(atPath: clip.path))
        let after = try #require(
            try clip.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(after > 0)
        // Tags add bytes; a file that shrank to nothing is the failure this
        // guards against.
        #expect(after >= before / 2)

        let asset = AVURLAsset(url: clip)
        #expect(try await !asset.loadTracks(withMediaType: .video).isEmpty)

        // And no working file left behind next to it.
        let siblings = try FileManager.default.contentsOfDirectory(
            atPath: clip.deletingLastPathComponent().path)
        #expect(!siblings.contains { $0.hasPrefix(".sami-tags-") })
    }

    /// A tag change on an MP4 rewrites its `moov` atom and nothing else: the
    /// samples stay where they were, byte for byte, and the file keeps its
    /// identity — nothing staged, nothing copied back. This is what turns an
    /// eight-minute write on the mounted volume into a short one.
    @Test("a tag change leaves the media bytes where they were and the file in place")
    func writeLeavesMediaBytesAlone() async throws {
        let clip = try await Self.makeClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        let before = try Data(contentsOf: clip)
        let mdat = try #require(Self.mediaRange(in: before), "the clip has no mdat atom")
        let inode = try #require(FileManager.default.attributesOfItem(atPath: clip.path)[.systemFileNumber] as? Int)

        var metadata = MediaMetadata()
        metadata.title = "Edited Where It Is"
        metadata.kind = .movie
        var stages: [LatheMetadata.WriteProgress] = []
        let collect = Collected()
        try await LatheMetadata.write(metadata, to: clip, progress: { collect.add($0) })
        stages = collect.all

        let after = try Data(contentsOf: clip)
        #expect(after.count >= mdat.upperBound)
        #expect(after.subdata(in: mdat) == before.subdata(in: mdat), "the media bytes moved or changed")
        #expect(try FileManager.default.attributesOfItem(atPath: clip.path)[.systemFileNumber] as? Int == inode,
                "the file was replaced rather than edited")
        #expect(stages.contains(.writingInPlace(fraction: 1)), "the write did not report the in-place phase: \(stages)")
        #expect(!stages.contains { if case .copyingBack = $0 { return true } else { return false } })
        #expect(try await LatheMetadata.read(clip).title == "Edited Where It Is")
    }

    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [LatheMetadata.WriteProgress] = []
        func add(_ stage: LatheMetadata.WriteProgress) { lock.lock(); values.append(stage); lock.unlock() }
        var all: [LatheMetadata.WriteProgress] { lock.lock(); defer { lock.unlock() }; return values }
    }

    /// Where the `mdat` atom is: a walk of the top-level atoms.
    private static func mediaRange(in data: Data) -> Range<Int>? {
        var cursor = 0
        while cursor + 8 <= data.count {
            var size = Int(UInt32(bigEndian: data.subdata(in: cursor..<cursor + 4).withUnsafeBytes { $0.load(as: UInt32.self) }))
            let type = String(decoding: data.subdata(in: cursor + 4..<cursor + 8), as: UTF8.self)
            var header = 8
            if size == 1, cursor + 16 <= data.count {
                size = Int(UInt64(bigEndian: data.subdata(in: cursor + 8..<cursor + 16).withUnsafeBytes { $0.load(as: UInt64.self) }))
                header = 16
            } else if size == 0 {
                size = data.count - cursor
            }
            guard size >= header else { return nil }
            if type == "mdat" { return cursor..<min(cursor + size, data.count) }
            cursor += size
        }
        return nil
    }

    // MARK: - Merging

    /// Field by field, not all-or-nothing: a file with a title but no artwork
    /// should keep its title *and* gain the artwork just fetched.
    @Test("keeping existing values fills only the gaps")
    func mergeFillsGaps() {
        var existing = MediaMetadata()
        existing.title = "The Name I Already Had"

        var fetched = MediaMetadata()
        fetched.title = "Name From TMDb"
        fetched.summary = "A summary from TMDb."
        fetched.artwork = [Artwork(data: Data([0x01]), format: .jpeg, role: .cover)]

        let merged = LatheMetadata.merge(existing, over: fetched)
        #expect(merged.title == "The Name I Already Had")
        #expect(merged.summary == "A summary from TMDb.")
        #expect(merged.artwork.count == 1)
    }

    @Test("an empty existing value does not win")
    func emptyDoesNotOverride() {
        var existing = MediaMetadata()
        existing.title = ""

        var fetched = MediaMetadata()
        fetched.title = "Name From TMDb"

        #expect(LatheMetadata.merge(existing, over: fetched).title == "Name From TMDb")
    }

    // MARK: - Cover frames

    /// A 10-second clip that is flat grey except for steps `busy`, where a
    /// large white block sits on the picture.
    private static func makeClip(busy: Range<Int>) async throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cover-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 160, AVVideoHeightKey: 120,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 160, kCVPixelBufferHeightKey as String: 120,
            ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        let pool = try #require(adaptor.pixelBufferPool)

        for step in 0..<100 {
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            let frame = try #require(buffer)
            CVPixelBufferLockBaseAddress(frame, [])
            let base = try #require(CVPixelBufferGetBaseAddress(frame)).assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRow(frame)
            for y in 0..<120 {
                for x in 0..<160 {
                    let inBlock = busy.contains(step) && (30..<130).contains(x) && (20..<100).contains(y)
                    let value: UInt8 = inBlock ? 240 : 90
                    let pixel = base + y * stride + x * 4
                    pixel[0] = value; pixel[1] = value; pixel[2] = value; pixel[3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(frame, [])
            while !input.isReadyForMoreMediaData { await Task.yield() }
            adaptor.append(frame, withPresentationTime: CMTime(value: CMTimeValue(step), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
        return url
    }

    private static func score(ofJPEG data: Data) throws -> Double {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return try #require(FrameDetail.score(of: image))
    }

    @Test("a cover frame skips a plain middle and lands on a frame with something in it")
    func coverFrameSkipsPlainFrames() async throws {
        // Flat from 0.4 to 0.6 of the clip; a block at 0.3 (steps 28...32).
        let url = try await Self.makeClip(busy: 28..<33)
        defer { try? FileManager.default.removeItem(at: url) }

        let data = try await LatheMetadata.coverFrame(of: url)
        #expect(try Self.score(ofJPEG: data) >= LatheMetadata.coverFrameDetail)
    }

    @Test("a clip that is plain throughout still gets a cover, rather than none")
    func coverFrameOfAPlainClip() async throws {
        let url = try await Self.makeClip(busy: 0..<0)
        defer { try? FileManager.default.removeItem(at: url) }

        let data = try await LatheMetadata.coverFrame(of: url)
        #expect(!data.isEmpty)
        #expect(try Self.score(ofJPEG: data) < LatheMetadata.coverFrameDetail)
    }

    @Test("automatic tagging gives a video with no match its own best frame")
    func autoTagFallsBackToAFrame() async throws {
        let url = try await Self.makeClip(busy: 28..<33)
        defer { try? FileManager.default.removeItem(at: url) }

        let item = TagItem()
        await item.open(url)
        #expect(item.artwork == nil)
        await item.autoTag()
        let artwork = try #require(item.artwork, "\(item.problem ?? "no artwork and no problem")")
        #expect(try Self.score(ofJPEG: artwork.data) >= LatheMetadata.coverFrameDetail)
    }
}
