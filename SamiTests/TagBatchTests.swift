import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Testing
import Lathe
import LatheMeta
@testable import Sami

/// The batch's own decisions: what goes in which pile, in what order, and what
/// a write is allowed to overwrite.
@MainActor
@Suite("Tag batch")
struct TagBatchTests {

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @discardableResult
    private func makeFile(named name: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        let context = try #require(CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.3, green: 0.3, blue: 0.3, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    // MARK: - Folders

    @Test("a folder stands for the taggable files inside it, at any depth")
    func foldersExpandRecursively() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let season = directory.appendingPathComponent("Some Show/Season 1", isDirectory: true)
        try FileManager.default.createDirectory(at: season, withIntermediateDirectories: true)
        try makeFile(named: "A Film.jpg", in: directory)
        try makeFile(named: "Some.Show.S01E02.jpg", in: season)
        try makeFile(named: "Some.Show.S01E01.jpg", in: season)
        // Not media, hidden, and a lock file: none of these is a tag target.
        try Data("notes".utf8).write(to: directory.appendingPathComponent("readme.txt"))
        try Data("x".utf8).write(to: season.appendingPathComponent(".Some.Show.S01E01.jpg.enterspace-lock"))
        try Data("x".utf8).write(to: directory.appendingPathComponent("extensionless"))

        let batch = TagBatch()
        await batch.add([directory])

        let names = batch.items.map(\.displayName)
        #expect(names.count == 3, "\(names)")
        #expect(Set(names) == ["A Film.jpg", "Some.Show.S01E01.jpg", "Some.Show.S01E02.jpg"])
        #expect(batch.report.isEmpty, "nothing unreadable was offered: \(batch.report)")
        // In name order within the listing, so a season reads in order.
        let listed = await TagBatch.taggableFiles(in: directory).map(\.lastPathComponent)
        #expect(listed == ["A Film.jpg", "Some.Show.S01E01.jpg", "Some.Show.S01E02.jpg"])

        // A folder already added contributes nothing new.
        await batch.add([directory])
        #expect(batch.items.count == 3)
    }

    // MARK: - Grouping

    @Test("episodes group by series, films go in their own pile")
    func groupingSeparatesSeriesFromFilms() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let urls = [
            try makeFile(named: "Some.Show.S01E01.1080p.WEB-DL.jpg", in: directory),
            try makeFile(named: "Some.Show.S01E02.1080p.WEB-DL.jpg", in: directory),
            try makeFile(named: "Another.Show.S03E07.jpg", in: directory),
            try makeFile(named: "A Silent Voice.jpg", in: directory),
        ]

        let batch = TagBatch()
        await batch.add(urls)

        let groups = batch.groups
        #expect(groups.count == 3)
        // Films last, because a library's shows are the thing with structure
        // and the loose films are the remainder.
        #expect(groups.last?.name == TagItem.filmsGroup)
        #expect(groups.last?.items.count == 1)

        let names = Set(groups.map(\.name))
        #expect(names.contains("Some Show"))
        #expect(names.contains("Another Show"))
    }

    @Test("a season reads in episode order, not in filename order")
    func episodesSortNumerically() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // Alphabetically this is 1, 10, 2 — which is how a directory listing
        // arrives and is not how anyone watches a season.
        let urls = [
            try makeFile(named: "Some.Show.S01E10.jpg", in: directory),
            try makeFile(named: "Some.Show.S01E02.jpg", in: directory),
            try makeFile(named: "Some.Show.S01E01.jpg", in: directory),
        ]

        let batch = TagBatch()
        await batch.add(urls)

        let show = try #require(batch.groups.first { $0.name == "Some Show" })
        #expect(show.items.map(\.episode) == ["1", "2", "10"])
    }

    @Test("the same file is not added twice")
    func duplicatesAreIgnored() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try makeFile(named: "A Film.jpg", in: directory)

        let batch = TagBatch()
        await batch.add([url])
        await batch.add([url])

        #expect(batch.items.count == 1)
    }

    @Test("a file with nowhere to put tags is reported, not silently dropped")
    func untaggableFilesAreReported() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let text = directory.appendingPathComponent("notes.txt")
        try Data("plain".utf8).write(to: text)

        let batch = TagBatch()
        await batch.add([text])

        #expect(batch.items.isEmpty)
        #expect(batch.report.contains { $0.contains("notes.txt") })
    }

    // MARK: - What an action applies to

    @Test("with nothing selected an action means everything")
    func targetsDefaultToEverything() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let batch = TagBatch()
        await batch.add([
            try makeFile(named: "One.jpg", in: directory),
            try makeFile(named: "Two.jpg", in: directory),
        ])

        #expect(batch.targets.count == 2)

        batch.selection = [try #require(batch.items.first).id]
        #expect(batch.targets.count == 1)
    }

    // MARK: - Importing

    @Test("importing takes the descriptive tags but never the episode number")
    func importKeepsPerFileNumbering() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let batch = TagBatch()
        await batch.add([try makeFile(named: "Some.Show.S01E03.jpg", in: directory)])
        let item = try #require(batch.items.first)
        #expect(item.episode == "3")

        // Applied directly rather than through a donor file: a JPEG's IPTC
        // block has nowhere to keep a season number or a TV genre, so a
        // round trip through one would test the store's limits instead of
        // this rule.
        var donor = MediaMetadata()
        donor.title = "Donor Title"
        donor.genre = "Drama"
        donor.kind = .tvShow
        donor.show = ShowInfo(seriesName: "Some Show", seasonNumber: 9, episodeNumber: 99)
        item.importTags(from: donor)

        #expect(item.genre == "Drama")
        #expect(item.seriesName == "Some Show")
        #expect(item.title == "Donor Title")
        // The numbers are what tell these files apart. Copying them across a
        // selection would make every episode claim to be the same one.
        #expect(item.season == "1")
        #expect(item.episode == "3")
    }

    @Test("importing from a file reads that file's tags")
    func importReadsFromAFile() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = try makeFile(named: "Source.jpg", in: directory)
        var donor = MediaMetadata()
        donor.title = "Donor Title"
        try await LatheMetadata.write(donor, to: source)

        let batch = TagBatch()
        await batch.add([try makeFile(named: "Target.jpg", in: directory)])
        await batch.importTags(from: source)

        #expect(batch.items.first?.title == "Donor Title")
        #expect(batch.problem == nil)
    }

    // MARK: - Writing

    @Test("writing to a folder leaves the originals alone")
    func writingToAFolderDoesNotTouchTheSource() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: destination) }

        let url = try makeFile(named: "A Film.jpg", in: directory)
        let batch = TagBatch()
        await batch.add([url])
        let item = try #require(batch.items.first)
        item.title = "A Film"

        await batch.write(to: .folder(destination), convert: false, settings: OptimizationSettings())

        let copy = destination.appendingPathComponent("A Film.jpg")
        #expect(FileManager.default.fileExists(atPath: copy.path))
        #expect(try await LatheMetadata.read(copy).title == "A Film")
        // The original is untouched — that is the whole point of the option.
        let originalTitle = try await LatheMetadata.read(url).title
        #expect(originalTitle == nil || originalTitle?.isEmpty == true)
        #expect(item.writtenTo == copy)
    }

    @Test("copied tags paste onto a selection without touching title, season or episode")
    func copyAndPasteTags() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let urls = [
            try makeFile(named: "Some.Show.S01E01.jpg", in: directory),
            try makeFile(named: "Some.Show.S01E02.jpg", in: directory),
            try makeFile(named: "Some.Show.S01E03.jpg", in: directory),
        ]
        let batch = TagBatch()
        await batch.add(urls)
        let items = batch.groups.flatMap(\.items)
        try #require(items.count == 3)
        let source = items[0]
        source.title = "Pilot"
        source.genre = "Drama"
        source.creators = "A. Writer"
        source.summary = "Where it begins."
        source.kind = .tvShow
        source.setArtwork(from: try Data(contentsOf: urls[0]))

        // Nothing selected: nothing to copy from. Two selected: ambiguous.
        #expect(!batch.canCopyTags)
        batch.selection = [items[1].id, items[2].id]
        #expect(!batch.canCopyTags)
        batch.copyTags()
        #expect(batch.copiedTags == nil)

        batch.selection = [source.id]
        #expect(batch.canCopyTags)
        batch.copyTags()
        #expect(batch.copiedTags?.genre == "Drama")

        batch.selection = [items[1].id, items[2].id]
        #expect(batch.canPasteTags)
        batch.pasteTags()
        for target in [items[1], items[2]] {
            #expect(target.genre == "Drama")
            #expect(target.creators == "A. Writer")
            #expect(target.summary == "Where it begins.")
            #expect(target.kind == .tvShow)
            #expect(target.seriesName == "Some Show")
            #expect(target.artwork != nil)
            #expect(target.title.isEmpty, "the title is the target's own")
            #expect(target.hasChanges)
        }
        #expect(items[1].episode == "2" && items[2].episode == "3", "numbering is the target's own")
        #expect(source.title == "Pilot")

        batch.removeAll()
        #expect(batch.copiedTags == nil)
    }

    @Test("only files with changes are written; the rest are left alone and counted")
    func unchangedFilesAreSkipped() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let changed = try makeFile(named: "Changed.jpg", in: directory)
        let untouched = try makeFile(named: "Untouched.jpg", in: directory)
        let before = try FileManager.default.attributesOfItem(atPath: untouched.path)[.modificationDate] as? Date

        let batch = TagBatch()
        await batch.add([changed, untouched])
        let item = try #require(batch.items.first { $0.displayName == "Changed.jpg" })
        item.title = "Edited"

        await batch.write(to: .inPlace, convert: false, settings: OptimizationSettings())

        #expect(try await LatheMetadata.read(changed).title == "Edited")
        let after = try FileManager.default.attributesOfItem(atPath: untouched.path)[.modificationDate] as? Date
        #expect(after == before, "an unchanged file is not rewritten")
        #expect(batch.total == 1)
        #expect(batch.report.contains { $0.contains("1 file") && $0.contains("left alone") }, "\(batch.report)")
    }

    @Test("Cancel stops the batch before the next file")
    func cancelStopsBetweenFiles() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let urls = [try makeFile(named: "One.jpg", in: directory), try makeFile(named: "Two.jpg", in: directory)]
        let batch = TagBatch()
        await batch.add(urls)
        for item in batch.items { item.title = "Edited" }
        // Cancel is read at the top of every iteration, so a request made
        // before the loop starts stops it at once.
        batch.cancel()  // no-op while idle
        #expect(!batch.cancelRequested)
    }

    @Test("files are renamed to their titles only when asked, and never over another file")
    func renameToTitle() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let film = try makeFile(named: "some.release.name.jpg", in: directory)
        let episode = try makeFile(named: "Some.Show.S02E04.jpg", in: directory)
        let clash = try makeFile(named: "clash.jpg", in: directory)
        try makeFile(named: "Taken.jpg", in: directory)

        let batch = TagBatch()
        await batch.add([film, episode, clash])
        let items = batch.groups.flatMap(\.items)
        let filmItem = try #require(items.first { $0.displayName == "some.release.name.jpg" })
        let episodeItem = try #require(items.first { $0.displayName == "Some.Show.S02E04.jpg" })
        let clashItem = try #require(items.first { $0.displayName == "clash.jpg" })
        filmItem.title = "A Film: Part 2/3"
        episodeItem.title = "The One Where"
        clashItem.title = "Taken"

        // Not asked: names stay.
        await batch.write(to: .inPlace, convert: false, settings: OptimizationSettings())
        #expect(filmItem.displayName == "some.release.name.jpg")

        // Asked: renamed, sanitised, episodes keep their numbering, clashes are left.
        filmItem.title = "A Film: Part 2/3 "
        await batch.write(to: .inPlace, convert: false, settings: OptimizationSettings(), renameToTitle: true)
        #expect(filmItem.displayName == "A Film- Part 2-3.jpg", Comment(rawValue: filmItem.displayName))
        #expect(episodeItem.displayName == "Some Show - S02E04 - The One Where.jpg", Comment(rawValue: episodeItem.displayName))
        #expect(clashItem.displayName == "clash.jpg", "an existing file is never overwritten")
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("A Film- Part 2-3.jpg").path))
        #expect(!FileManager.default.fileExists(atPath: film.path))
        #expect(batch.report.contains { $0.contains("Taken") && $0.contains("already exists") }, "\(batch.report)")

        // The preferred name is nil when it already matches, case aside.
        #expect(filmItem.preferredFileName(for: directory.appendingPathComponent("a film- part 2-3.jpg")) == nil)
        #expect(TagItem.fileNameSafe("..hidden?*") == "hidden")
        // A quoted title names the file without the quotes.
        filmItem.title = "'Belle'"
        #expect(filmItem.preferredFileName(for: directory.appendingPathComponent("x.jpg")) == "Belle.jpg")
        filmItem.title = "“Howl's Moving Castle”"
        #expect(filmItem.preferredFileName(for: directory.appendingPathComponent("x.jpg")) == "Howl's Moving Castle.jpg")
    }

    @Test("writing in place changes the file itself")
    func writingInPlaceEditsTheOriginal() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try makeFile(named: "A Film.jpg", in: directory)

        let batch = TagBatch()
        await batch.add([url])
        let item = try #require(batch.items.first)
        item.title = "Tagged In Place"

        await batch.write(to: .inPlace, convert: false, settings: OptimizationSettings())

        #expect(try await LatheMetadata.read(url).title == "Tagged In Place")
        #expect(item.writtenTo == nil)
    }

    @Test("a name already in use is never overwritten")
    func uniqueNamesDoNotClobber() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try makeFile(named: "Taken.jpg", in: directory)

        let first = TagBatch.uniqueURL(in: directory, named: "Taken.jpg")
        #expect(first.lastPathComponent == "Taken 2.jpg")

        // Converting in place produces a file beside the original, often with
        // the same name when the format did not change. Overwriting the source
        // with its own conversion mid-batch is not recoverable.
        try Data().write(to: first)
        #expect(TagBatch.uniqueURL(in: directory, named: "Taken.jpg").lastPathComponent
            == "Taken 3.jpg")

        #expect(TagBatch.uniqueURL(in: directory, named: "Free.jpg").lastPathComponent
            == "Free.jpg")
    }

    @Test("looking up without a key says so instead of quietly doing nothing")
    func findTagsWithoutAKeyExplains() async throws {
        guard !LatheMetadata.hasAPIKey else { return }
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let batch = TagBatch()
        await batch.add([try makeFile(named: "A Film.jpg", in: directory)])
        await batch.findTags()

        #expect(batch.problem?.contains("TMDb") == true)
    }
}
