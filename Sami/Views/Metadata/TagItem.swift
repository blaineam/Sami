import Foundation
import CoreGraphics
import Observation
import Lathe
import LatheLookup
import LatheMeta
import LatheCore

/// The state behind the tag editor.
///
/// Separated from the view because almost none of this is layout: it is a file,
/// what that file currently says, a set of candidate answers from a provider,
/// and an edited copy that has not been written yet. The view renders those;
/// the decisions live here where they can be tested without one.
///
/// # Nothing is written until asked
///
/// The service's `apply` fetches a match and writes it in a single step, which
/// is right for a batch and wrong for a person sitting in front of a list of
/// guesses. Choosing a candidate here fills the form and stops. The file is
/// untouched until ``save()``.
@MainActor
@Observable
final class TagItem: Identifiable {

    let id = UUID()

    // MARK: - The file

    private(set) var url: URL?

    /// What the filename claims, parsed once when the file is opened.
    ///
    /// The basis for both the automatic lookup and the grouping, and worth
    /// keeping rather than re-deriving: a release name is parsed the same way
    /// every time, and the grid re-reads the grouping constantly.
    private(set) var parsed: LookupQuery?

    var displayName: String { url?.lastPathComponent ?? "" }

    /// Which pile this file belongs in.
    ///
    /// The series name when the filename gave up an episode marker, otherwise
    /// the single films pile. Taken from the filename rather than from the
    /// file's existing tags because the usual case is a download that has no
    /// tags at all — that is the reason to be here.
    var groupKey: String {
        if let series = seriesName.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
           isEpisode {
            return series
        }
        if let parsed, case .episode = parsed.kind {
            return Self.unquoted(parsed.title)
        }
        return TagItem.filmsGroup
    }

    /// Whether the show name on this file means an episode of something.
    ///
    /// A film can carry a show-name atom: some muxers write the title into
    /// it, and a few films in any library turn up with `tvsh` set to their
    /// own name. Taken at face value, each became a series of one. A show
    /// name counts only with something else that says episode — a season
    /// or episode number, or the TV Show kind.
    private var isEpisode: Bool {
        kind == .tvShow
            || !season.trimmingCharacters(in: .whitespaces).isEmpty
            || !episode.trimmingCharacters(in: .whitespaces).isEmpty
    }

    static let filmsGroup = "Films"

    /// A title parsed from a filename, without the quotes around it.
    ///
    /// Release names often quote the title — `'A Show' S01E01` — and the
    /// quotes are punctuation around the name, not part of it. Left in, they
    /// split a series into a quoted and an unquoted group and go into the
    /// search as literal characters.
    static func unquoted(_ title: String) -> String {
        title.trimmingCharacters(in: CharacterSet(charactersIn: "'\"‘’“”`").union(.whitespaces))
    }

    /// Where this file is in the process, for the grid to show at a glance.
    enum Status: Equatable {
        case untagged
        case edited
        case written
        case failed(String)
    }

    var status: Status {
        if let problem { return .failed(problem) }
        if hasChanges { return .edited }
        if saved { return .written }
        // A file that already carries a title is not untagged, whoever put it
        // there.
        return (original?.title?.isEmpty == false) ? .written : .untagged
    }

    /// Where the tags live in this particular file — atoms, ID3, EXIF, PDF
    /// attributes. Shown because it explains why some fields are missing: a
    /// PDF has no season number and an MP3 has no `stik`.
    private(set) var store: MetadataStore?

    /// What the file said when it was opened, kept so the editor can show
    /// whether anything has actually changed.
    private(set) var original: MediaMetadata?

    /// What the chosen match said, until it is saved or undone. The form has
    /// no boxes for a release date or a database ID, so these come from here.
    private(set) var matched: MediaMetadata?

    // MARK: - The edited copy

    var title = ""
    var seriesName = ""
    var season = ""
    var episode = ""
    var summary = ""
    var longDescription = ""
    var genre = ""
    var creators = ""
    var kind: MediaKind?
    var artwork: Artwork? {
        didSet { refreshArtworkThumbnail() }
    }

    /// A small decoded copy of `artwork` for the grid and the inspector.
    ///
    /// Decoding the cover from its bytes in a view body ran on the main
    /// thread, for every card on screen, on every update — and a film's
    /// embedded cover can be ten megabytes. With two hundred films loading,
    /// the interface spent more than half its time decoding covers it had
    /// already decoded, which is what the beachball was. Decoded once per
    /// change, off the main thread, at thumbnail size.
    private(set) var artworkThumbnail: CGImage?

    private func refreshArtworkThumbnail() {
        guard let data = artwork?.data else { artworkThumbnail = nil; return }
        let generation = artworkGeneration &+ 1
        artworkGeneration = generation
        Task { [weak self] in
            let image = await Thumbnailer.cgImage(from: data, maxPixel: 480)
            guard let self, self.artworkGeneration == generation else { return }
            self.artworkThumbnail = image
        }
    }
    @ObservationIgnored private var artworkGeneration = 0

    // MARK: - Chapters

    /// Whether this file can have chapters, and why not. Nil until opened.
    private(set) var chapterSupport: LatheChapters.Support?

    /// The file's length, which is what chapter times are checked against.
    private(set) var duration: Double?

    /// The chapters the file had when it was opened.
    private(set) var originalChapters: [ChapterDraft] = []

    /// The chapters as edited. Written with the tags, not on their own.
    var chapters: [ChapterDraft] = []

    var canEditChapters: Bool { chapterSupport?.isSupported == true }

    /// What is wrong with the edited list. A save is refused while this is
    /// not empty — writing a chapter past the end of the file produces a list
    /// a player shows and cannot seek to.
    var chapterIssues: [ChapterList.Issue] {
        ChapterList.issues(in: chapters, duration: duration)
    }

    var chaptersChanged: Bool {
        chapters.count != originalChapters.count
            || zip(chapters, originalChapters).contains { !$0.sameContent(as: $1) }
    }

    // MARK: - Lookup

    var searchText = ""
    private(set) var candidates: [MetadataMatch] = []
    private(set) var thumbnails: [String: Data] = [:]
    private(set) var selectedCandidate: MetadataMatch?

    // MARK: - Progress

    private(set) var isLoading = false
    private(set) var isSearching = false
    private(set) var isSaving = false

    /// Where the save has got to, while `isSaving`; nil otherwise.
    private(set) var saveProgress: LatheMetadata.WriteProgress?

    /// For a write the batch runs on this item's behalf (into a copy).
    func noteSaveProgress(_ stage: LatheMetadata.WriteProgress?) {
        saveProgress = stage
    }
    private(set) var problem: String?
    private(set) var saved = false

    var hasAPIKey: Bool { LatheMetadata.hasAPIKey }

    /// Whether the form differs from what the file says. Drives the save
    /// button, so that pressing it always does something.
    var hasChanges: Bool {
        guard let original else { return false }
        return chaptersChanged || Self.normalized(edited) != Self.normalized(original)
    }

    /// Metadata with blank strings treated as absent.
    ///
    /// Only for comparison, never for writing. An image's IPTC block hands
    /// back an empty string for fields nobody set — a JPEG with no caption
    /// reads as `summary: ""`, not `nil` — while the form turns a blank field
    /// into `nil` on the way out. Compared literally, those never match, and
    /// the editor would report unsaved changes forever on a file nobody had
    /// touched, with a Save button that rewrote the file to no effect.
    ///
    /// The person sees an empty field either way, so for "has anything
    /// changed" the two are the same thing.
    private static func normalized(_ metadata: MediaMetadata) -> MediaMetadata {
        var copy = metadata
        copy.title = blankToNil(copy.title)
        copy.summary = blankToNil(copy.summary)
        copy.longDescription = blankToNil(copy.longDescription)
        copy.genre = blankToNil(copy.genre)
        copy.comment = blankToNil(copy.comment)
        copy.copyrightNotice = blankToNil(copy.copyrightNotice)

        if var show = copy.show {
            show.seriesName = blankToNil(show.seriesName)
            show.episodeID = blankToNil(show.episodeID)
            show.network = blankToNil(show.network)
            let empty = show.seriesName == nil && show.seasonNumber == nil
                && show.episodeNumber == nil && show.episodeID == nil && show.network == nil
            copy.show = empty ? nil : show
        }
        return copy
    }

    private static func blankToNil(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return text
    }

    // MARK: - Opening

    func open(_ fileURL: URL) async {
        isLoading = true
        problem = nil
        saved = false
        candidates = []
        thumbnails = [:]
        selectedCandidate = nil
        defer { isLoading = false }

        url = fileURL
        matched = nil
        let name = fileURL.deletingPathExtension().lastPathComponent
        searchText = name
        parsed = MediaTitleParser().parse(name)

        // Detected separately from reading, because it answers a different
        // question: a file with no tags at all still has a store, and saying
        // so is more useful than an empty form with no explanation.
        //
        // Awaited rather than called directly: it reads the file's first bytes,
        // and this model is main-actor isolated, so calling the synchronous
        // form froze the whole application for as long as a network mount took
        // to answer.
        store = await LatheMetadata.store(of: fileURL)
        await loadChapters(from: fileURL)

        do {
            let metadata = try await LatheMetadata.read(fileURL)
            original = metadata
            fill(from: metadata)
            seedFromFilename()
        } catch {
            // A file with nothing in it is not a failure — it is the most
            // common reason to be here.
            original = MediaMetadata()
            fill(from: MediaMetadata())
            seedFromFilename()
            if store == nil {
                problem = error.localizedDescription
            }
        }
    }

    /// Fills the series and numbering from what the filename said, where the
    /// file itself said nothing.
    ///
    /// `Show.S02E04.1080p.WEB-DL` already contains the two facts hardest to
    /// recover any other way, and a screen that parsed them and then showed
    /// empty boxes would be asking the person to retype what it already knew.
    ///
    /// Only into empty fields: what the file says wins, because it was put
    /// there deliberately and a release name is a guess.
    ///
    /// This does count as an unsaved change, which is correct — the file does
    /// not carry these tags yet, and writing is exactly what would give them
    /// to it.
    private func seedFromFilename() {
        guard let parsed, case .episode(let season, let episode) = parsed.kind else { return }
        if seriesName.isEmpty { seriesName = Self.unquoted(parsed.title) }
        if self.season.isEmpty, let season { self.season = String(season) }
        if self.episode.isEmpty, let episode { self.episode = String(episode) }
        if kind == nil { kind = .tvShow }
    }

    /// Said when a drop could only be taken as a copy.
    func reportDropNotInPlace() {
        problem = String(localized: "That file could only be read as a copy, so tagging it would change nothing. Use Choose File instead.")
    }

    func close() {
        url = nil
        store = nil
        chapterSupport = nil
        duration = nil
        originalChapters = []
        chapters = []
        original = nil
        matched = nil
        candidates = []
        thumbnails = [:]
        selectedCandidate = nil
        problem = nil
        saved = false
        fill(from: MediaMetadata())
    }

    // MARK: - Looking up

    /// Candidates for the filename, which is what there is to go on before
    /// anyone has typed anything.
    func lookUpFromFilename() async {
        guard let url else { return }
        await runSearch { try await LatheMetadata.candidates(for: url) }
    }

    /// Candidates for what the user typed, for when the filename was no help.
    func lookUp(kind searchKind: LookupQuery.Kind) async {
        let text = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        await runSearch { try await LatheMetadata.search(text, kind: searchKind) }
    }

    private func runSearch(_ work: () async throws -> [MetadataMatch]) async {
        isSearching = true
        problem = nil
        selectedCandidate = nil
        defer { isSearching = false }

        do {
            candidates = try await work()
            if candidates.isEmpty {
                problem = String(localized: "Nothing matched. Try editing the search text.")
            }
            await loadThumbnails()
        } catch {
            candidates = []
            problem = error.localizedDescription
        }
    }

    private func loadThumbnails() async {
        // Serially rather than in a group: every poster is a request against
        // the user's own rate limit, and they are decoration for a list that
        // is already on screen. All of them, though — the list used to stop
        // at ten and the rest sat blank until chosen.
        for match in candidates where thumbnails[match.id] == nil {
            await loadThumbnail(for: match)
        }
    }

    /// Fetches one candidate's poster, once. Rows ask for theirs as they
    /// appear, so a long list fills in whichever order it is read.
    func loadThumbnail(for match: MetadataMatch) async {
        guard thumbnails[match.id] == nil, !thumbnailsInFlight.contains(match.id) else { return }
        thumbnailsInFlight.insert(match.id)
        defer { thumbnailsInFlight.remove(match.id) }
        if let data = await LatheMetadata.thumbnail(for: match) {
            thumbnails[match.id] = data
        }
    }
    @ObservationIgnored private var thumbnailsInFlight: Set<String> = []

    /// Fills the form from a candidate. Writes nothing.
    func choose(_ match: MetadataMatch) async {
        isLoading = true
        problem = nil
        defer { isLoading = false }

        do {
            let details = try await LatheMetadata.details(for: detailsRequest(for: match))
            selectedCandidate = match
            apply(details)
        } catch {
            problem = error.localizedDescription
        }
    }

    /// A search for a show by name finds the show, not an episode. The
    /// season and episode on the form say which episode to ask about.
    func detailsRequest(for match: MetadataMatch) -> MetadataMatch {
        guard match.kind == .tvShow, match.season == nil || match.episode == nil,
              let season = Int(self.season.trimmingCharacters(in: .whitespaces)),
              let episode = Int(self.episode.trimmingCharacters(in: .whitespaces))
        else { return match }
        var request = match
        request.season = season
        request.episode = episode
        return request
    }

    /// Takes a match's details into the form. What the match does not say is
    /// left as it was: a database has no creators for an episode, and show
    /// details carry no episode number. A film does clear the show fields.
    func apply(_ details: MediaMetadata) {
        matched = details
        if let value = details.title { title = value }
        if let value = details.summary { summary = value }
        if let value = details.longDescription { longDescription = value }
        if let value = details.genre { genre = value }
        if !details.creators.isEmpty { creators = details.creators.joined(separator: ", ") }
        if let value = details.kind { kind = value }
        if let art = details.artwork.first { artwork = art }
        if details.kind == .movie {
            seriesName = ""
            season = ""
            episode = ""
        } else {
            if let value = details.show?.seriesName { seriesName = value }
            if let value = details.show?.seasonNumber { season = String(value) }
            if let value = details.show?.episodeNumber { episode = String(value) }
        }
        saved = false
    }

    // MARK: - Doing it automatically

    /// Looks the file up and takes the best answer, without asking.
    ///
    /// For a batch, where stopping on every file to choose defeats the point.
    /// The chosen match is still recorded, so the grid can show what it picked
    /// and the inspector can show the alternatives — automatic is not the same
    /// as unaccountable.
    ///
    /// - Parameter seriesMatch: a series already identified for this file's
    ///   group. Passing it keeps every episode of a show on the same series —
    ///   searching per episode can land on a remake or a regional variant for
    ///   one file and not the next — and spends one request instead of one per
    ///   file.
    func autoTag(seriesMatch: MetadataMatch? = nil) async {
        await lookUpAndFill(seriesMatch: seriesMatch)
        // No match, or a match with no poster: for a video, the file's own
        // best frame beats a blank cover.
        if artwork == nil, canGrabFrame {
            await useFrameAsArtwork()
        }
    }

    private func lookUpAndFill(seriesMatch: MetadataMatch?) async {
        guard let url else { return }

        if let seriesMatch, let parsed, case .episode(let season, let episode) = parsed.kind {
            var match = seriesMatch
            match.season = season
            match.episode = episode
            await choose(match)
            return
        }

        await runSearch { try await LatheMetadata.candidates(for: url) }
        guard let best = candidates.first else { return }
        await choose(best)
    }

    /// The series this file belongs to, identified once for a whole group.
    func identifySeries() async throws -> MetadataMatch? {
        guard let parsed, case .episode = parsed.kind else { return nil }
        return try await LatheMetadata
            .search(Self.unquoted(parsed.title), kind: parsed.kind)
            .first { $0.kind == .tvShow }
    }

    /// Takes the descriptive fields from another file's tags.
    ///
    /// Season and episode numbers are deliberately not among them: they are
    /// what distinguishes the files from each other, and copying them across a
    /// selection would make every episode claim to be the same one.
    func importTags(from metadata: MediaMetadata) {
        if let value = metadata.title { title = value }
        pasteTags(from: metadata)
    }

    /// Takes the shared, descriptive tags from `metadata` and leaves the
    /// fields that make this file its own — title, season and episode —
    /// as they are.
    ///
    /// Copying one well-tagged file onto the rest of a folder is how a
    /// baseline gets set: the cover, genre, creators, kind, show name and
    /// summaries are usually the same across a season or a set, and the
    /// title and numbering never are.
    func pasteTags(from metadata: MediaMetadata) {
        if let value = metadata.summary { summary = value }
        if let value = metadata.longDescription { longDescription = value }
        if let value = metadata.genre { genre = value }
        if !metadata.creators.isEmpty { creators = metadata.creators.joined(separator: ", ") }
        if let value = metadata.kind { kind = value }
        if let value = metadata.show?.seriesName { seriesName = value }
        if let art = metadata.artwork.first { artwork = art }
        saved = false
    }

    // MARK: - Saving

    func save() async {
        guard let url else { return }
        if let issue = chapterIssues.first {
            problem = issue.message
            return
        }
        isSaving = true
        problem = nil
        saveProgress = .writingInPlace(fraction: 0)
        defer { isSaving = false; saveProgress = nil }

        do {
            let metadata = edited
            try await LatheMetadata.write(
                metadata, to: url, chapters: chaptersToWrite(into: url),
                chaptersChanged: chaptersChanged,
                progress: { stage in
                    Task { @MainActor in self.saveProgress = stage }
                })
            // Re-read rather than assume: a store drops fields it cannot
            // represent — an MP3 has nowhere to put a season number — and the
            // form should show what the file now actually says, not what was
            // sent to it.
            let written = (try? await LatheMetadata.read(url)) ?? metadata
            original = written
            matched = nil
            fill(from: written)
            await loadChapters(from: url)
            saved = true
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Records that these tags went into a different file — a copy, or a
    /// conversion — rather than into this item's own.
    ///
    /// The item keeps pointing at the original, which is still on disk and
    /// still says what it always did. What changed is that there is now a
    /// tagged file elsewhere, and claiming this one was written would be a
    /// lie the next save would act on.
    func markWritten(to target: URL) {
        saveProgress = nil
        writtenTo = target
        saved = true
        problem = nil
    }

    func reportFailure(_ text: String) {
        problem = text
        saved = false
    }

    // MARK: - Naming

    /// The file name the edited tags call for, or nil when the file already
    /// has it or there is no title to name it after.
    ///
    /// A film is named by its title. An episode keeps the series and the
    /// numbering in front of the title, because the grid groups files by
    /// what their names say and a bare episode title would lose its season
    /// on the next load. Characters a file name cannot carry are replaced.
    /// Compared case-insensitively, so a file that differs only in case is
    /// left alone rather than renamed to itself.
    func preferredFileName(for url: URL) -> String? {
        // Quotes around a title are punctuation from a release name that
        // found its way into the tag ('Belle'), not part of the name.
        let cleanTitle = Self.fileNameSafe(Self.unquoted(title))
        guard !cleanTitle.isEmpty else { return nil }
        var stem = cleanTitle
        var series = Self.fileNameSafe(Self.unquoted(seriesName))
        var seasonNumber = Int(season.trimmingCharacters(in: .whitespaces))
        var episodeNumber = Int(episode.trimmingCharacters(in: .whitespaces))
        // A store that cannot hold show fields (an image's, say) hands them
        // back empty after a write; the file name still says which episode
        // this is, so that is used for what the tags no longer carry.
        if series.isEmpty || episodeNumber == nil,
           let parsed, case .episode(let parsedSeason, let parsedEpisode) = parsed.kind {
            if series.isEmpty { series = Self.fileNameSafe(Self.unquoted(parsed.title)) }
            if episodeNumber == nil { episodeNumber = parsedEpisode }
            if seasonNumber == nil { seasonNumber = parsedSeason }
        }
        if !series.isEmpty, let episodeNumber {
            let marker = seasonNumber.map { String(format: "S%02dE%02d", $0, episodeNumber) }
                ?? String(format: "E%02d", episodeNumber)
            stem = "\(series) - \(marker) - \(cleanTitle)"
        }
        let ext = url.pathExtension
        let name = ext.isEmpty ? stem : "\(stem).\(ext)"
        return name.caseInsensitiveCompare(url.lastPathComponent) == .orderedSame ? nil : name
    }

    /// `text` with the characters a file name cannot hold replaced, and
    /// leading dots removed so the file does not become hidden.
    static func fileNameSafe(_ text: String) -> String {
        var cleaned = text.map { ch -> Character in
            switch ch {
            case "/", ":": return "-"
            case "\\", "?", "*", "\"", "<", ">", "|": return " "
            default: return ch
            }
        }.map(String.init).joined()
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        cleaned = cleaned.replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespaces)
        return String(cleaned.prefix(200))
    }

    /// The file this item stands for has moved.
    func noteRenamed(to url: URL) {
        if writtenTo == self.url || writtenTo == nil { self.url = url } else { writtenTo = url }
    }

    /// Where a copy or conversion of this file was written, if anywhere.
    private(set) var writtenTo: URL?

    func revert() {
        guard let original else { return }
        matched = nil
        fill(from: original)
        chapters = originalChapters
        selectedCandidate = nil
        saved = false
    }

    // MARK: - Form ↔ model

    /// The form as metadata. Empty strings become nil rather than empty
    /// values: a tag written as "" is a tag that is present and blank, which
    /// reads differently from one that was never set.
    var edited: MediaMetadata {
        var metadata = original ?? MediaMetadata()
        metadata.title = trimmedOrNil(title)
        metadata.summary = trimmedOrNil(summary)
        metadata.longDescription = trimmedOrNil(longDescription)
        metadata.genre = trimmedOrNil(genre)
        metadata.kind = kind
        metadata.creators = creators
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        var episodeID = original?.show?.episodeID
        var network = original?.show?.network
        let episodeNumber = Int(episode.trimmingCharacters(in: .whitespaces))
        if let matched {
            if let date = matched.date { metadata.date = date }
            if !matched.identifiers.isEmpty {
                // The old match's IDs go together, so none is left pointing
                // at a different title.
                metadata.identifiers["tmdb"] = nil
                metadata.identifiers["imdb"] = nil
                metadata.identifiers.merge(matched.identifiers) { _, new in new }
            }
            if matched.kind == .movie {
                episodeID = nil
                network = nil
            } else {
                network = matched.show?.network ?? network
                // The match's episode ID stands only for its own episode.
                if let id = matched.show?.episodeID {
                    episodeID = matched.show?.episodeNumber == episodeNumber ? id : nil
                }
            }
        }

        let show = ShowInfo(
            seriesName: trimmedOrNil(seriesName),
            seasonNumber: Int(season.trimmingCharacters(in: .whitespaces)),
            episodeNumber: episodeNumber,
            episodeID: episodeID,
            network: network)
        // An entirely empty ShowInfo is not the same as no show at all — the
        // second is what a film should have.
        metadata.show = (show.seriesName == nil && show.seasonNumber == nil
            && show.episodeNumber == nil && show.episodeID == nil && show.network == nil)
            ? nil : show

        metadata.artwork = artwork.map { [$0] } ?? []
        return metadata
    }

    private func fill(from metadata: MediaMetadata) {
        title = metadata.title ?? ""
        seriesName = metadata.show?.seriesName ?? ""
        season = metadata.show?.seasonNumber.map(String.init) ?? ""
        episode = metadata.show?.episodeNumber.map(String.init) ?? ""
        summary = metadata.summary ?? ""
        longDescription = metadata.longDescription ?? ""
        genre = metadata.genre ?? ""
        creators = metadata.creators.joined(separator: ", ")
        kind = metadata.kind
        artwork = metadata.artwork.first
    }

    private func trimmedOrNil(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Chapters

    /// Reads what the file can hold and what it holds.
    ///
    /// Supported only when the name says MP4-family *and* the bytes agree:
    /// a `.mp4` that is really something else has no atoms to hang a chapter
    /// track on.
    private func loadChapters(from fileURL: URL) async {
        var support = LatheChapters.support(for: fileURL)
        if support.isSupported, store != .iTunesAtoms {
            support = .unsupported(reason: String(localized: "This file's name says MP4 but its contents don't, so chapters can't be written into it."))
        }
        chapterSupport = support
        guard support.isSupported else {
            duration = nil
            originalChapters = []
            chapters = []
            return
        }
        duration = await LatheChapters.duration(of: fileURL)
        originalChapters = await LatheChapters.read(fileURL).map(ChapterDraft.init)
        chapters = originalChapters
    }

    /// The chapter list a write into `target` should carry, or nil to leave
    /// chapters alone.
    ///
    /// Sent whenever the file has or will have chapters — not only when they
    /// were edited — because the tag write is a container rewrite and does
    /// not reliably keep them. Measured, not assumed: Lathe 0.9.4's
    /// passthrough export keeps a `.mov`'s or `.m4v`'s chapter track and
    /// drops an `.mp4`'s, so before this a title fix on an MP4 silently
    /// deleted its chapters. `tagOnlySaveKeepsChapters` guards it.
    func chaptersToWrite(into target: URL) -> [Chapter]? {
        guard canEditChapters, LatheChapters.support(for: target).isSupported,
              chaptersChanged || !originalChapters.isEmpty
        else { return nil }
        return ChapterList.chapters(from: chapters, duration: duration)
    }

    func addChapter() {
        let start = ChapterList.nextStart(after: chapters, duration: duration)
        chapters.append(ChapterDraft(start: start, title: String(localized: "Chapter \(chapters.count + 1)")))
        saved = false
    }

    func removeChapters(at offsets: IndexSet) {
        chapters = chapters.enumerated()
            .filter { !offsets.contains($0.offset) }
            .map(\.element)
        saved = false
    }

    func removeChapter(_ id: ChapterDraft.ID) {
        chapters.removeAll { $0.id == id }
        saved = false
    }

    func removeAllChapters() {
        chapters = []
        saved = false
    }

    /// See ``ChapterList/moveTitles(in:fromOffsets:toOffset:)`` for why this
    /// moves names and not times.
    func moveChapterTitles(fromOffsets source: IndexSet, toOffset destination: Int) {
        chapters = ChapterList.moveTitles(in: chapters, fromOffsets: source, toOffset: destination)
        saved = false
    }

    func sortChapters() {
        chapters = ChapterList.sorted(chapters)
        saved = false
    }

    /// Sets a chapter's start from typed text. False, and nothing changed,
    /// when the text is not a time.
    @discardableResult
    func setChapterStart(_ id: ChapterDraft.ID, from text: String) -> Bool {
        guard let seconds = ChapterList.parseTime(text),
              let index = chapters.firstIndex(where: { $0.id == id })
        else { return false }
        chapters[index].start = seconds
        saved = false
        return true
    }

    /// Replaces the list with a chapter every `minutes`.
    ///
    /// Replaces rather than adds: interleaving a regular grid with chapters
    /// someone placed by hand gives a list that is neither.
    func fillChapters(everyMinutes minutes: Double) {
        guard let duration else {
            problem = String(localized: "This file's length couldn't be read, so chapters can't be spaced across it.")
            return
        }
        chapters = ChapterList.everyInterval(minutes: minutes, duration: duration)
        saved = false
    }

    /// Replaces the list with one read from pasted text, and returns the lines
    /// that could not be read. Nothing is replaced when no line could be.
    @discardableResult
    func importChapters(from text: String) -> [ChapterList.ParseError] {
        let parsed = ChapterList.parse(text)
        guard !parsed.drafts.isEmpty else { return parsed.errors }
        chapters = parsed.drafts
        saved = false
        return parsed.errors
    }

    // MARK: - Artwork

    func setArtwork(from data: Data) {
        guard let art = Artwork(sniffing: data) else {
            problem = String(localized: "That file is not an image any player would show.")
            return
        }
        artwork = art
    }

    func removeArtwork() {
        artwork = nil
    }

    /// Whether a frame of this file could stand in as its cover.
    ///
    /// Only for video: an image is already its own picture, and pulling a
    /// "frame" out of a PDF or an MP3 means nothing.
    var canGrabFrame: Bool {
        guard let url, store == .iTunesAtoms else { return false }
        return ["mp4", "m4v", "mov"].contains(url.pathExtension.lowercased())
    }

    /// Takes a frame from the video and uses it as the cover.
    ///
    /// From the middle rather than the start, because the first seconds of a
    /// film are black, a logo, or a title card — none of which is a picture of
    /// the thing — and skipping outward from there past any frame that is
    /// mostly one colour. See ``LatheMetadata/coverFrame(of:)``.
    func useFrameAsArtwork() async {
        guard let url else { return }
        problem = nil
        do {
            let data = try await LatheMetadata.coverFrame(of: url)
            setArtwork(from: data)
        } catch {
            problem = error.localizedDescription
        }
    }
}


private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
