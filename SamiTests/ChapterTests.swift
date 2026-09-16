//
//  ChapterTests.swift
//  SamiTests
//
//  Chapter markers: the rules for a list, and what actually ends up in a file.
//
//  The file tests write chapters, read the file back with a fresh asset, and
//  compare. Checking the list that was *sent* would only prove it was sent.
//

import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import Lathe
import LatheCore
import LatheMeta
@testable import Sami

@Suite("Chapter list")
struct ChapterListTests {

    // MARK: - Which files

    @Test("MP4, M4V, MOV and M4A can have chapters", arguments: ["mp4", "m4v", "mov", "m4a", "MP4"])
    func supportedContainers(ext: String) {
        #expect(LatheChapters.support(for: URL(fileURLWithPath: "/tmp/a.\(ext)")) == .supported)
    }

    @Test("other files are refused with a reason", arguments: ["mp3", "jpg", "pdf", "mkv", "m4b", "wav"])
    func unsupportedContainers(ext: String) throws {
        let support = LatheChapters.support(for: URL(fileURLWithPath: "/tmp/a.\(ext)"))
        let reason = try #require(support.reason)
        #expect(!support.isSupported)
        #expect(reason.count > 20, "\(ext) was refused without a real explanation: \(reason)")
    }

    // MARK: - Times

    @Test("times parse in the shapes people type")
    func parsesTimes() {
        #expect(ChapterList.parseTime("00:00:00") == 0)
        #expect(ChapterList.parseTime("1:02:03") == 3723)
        #expect(ChapterList.parseTime("4:05") == 245)
        #expect(ChapterList.parseTime("90:00") == 5400)
        #expect(ChapterList.parseTime("0:01.5") == 1.5)
        #expect(ChapterList.parseTime("42") == 42)
    }

    @Test("nonsense is not a time")
    func rejectsBadTimes() {
        for text in ["", "abc", "1:90", "1:2:3:4", "1.5:00", "-1:00", "1::2"] {
            #expect(ChapterList.parseTime(text) == nil, "\(text) was accepted")
        }
    }

    @Test("formatting and parsing agree")
    func formatRoundTrips() {
        for seconds in [0, 59, 60, 3599, 3600, 3723.25, 86_399] as [Double] {
            #expect(ChapterList.parseTime(ChapterList.format(seconds)) == seconds)
        }
        #expect(ChapterList.format(3723) == "01:02:03")
        #expect(ChapterList.format(1.5) == "00:00:01.500")
    }

    // MARK: - Pasted lists

    @Test("a pasted list becomes chapters")
    func parsesAList() {
        let text = """
        00:00:00 Intro
        00:01:30 The Middle Bit

        1:05:00 Credits
        """
        let result = ChapterList.parse(text)
        #expect(result.errors.isEmpty)
        #expect(result.drafts.map(\.start) == [0, 90, 3900])
        #expect(result.drafts.map(\.title) == ["Intro", "The Middle Bit", "Credits"])
    }

    @Test("the common variations are accepted")
    func parsesVariations() {
        let text = """
        [00:00] Cold open
        0:45 - Theme
        (02:10) Act One
        03:00: Act Two
        04:00 – 1. Numbered title
        """
        let result = ChapterList.parse(text)
        #expect(result.errors.isEmpty, "\(result.errors)")
        #expect(result.drafts.map(\.start) == [0, 45, 130, 180, 240])
        #expect(result.drafts.map(\.title)
                == ["Cold open", "Theme", "Act One", "Act Two", "1. Numbered title"])
    }

    @Test("lines that are not chapters are reported by number, and the rest kept")
    func reportsBadLines() {
        let text = """
        00:00 Start
        just some words
        00:10
        12 Not a time
        00:20 End
        """
        let result = ChapterList.parse(text)
        #expect(result.drafts.map(\.title) == ["Start", "End"])
        #expect(result.errors.map(\.line) == [2, 3, 4])
        #expect(result.errors.first?.message.contains("Line 2") == true)
    }

    @Test("a list written as text reads back the same")
    func textRoundTrips() {
        let drafts = [
            ChapterDraft(start: 0, title: "One"),
            ChapterDraft(start: 61.25, title: "Two: the sequel"),
            ChapterDraft(start: 3600, title: "Three"),
        ]
        let back = ChapterList.parse(ChapterList.text(for: drafts))
        #expect(back.errors.isEmpty)
        #expect(back.drafts.map(\.start) == drafts.map(\.start))
        #expect(back.drafts.map(\.title) == drafts.map(\.title))
    }

    // MARK: - Validation

    @Test("a good list has no issues")
    func validList() {
        let drafts = [ChapterDraft(start: 0, title: "A"), ChapterDraft(start: 10, title: "B")]
        #expect(ChapterList.issues(in: drafts, duration: 20).isEmpty)
        #expect(ChapterList.issues(in: [], duration: 20).isEmpty)
    }

    @Test("times must be inside the file and increasing, and titles present")
    func invalidList() {
        let drafts = [
            ChapterDraft(start: 0, title: "A"),
            ChapterDraft(start: 10, title: "B"),
            ChapterDraft(start: 10, title: "Same time"),
            ChapterDraft(start: 5, title: "Backwards"),
            ChapterDraft(start: 25, title: "Past the end"),
            ChapterDraft(start: 15, title: "  "),
            ChapterDraft(start: -1, title: "Negative"),
        ]
        let issues = ChapterList.issues(in: drafts, duration: 20)
        #expect(issues.contains(.notIncreasing(index: 2)))
        #expect(issues.contains(.notIncreasing(index: 3)))
        #expect(issues.contains(.beyondEnd(index: 4, duration: 20)))
        #expect(issues.contains(.notIncreasing(index: 5)))
        #expect(issues.contains(.untitled(index: 5)))
        #expect(issues.contains(.negativeStart(index: 6)))
        #expect(!issues.contains { $0.index < 2 })
        // Said in words, numbered the way a person counts.
        #expect(ChapterList.Issue.beyondEnd(index: 4, duration: 20).message.contains("Chapter 5"))
    }

    @Test("a start exactly at the end is past it")
    func startAtEndIsInvalid() {
        let drafts = [ChapterDraft(start: 0, title: "A"), ChapterDraft(start: 20, title: "B")]
        #expect(ChapterList.issues(in: drafts, duration: 20) == [.beyondEnd(index: 1, duration: 20)])
    }

    // MARK: - Building

    @Test("each chapter runs until the next, and the last to the end")
    func derivesDurations() {
        let drafts = [
            ChapterDraft(start: 0, title: " A "),
            ChapterDraft(start: 30, title: "B"),
            ChapterDraft(start: 45, title: "C"),
        ]
        let chapters = ChapterList.chapters(from: drafts, duration: 100)
        #expect(chapters.map(\.startSeconds) == [0, 30, 45])
        #expect(chapters.map(\.durationSeconds) == [30, 15, 55])
        #expect(chapters.first?.title == "A")
    }

    @Test("a chapter every N minutes covers the file")
    func everyInterval() {
        let drafts = ChapterList.everyInterval(minutes: 3, duration: 600)
        #expect(drafts.map(\.start) == [0, 180, 360, 540])
        #expect(drafts.map(\.title) == ["Chapter 1", "Chapter 2", "Chapter 3", "Chapter 4"])
        #expect(ChapterList.issues(in: drafts, duration: 600).isEmpty)

        #expect(ChapterList.everyInterval(minutes: 0, duration: 600).isEmpty)
        #expect(ChapterList.everyInterval(minutes: 5, duration: 0).isEmpty)
        // An interval longer than the file is one chapter, not none.
        #expect(ChapterList.everyInterval(minutes: 60, duration: 600).count == 1)
    }

    @Test("a new chapter lands after the last and inside the file")
    func nextStart() {
        #expect(ChapterList.nextStart(after: [], duration: 100) == 0)
        let drafts = [ChapterDraft(start: 0, title: "A"), ChapterDraft(start: 30, title: "B")]
        #expect(ChapterList.nextStart(after: drafts, duration: 1000) == 90)
        let near = ChapterList.nextStart(after: drafts, duration: 50)
        #expect(near > 30 && near < 50)
    }

    // MARK: - Reordering

    @Test("moving a row moves its title, and the times stay in order")
    func moveKeepsTimes() {
        let drafts = [
            ChapterDraft(start: 0, title: "A"),
            ChapterDraft(start: 10, title: "B"),
            ChapterDraft(start: 20, title: "C"),
        ]
        let down = ChapterList.moveTitles(in: drafts, fromOffsets: [0], toOffset: 3)
        #expect(down.map(\.start) == [0, 10, 20])
        #expect(down.map(\.title) == ["B", "C", "A"])

        let up = ChapterList.moveTitles(in: drafts, fromOffsets: [2], toOffset: 0)
        #expect(up.map(\.title) == ["C", "A", "B"])

        // One step down, the way the context menu asks for it.
        let step = ChapterList.moveTitles(in: drafts, fromOffsets: [0], toOffset: 2)
        #expect(step.map(\.title) == ["B", "A", "C"])
    }

    @Test("sorting puts chapters in time order")
    func sorts() {
        let drafts = [
            ChapterDraft(start: 20, title: "C"),
            ChapterDraft(start: 0, title: "A"),
            ChapterDraft(start: 10, title: "B"),
        ]
        #expect(ChapterList.sorted(drafts).map(\.title) == ["A", "B", "C"])
    }
}

// MARK: - Files

@Suite("Chapters in files")
struct ChapterFileTests {

    private static let sample: [Chapter] = [
        Chapter(startSeconds: 0, durationSeconds: 2, title: "Opening"),
        Chapter(startSeconds: 2, durationSeconds: 1.5, title: "Café scene"),
        Chapter(startSeconds: 3.5, durationSeconds: 2.5, title: "Ending"),
    ]

    private static func assertMatches(
        _ read: [Chapter], _ expected: [Chapter],
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(read.map(\.title) == expected.map(\.title), sourceLocation: sourceLocation)
        #expect(read.count == expected.count, sourceLocation: sourceLocation)
        for (got, want) in zip(read, expected) {
            #expect(abs(got.startSeconds - want.startSeconds) < 0.01,
                    "\(got.title) starts at \(got.startSeconds)", sourceLocation: sourceLocation)
        }
    }

    @Test("chapters written into a video read back from the file",
          arguments: ["clip.mp4", "clip.mov", "clip.m4v"])
    func writesIntoVideo(name: String) async throws {
        let directory = try MediaFixtures.temporaryDirectory("chapters")
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try await MediaFixtures.clip(named: name, in: directory)
        let out = directory.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let destination = out.appendingPathComponent(name)

        try await LatheChapters.remux(source, to: destination, chapters: Self.sample)

        Self.assertMatches(await LatheChapters.read(destination), Self.sample)

        // The picture and sound came across, at the same length.
        let before = AVURLAsset(url: source)
        let after = AVURLAsset(url: destination)
        #expect(try await after.loadTracks(withMediaType: .video).count == 1)
        #expect(try await after.loadTracks(withMediaType: .audio).count == 1)
        let lengthBefore = try await before.load(.duration).seconds
        let lengthAfter = try await after.load(.duration).seconds
        #expect(abs(lengthBefore - lengthAfter) < 0.2, "\(lengthBefore) became \(lengthAfter)")
    }

    @Test("chapters can go into an audio-only M4A")
    func writesIntoAudio() async throws {
        let directory = try MediaFixtures.temporaryDirectory("chapters")
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try await MediaFixtures.audio(in: directory)

        try await LatheMetadata.write(MediaMetadata(), to: source, chapters: Self.sample)

        Self.assertMatches(await LatheChapters.read(source), Self.sample)
        #expect(try await AVURLAsset(url: source).loadTracks(withMediaType: .audio).count == 1)
    }

    @Test("tags and chapters are written together, in place")
    func writesTagsAndChaptersTogether() async throws {
        let directory = try MediaFixtures.temporaryDirectory("chapters")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try await MediaFixtures.clip(in: directory)

        var metadata = MediaMetadata()
        metadata.title = "Chaptered"
        try await LatheMetadata.write(metadata, to: file, chapters: Self.sample)

        #expect(try await LatheMetadata.read(file).title == "Chaptered")
        Self.assertMatches(await LatheChapters.read(file), Self.sample)
        // Staged in the app's temporary directory, not beside the file.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(leftovers == ["clip.mp4"], "found \(leftovers) beside the file")
    }

    @Test("writing a new list replaces the old one, and an empty list removes them")
    func replacesAndRemoves() async throws {
        let directory = try MediaFixtures.temporaryDirectory("chapters")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try await MediaFixtures.clip(in: directory)

        try await LatheMetadata.write(MediaMetadata(), to: file, chapters: Self.sample)
        let shorter = [
            Chapter(startSeconds: 0, durationSeconds: 3, title: "First half"),
            Chapter(startSeconds: 3, durationSeconds: 3, title: "Second half"),
        ]
        try await LatheMetadata.write(MediaMetadata(), to: file, chapters: shorter)
        Self.assertMatches(await LatheChapters.read(file), shorter)
        // One chapter track, not a new one stacked on the old.
        let textTracks = try await AVURLAsset(url: file).loadTracks(withMediaType: .text)
        #expect(textTracks.count == 1)

        try await LatheMetadata.write(MediaMetadata(), to: file, chapters: [])
        #expect(await LatheChapters.read(file).isEmpty)
        #expect(try await AVURLAsset(url: file).loadTracks(withMediaType: .video).count == 1)
    }

    @Test("a chapter list is refused for a file that cannot hold one")
    func refusesImages() async throws {
        let directory = try MediaFixtures.temporaryDirectory("chapters")
        defer { try? FileManager.default.removeItem(at: directory) }
        let image = directory.appendingPathComponent("still.jpg")
        let context = try #require(CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let destination = try #require(CGImageDestinationCreateWithURL(
            image as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        let before = try Data(contentsOf: image)

        await #expect(throws: LatheChapters.Failure.self) {
            try await LatheMetadata.write(MediaMetadata(), to: image, chapters: Self.sample)
        }
        #expect(try Data(contentsOf: image) == before)
    }

    @Test("chapters past the end are trimmed to the file rather than written past it")
    func trimsToLength() async throws {
        let directory = try MediaFixtures.temporaryDirectory("chapters")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try await MediaFixtures.clip(seconds: 4, in: directory)

        let long = [
            Chapter(startSeconds: 0, durationSeconds: 2, title: "A"),
            Chapter(startSeconds: 2, durationSeconds: 60, title: "B"),
        ]
        try await LatheMetadata.write(MediaMetadata(), to: file, chapters: long)
        let read = await LatheChapters.read(file)
        #expect(read.map(\.title) == ["A", "B"])
        #expect((read.last?.endSeconds ?? 0) <= 4.1)
    }
}

// MARK: - The editor

@MainActor
@Suite("Chapters in the tag editor")
struct ChapterEditorTests {

    private func chapteredClip(in directory: URL) async throws -> URL {
        let file = try await MediaFixtures.clip(in: directory)
        try await LatheMetadata.write(MediaMetadata(), to: file, chapters: [
            Chapter(startSeconds: 0, durationSeconds: 3, title: "One"),
            Chapter(startSeconds: 3, durationSeconds: 3, title: "Two"),
        ])
        return file
    }

    @Test("opening a video shows its chapters and length")
    func showsExistingChapters() async throws {
        let directory = try MediaFixtures.temporaryDirectory("editor")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try await chapteredClip(in: directory)

        let item = TagItem()
        await item.open(file)

        #expect(item.canEditChapters)
        #expect(item.chapters.map(\.title) == ["One", "Two"])
        #expect(item.chapters.map(\.start) == [0, 3])
        #expect(abs((item.duration ?? 0) - 6) < 0.2)
        #expect(!item.hasChanges)
    }

    @Test("an edited list is saved with the tags and read back")
    func savesEdits() async throws {
        let directory = try MediaFixtures.temporaryDirectory("editor")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try await chapteredClip(in: directory)

        let item = TagItem()
        await item.open(file)

        // Rename, retime, add, delete, reorder.
        item.chapters[0].title = "Cold Open"
        #expect(item.setChapterStart(item.chapters[1].id, from: "0:02.5"))
        item.addChapter()
        #expect(item.chapters.count == 3)
        #expect(item.chapters[2].start > 2.5 && item.chapters[2].start < 6)
        item.chapters[2].title = "Finale"
        item.moveChapterTitles(fromOffsets: [1], toOffset: 3)
        item.removeChapters(at: [0])
        #expect(item.chapters.map(\.title) == ["Finale", "Two"])
        #expect(item.hasChanges)
        item.title = "Edited"

        await item.save()
        #expect(item.problem == nil, "\(item.problem ?? "")")

        let fresh = TagItem()
        await fresh.open(file)
        #expect(fresh.title == "Edited")
        #expect(fresh.chapters.map(\.title) == ["Finale", "Two"])
        #expect(abs((fresh.chapters.first?.start ?? 0) - 2.5) < 0.01)
        #expect(!item.hasChanges, "the editor still reports changes after saving")
    }

    @Test("a tag-only save keeps the chapters the file already had")
    func tagOnlySaveKeepsChapters() async throws {
        let directory = try MediaFixtures.temporaryDirectory("editor")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try await chapteredClip(in: directory)

        let item = TagItem()
        await item.open(file)
        item.title = "Only the title changed"
        await item.save()
        #expect(item.problem == nil)

        #expect(await LatheChapters.read(file).map(\.title) == ["One", "Two"])
    }

    @Test("an invalid list is refused in words and the file is left alone")
    func refusesInvalidList() async throws {
        let directory = try MediaFixtures.temporaryDirectory("editor")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try await chapteredClip(in: directory)
        let before = try Data(contentsOf: file)

        let item = TagItem()
        await item.open(file)
        #expect(item.setChapterStart(item.chapters[1].id, from: "10:00"))
        #expect(!item.chapterIssues.isEmpty)

        await item.save()
        #expect(item.problem?.contains("after the file ends") == true, "\(item.problem ?? "")")
        #expect(try Data(contentsOf: file) == before)

        #expect(!item.setChapterStart(item.chapters[1].id, from: "soon"))
    }

    @Test("pasting a list and filling by interval replace the chapters")
    func helpers() async throws {
        let directory = try MediaFixtures.temporaryDirectory("editor")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try await MediaFixtures.clip(seconds: 125, withAudio: false, in: directory)

        let item = TagItem()
        await item.open(file)
        #expect(item.chapters.isEmpty)

        item.fillChapters(everyMinutes: 1)
        #expect(item.chapters.map(\.start) == [0, 60, 120])

        let skipped = item.importChapters(from: "00:00 Start\nnot a line\n01:00 Middle")
        #expect(skipped.map(\.line) == [2])
        #expect(item.chapters.map(\.title) == ["Start", "Middle"])

        // Nothing parsed, nothing replaced.
        item.importChapters(from: "garbage")
        #expect(item.chapters.map(\.title) == ["Start", "Middle"])

        await item.save()
        #expect(item.problem == nil)
        #expect(await LatheChapters.read(file).map(\.title) == ["Start", "Middle"])

        item.removeAllChapters()
        await item.save()
        #expect(await LatheChapters.read(file).isEmpty)
    }

    @Test("revert restores the chapters the file had")
    func revertRestores() async throws {
        let directory = try MediaFixtures.temporaryDirectory("editor")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try await chapteredClip(in: directory)

        let item = TagItem()
        await item.open(file)
        item.removeAllChapters()
        #expect(item.hasChanges)
        item.revert()
        #expect(item.chapters.map(\.title) == ["One", "Two"])
        #expect(!item.hasChanges)
    }

    @Test("an image says why it has no chapters")
    func imageExplains() async throws {
        let directory = try MediaFixtures.temporaryDirectory("editor")
        defer { try? FileManager.default.removeItem(at: directory) }
        let image = directory.appendingPathComponent("photo.png")
        let context = try #require(CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let destination = try #require(CGImageDestinationCreateWithURL(
            image as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))

        let item = TagItem()
        await item.open(image)
        #expect(!item.canEditChapters)
        #expect(item.chapterSupport?.reason?.contains("timeline") == true)
        #expect(item.chaptersToWrite(into: image) == nil)
    }

    @Test("a copy written to another folder carries the chapters")
    func batchCopyCarriesChapters() async throws {
        let directory = try MediaFixtures.temporaryDirectory("editor")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try await chapteredClip(in: directory)
        let before = await LatheChapters.read(file)
        let folder = directory.appendingPathComponent("copies", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let batch = TagBatch()
        await batch.add([file])
        let item = try #require(batch.items.first)
        item.chapters[1].title = "Renamed"

        await batch.write(to: .folder(folder), convert: false, settings: OptimizationSettings())

        let copy = folder.appendingPathComponent(file.lastPathComponent)
        #expect(await LatheChapters.read(copy).map(\.title) == ["One", "Renamed"])
        // The original is untouched.
        #expect(await LatheChapters.read(file).map(\.title) == before.map(\.title))
    }

    @Test("a batch write refuses an item with a broken list and says why")
    func batchRefusesInvalid() async throws {
        let directory = try MediaFixtures.temporaryDirectory("editor")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try await chapteredClip(in: directory)

        let batch = TagBatch()
        await batch.add([file])
        let item = try #require(batch.items.first)
        item.chapters[1].start = 0

        await batch.write(to: .inPlace, convert: false, settings: OptimizationSettings())
        #expect(batch.report.contains { $0.contains("Chapter 2") }, "\(batch.report)")
        #expect(await LatheChapters.read(file).map(\.startSeconds) == [0, 3])
    }
}
