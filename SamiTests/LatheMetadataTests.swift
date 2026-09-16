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
import LatheMeta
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
}
