//
//  VideoReplacementCheckTests.swift
//  SamiTests
//
//  A smaller file is not a better one if it got that way by losing an audio
//  track or its second half. These cover what has to be true before a
//  re-encoded video may take an original's place.
//

import AVFoundation
import Foundation
import Lathe
import Testing

@testable import Sami

@MainActor
@Suite("Video replacement check", .serialized)
struct VideoReplacementCheckTests {

    private typealias Check = VideoReplacementCheck

    private static func inventory(
        videoTracks: Int = 1, audio: [Int] = [2], subtitles: Int = 0, chapters: Int = 0,
        stereo: Bool = false, videoSeconds: Double = 100, audioSeconds: Double = 100
    ) -> Check.Inventory {
        Check.Inventory(
            videoTracks: videoTracks, audioChannels: audio, subtitleTracks: subtitles,
            chapters: chapters, isStereoscopic: stereo,
            videoSeconds: videoSeconds, audioSeconds: audioSeconds)
    }

    /// `source` with a second copy of its audio track, as a film with a
    /// commentary has.
    private static func addingSecondAudioTrack(to source: URL, as name: String) async throws -> URL {
        let asset = AVURLAsset(url: source)
        let composition = AVMutableComposition()
        let duration = try await asset.load(.duration)
        let range = CMTimeRange(start: .zero, duration: duration)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let audio = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        for track in [video, audio, audio] {
            let added = try #require(composition.addMutableTrack(
                withMediaType: track.mediaType, preferredTrackID: kCMPersistentTrackID_Invalid))
            let own = try await track.load(.timeRange)
            try added.insertTimeRange(range.intersection(own), of: track, at: .zero)
        }
        let output = source.deletingLastPathComponent().appendingPathComponent(name)
        let export = try #require(AVAssetExportSession(
            asset: composition, presetName: AVAssetExportPresetPassthrough))
        try await export.export(to: output, as: .mov)
        return output
    }

    private static func folderOptimize(_ url: URL, codec: Sami.VideoCodec = .hevc) async throws -> OptimizationResult {
        var settings = OptimizationSettings()
        settings.videoCodec = codec
        settings.createBackup = false
        settings.visuallyLosslessVideoStored = false
        return try await FolderService().optimizeFileInPlace(
            at: url, settings: settings,
            imageOptimizer: ImageOptimizer(), videoOptimizer: VideoOptimizer(),
            pdfOptimizer: PDFOptimizer(), backupService: nil,
            parentFolderAccessed: true)
    }

    // MARK: Comparing

    @Test("each kind of loss is reported")
    func lossesAreReported() {
        let source = Self.inventory(videoTracks: 2, audio: [6, 2], subtitles: 1, chapters: 8, stereo: true)
        #expect(Check.losses(from: source, to: source).isEmpty)
        #expect(Check.losses(from: source, to: Self.inventory(audio: [2])) ==
            [.videoTracks, .spatialVideo, .audioTracks, .surroundSound, .subtitles, .chapters])
    }

    @Test("surround folded down to stereo is a loss, mono widened to stereo is not")
    func channels() {
        let surround = Self.inventory(audio: [6])
        #expect(Check.losses(from: surround, to: Self.inventory(audio: [2])) == [.surroundSound])
        #expect(Check.losses(from: Self.inventory(audio: [1]), to: Self.inventory(audio: [2])).isEmpty)
        #expect(Check.certainLosses(of: surround, codec: .hevc) == [.surroundSound])
        #expect(Check.certainLosses(of: surround, codec: .av1).isEmpty,
                "AV1 can pass audio through, so only the finished file can tell")
        #expect(Check.certainLosses(of: Self.inventory(), codec: .h264).isEmpty)
    }

    @Test("a cut-off picture or soundtrack is shorter, rounding at the end is not")
    func shorter() {
        let source = Self.inventory()
        #expect(!Check.isShorter(Self.inventory(videoSeconds: 99.7, audioSeconds: 99.7), than: source))
        #expect(Check.isShorter(Self.inventory(videoSeconds: 60), than: source),
                "full-length audio must not hide a cut-off picture")
        #expect(Check.isShorter(Self.inventory(audioSeconds: 60), than: source))
    }

    // MARK: Real files

    @Test("a finished encode of an ordinary clip passes, and a cut-off one does not")
    func verifyRealFiles() async throws {
        let directory = try MediaFixtures.directory("verify")
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try await MediaFixtures.clip(named: "source.mp4", seconds: 6, in: directory)
        let whole = try await MediaFixtures.clip(named: "whole.mp4", seconds: 6, in: directory)
        let half = try await MediaFixtures.clip(named: "half.mp4", seconds: 3, in: directory)

        try await Check.verify(whole, replaces: AVURLAsset(url: source))
        await #expect(throws: Check.Failure.shorter) {
            try await Check.verify(half, replaces: AVURLAsset(url: source))
        }
        let junk = directory.appendingPathComponent("junk.mp4")
        try Data(repeating: 0, count: 4096).write(to: junk)
        await #expect(throws: Check.Failure.unplayable) {
            try await Check.verify(junk, replaces: AVURLAsset(url: source))
        }
    }

    @Test("a folder video with a second audio track is left exactly as it was")
    func secondAudioTrackKeepsOriginal() async throws {
        let directory = try MediaFixtures.directory("two-audio")
        defer { try? FileManager.default.removeItem(at: directory) }
        let clip = try await MediaFixtures.clip(named: "one.mp4", in: directory)
        let url = try await Self.addingSecondAudioTrack(to: clip, as: "two.mov")
        #expect(try await Check.inventory(of: AVURLAsset(url: url)).audioChannels.count == 2)
        let before = try Data(contentsOf: url)

        for codec in [Sami.VideoCodec.hevc, .h264, .av1] {
            let result = try await Self.folderOptimize(url, codec: codec)
            #expect(!result.success)
            #expect(result.errorMessage?.contains(Check.Loss.audioTracks.name) == true)
            #expect(try Data(contentsOf: url) == before)
        }
    }

    @Test("a folder video with chapters is left exactly as it was")
    func chaptersKeepOriginal() async throws {
        let directory = try MediaFixtures.directory("chapters")
        defer { try? FileManager.default.removeItem(at: directory) }
        let clip = try await MediaFixtures.clip(named: "plain.mp4", in: directory)
        let url = directory.appendingPathComponent("chaptered.mp4")
        try await LatheChapters.remux(clip, to: url, chapters: [
            Chapter(startSeconds: 0, durationSeconds: 3, title: "One"),
            Chapter(startSeconds: 3, durationSeconds: 3, title: "Two"),
        ])
        let found = try await Check.inventory(of: AVURLAsset(url: url))
        #expect(found.chapters == 2)
        #expect(found.subtitleTracks == 0, "the chapter track is not a subtitle track")
        let before = try Data(contentsOf: url)

        let result = try await Self.folderOptimize(url)

        #expect(!result.success)
        #expect(result.errorMessage?.contains(Check.Loss.chapters.name) == true)
        #expect(try Data(contentsOf: url) == before)
    }

    // MARK: Names

    @Test("a result keeps the file's container when it can, and a true name when it can't")
    func containers() {
        #expect(VideoOptimizer.replacementExtension(for: "MP4", codec: .hevc) == "mp4")
        #expect(VideoOptimizer.replacementExtension(for: "m4v", codec: .h264) == "m4v")
        #expect(VideoOptimizer.replacementExtension(for: "mov", codec: .h264) == "mov")
        #expect(VideoOptimizer.replacementExtension(for: "mov", codec: .av1) == "mp4")
        #expect(VideoOptimizer.replacementExtension(for: "avi", codec: .hevc) == "mov")
        #expect(VideoOptimizer.replacementExtension(for: "3gp", codec: .h264) == "mp4")
    }

    @Test("a new name never overwrites another file")
    func takenNames() throws {
        let directory = try MediaFixtures.directory("taken")
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = directory.appendingPathComponent("IMG.jpg")
        let neighbour = directory.appendingPathComponent("IMG.heic")
        let staged = directory.appendingPathComponent("staged")
        try Data("original".utf8).write(to: original)
        try Data("neighbour".utf8).write(to: neighbour)
        try Data("staged".utf8).write(to: staged)

        #expect(throws: FolderServiceError.self) {
            try FolderService.atomicReplace(at: original, finalURL: neighbour, writing: Data("new".utf8))
        }
        #expect(throws: FolderServiceError.self) {
            try FolderService.replace(original, with: staged, at: neighbour)
        }
        #expect(try Data(contentsOf: original) == Data("original".utf8))
        #expect(try Data(contentsOf: neighbour) == Data("neighbour".utf8))
    }

    @Test("a result under a new name takes the original's place")
    func renamedReplace() throws {
        let directory = try MediaFixtures.directory("renamed")
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = directory.appendingPathComponent("film.avi")
        let final = directory.appendingPathComponent("film.mov")
        let staged = directory.appendingPathComponent("staged")
        try Data("original".utf8).write(to: original)
        try Data("staged".utf8).write(to: staged)

        try FolderService.replace(original, with: staged, at: final)

        #expect(try Data(contentsOf: final) == Data("staged".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["film.mov"])
    }
}
