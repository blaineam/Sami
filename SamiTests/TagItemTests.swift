import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Testing
import Lathe
import LatheLookup
import LatheMeta
@testable import Sami

/// The tag editor's decisions, without a view.
@MainActor
@Suite("Tag item")
struct TagItemTests {

    /// A real JPEG on disk. An image rather than a video because it can be
    /// made in three lines and still exercises the whole path — open, read,
    /// edit, write, re-read — through a genuine metadata store.
    private func sampleFile(named name: String = "Some.Show.S02E04.1080p.WEB-DL.jpg") throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)

        let context = try #require(CGContext(
            data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    // MARK: - Choosing a match

    @Test("a show found by name is asked about the episode on the form")
    func showMatchAsksForTheEpisode() async throws {
        let url = try sampleFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let model = TagItem()
        await model.open(url)
        let show = MetadataMatch(provider: "tmdb", providerID: "1", title: "Some Show", kind: .tvShow)

        let request = model.detailsRequest(for: show)

        #expect(request.season == 2)
        #expect(request.episode == 4)
        let film = MetadataMatch(provider: "tmdb", providerID: "2", title: "A Film", kind: .movie)
        #expect(model.detailsRequest(for: film).season == nil)
    }

    @Test("what a match does not say is left on the form")
    func partialMatchKeepsFields() async throws {
        let url = try sampleFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let model = TagItem()
        await model.open(url)
        model.creators = "A Director"

        var details = MediaMetadata()
        details.title = "Some Show"
        details.kind = .tvShow
        details.show = ShowInfo(seriesName: "Some Show", network: "A Network")
        model.apply(details)

        #expect(model.season == "2")
        #expect(model.episode == "4")
        #expect(model.creators == "A Director")
        #expect(model.edited.show?.network == "A Network")
    }

    @Test("a match's date and IDs are part of what is saved")
    func matchDateAndIDsAreKept() async throws {
        let url = try sampleFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let model = TagItem()
        await model.open(url)
        let date = Date(timeIntervalSince1970: 1_000_000_000)

        var details = MediaMetadata()
        details.title = "A Film"
        details.kind = .movie
        details.date = date
        details.identifiers = ["tmdb": "2", "imdb": "tt0000002"]
        model.apply(details)

        #expect(model.edited.date == date)
        #expect(model.edited.identifiers["tmdb"] == "2")
        #expect(model.edited.identifiers["imdb"] == "tt0000002")
        #expect(model.edited.show == nil, "a film has no show")

        model.revert()
        #expect(model.edited.date == nil)
        #expect(model.edited.identifiers.isEmpty)
    }

    // MARK: - Opening

    @Test("opening a file reports where its tags live")
    func openReportsStore() async throws {
        let url = try sampleFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let model = TagItem()
        await model.open(url)

        #expect(model.url == url)
        #expect(model.store == .imageProperties)
        // Seeded from the filename, because that is what a lookup has to go on
        // before anyone types anything.
        #expect(model.searchText == "Some.Show.S02E04.1080p.WEB-DL")
    }

    @Test("a file with no tags opens as an empty form, not an error")
    func untaggedFileIsNotAFailure() async throws {
        // A plain name, so nothing is seeded from it — the fixture used to be
        // a release name, which is now parsed and filled in, and this test
        // would then have been asserting the opposite of what it says.
        let url = try sampleFile(named: "Holiday Video.jpg")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let model = TagItem()
        await model.open(url)

        // The most common reason to be in this screen at all.
        #expect(model.problem == nil)
        #expect(model.title.isEmpty)
        #expect(!model.hasChanges)
    }

    @Test("a release name fills in the series and numbering it already contains")
    func releaseNameSeedsTheForm() async throws {
        let url = try sampleFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let model = TagItem()
        await model.open(url)

        // Show.S02E04 carries the two facts hardest to recover any other way.
        // Showing empty boxes next to a filename that says them would be
        // asking the person to retype what the screen already knew.
        #expect(model.seriesName == "Some Show")
        #expect(model.season == "2")
        #expect(model.episode == "4")
        #expect(model.kind == .tvShow)
        // The file does not carry these yet, so there is something to write.
        #expect(model.hasChanges)
    }

    @Test("a show name alone does not make a film an episode")
    func loneShowNameIsStillAFilm() {
        // Some muxers write the title into the show-name atom; a film tagged
        // that way must not become a series of one.
        let film = TagItem()
        film.title = "Belle"
        film.seriesName = "Belle"
        #expect(film.groupKey == TagItem.filmsGroup)

        film.season = "1"
        #expect(film.groupKey == "Belle", "a season number says episode")
        film.season = ""
        film.episode = "3"
        #expect(film.groupKey == "Belle", "an episode number says episode")
        film.episode = ""
        film.kind = .tvShow
        #expect(film.groupKey == "Belle", "the TV Show kind says episode")
    }

    @Test("quotes around a release name's title are not part of the series")
    func quotedReleaseName() async throws {
        let url = try sampleFile(named: "'Some Show' S01E03.jpg")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let model = TagItem()
        await model.open(url)

        #expect(model.seriesName == "Some Show")
        #expect(model.groupKey == "Some Show")
        #expect(TagItem.unquoted("“Some Show”") == "Some Show")
        #expect(TagItem.unquoted("Don't Stop") == "Don't Stop")
    }

    @Test("what the file says beats what its name says")
    func storedTagsWinOverTheFilename() async throws {
        let url = try sampleFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        var stored = MediaMetadata()
        stored.title = "The Real Episode"
        try await LatheMetadata.write(stored, to: url)

        let model = TagItem()
        await model.open(url)

        // A release name is a guess; a tag was put there deliberately.
        #expect(model.title == "The Real Episode")
    }

    @Test("a file that is not a media file says so")
    func unreadableFileReportsAProblem() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("notes.txt")
        try Data("plain text".utf8).write(to: url)

        let model = TagItem()
        await model.open(url)

        #expect(model.store == nil)
        #expect(model.problem != nil)
    }

    // MARK: - Form ↔ metadata

    @Test("blank fields are written as absent, not as empty tags")
    func blankFieldsBecomeNil() async throws {
        let url = try sampleFile(named: "Plain Name.jpg")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let model = TagItem()
        await model.open(url)

        model.title = "   "
        model.summary = ""

        // A tag present and blank reads differently from one never set — some
        // players show an empty title rather than falling back to the filename.
        #expect(model.edited.title == nil)
        #expect(model.edited.summary == nil)
    }

    @Test("a film gets no show, an episode does")
    func showIsOnlySetWhenThereIsOne() async throws {
        let url = try sampleFile(named: "Plain Name.jpg")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let model = TagItem()
        await model.open(url)

        model.title = "A Film"
        #expect(model.edited.show == nil)

        model.seriesName = "A Show"
        model.season = "2"
        model.episode = "4"
        #expect(model.edited.show?.seriesName == "A Show")
        #expect(model.edited.show?.seasonNumber == 2)
        #expect(model.edited.show?.episodeNumber == 4)
    }

    @Test("a season that is not a number is left unset rather than guessed")
    func nonNumericSeasonIsDropped() async throws {
        let url = try sampleFile(named: "Plain Name.jpg")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let model = TagItem()
        await model.open(url)

        model.seriesName = "A Show"
        model.season = "two"

        #expect(model.edited.show?.seasonNumber == nil)
        #expect(model.edited.show?.seriesName == "A Show")
    }

    @Test("creators split on commas and lose their spacing")
    func creatorsAreSplit() async throws {
        let url = try sampleFile(named: "Plain Name.jpg")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let model = TagItem()
        await model.open(url)

        model.creators = "Ada Lovelace,  Grace Hopper ,"

        #expect(model.edited.creators == ["Ada Lovelace", "Grace Hopper"])
    }

    @Test("editing marks the form changed, reverting unmarks it")
    func changeTracking() async throws {
        let url = try sampleFile(named: "Plain Name.jpg")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let model = TagItem()
        await model.open(url)

        #expect(!model.hasChanges)
        model.title = "Something"
        #expect(model.hasChanges)
        model.revert()
        #expect(!model.hasChanges)
        #expect(model.title.isEmpty)
    }

    // MARK: - Writing

    @Test("saving writes the tags into the file itself")
    func saveRoundTrips() async throws {
        let url = try sampleFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let model = TagItem()
        await model.open(url)

        model.title = "The Real Title"
        model.summary = "What it is about."
        await model.save()

        #expect(model.problem == nil)
        #expect(model.saved)

        // Read back through the service, not through the model, so this is the
        // file's own account of itself.
        let reread = try await LatheMetadata.read(url)
        #expect(reread.title == "The Real Title")
        #expect(reread.summary == "What it is about.")
    }

    @Test("after saving there is nothing left to save")
    func saveClearsChanges() async throws {
        let url = try sampleFile(named: "Plain Name.jpg")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let model = TagItem()
        await model.open(url)

        model.title = "Settled"
        await model.save()

        // The form is refilled from what the file now actually says — a store
        // that dropped a field it cannot represent should show that, rather
        // than leaving the form claiming a value the file does not have.
        #expect(!model.hasChanges)
    }

    @Test("a file whose store reports blanks is not permanently unsaved")
    func blankAndAbsentCompareEqual() async throws {
        let url = try sampleFile(named: "Plain Name.jpg")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let model = TagItem()
        await model.open(url)

        model.title = "Written Once"
        await model.save()

        // An image's IPTC block hands back an empty string for fields nobody
        // set, while the form writes a blank field as absent. Compared
        // literally those never match, and the editor claimed unsaved changes
        // forever on a file it had just written — with a Save button that
        // rewrote the container to no effect.
        #expect(model.original?.summary == "" || model.original?.summary == nil)
        #expect(!model.hasChanges)

        // And a real edit is still seen.
        model.summary = "Now it has one"
        #expect(model.hasChanges)
    }

    @Test("the original file survives a save")
    func saveDoesNotDestroyTheFile() async throws {
        let url = try sampleFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let model = TagItem()
        await model.open(url)

        model.title = "Still An Image"
        await model.save()

        // The write builds a new file beside the original and swaps it in, so
        // the image has to still be an image afterwards.
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(CGImageSourceGetCount(source) == 1)
        #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
    }

    // MARK: - Artwork

    @Test("artwork that is not an image is refused")
    func artworkMustBeAnImage() async throws {
        let url = try sampleFile(named: "Plain Name.jpg")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let model = TagItem()
        await model.open(url)

        model.setArtwork(from: Data("not an image".utf8))

        // Refused at the door rather than written and then not shown by any
        // player, which is the failure that is hard to diagnose later.
        #expect(model.artwork == nil)
        #expect(model.problem != nil)
    }

    @Test("artwork is taken from its bytes, not from a claim")
    func artworkIsSniffed() async throws {
        let url = try sampleFile(named: "Plain Name.jpg")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let model = TagItem()
        await model.open(url)

        let jpeg = try Data(contentsOf: try sampleFile())
        model.setArtwork(from: jpeg)

        #expect(model.artwork?.format == .jpeg)
        #expect(model.problem == nil)
        #expect(model.edited.artwork.count == 1)
    }

    // MARK: - Lookup without a key

    @Test("looking up without a key explains how to get one")
    func lookupWithoutKeyIsExplained() async throws {
        // Skipped when the machine running this has a key in its keychain —
        // the alternative is a real network call against the developer's own
        // rate limit, which is not what a unit test is for.
        guard !LatheMetadata.hasAPIKey else { return }

        let url = try sampleFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let model = TagItem()
        await model.open(url)

        await model.lookUpFromFilename()

        #expect(model.candidates.isEmpty)
        #expect(model.problem?.contains("TMDb") == true)
        #expect(!model.hasAPIKey)
    }
}
