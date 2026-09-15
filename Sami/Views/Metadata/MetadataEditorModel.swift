import Foundation
import Observation
import Lathe
import LatheLookup
import LatheMeta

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
final class MetadataEditorModel {

    // MARK: - The file

    private(set) var url: URL?

    /// Where the tags live in this particular file — atoms, ID3, EXIF, PDF
    /// attributes. Shown because it explains why some fields are missing: a
    /// PDF has no season number and an MP3 has no `stik`.
    private(set) var store: MetadataStore?

    /// What the file said when it was opened, kept so the editor can show
    /// whether anything has actually changed.
    private(set) var original: MediaMetadata?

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
    var artwork: Artwork?

    // MARK: - Lookup

    var searchText = ""
    private(set) var candidates: [MetadataMatch] = []
    private(set) var thumbnails: [String: Data] = [:]
    private(set) var selectedCandidate: MetadataMatch?

    // MARK: - Progress

    private(set) var isLoading = false
    private(set) var isSearching = false
    private(set) var isSaving = false
    private(set) var problem: String?
    private(set) var saved = false

    var hasAPIKey: Bool { LatheMetadata.hasAPIKey }

    /// Whether the form differs from what the file says. Drives the save
    /// button, so that pressing it always does something.
    var hasChanges: Bool {
        guard let original else { return false }
        return Self.normalized(edited) != Self.normalized(original)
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
        searchText = fileURL.deletingPathExtension().lastPathComponent

        // Detected separately from reading, because it answers a different
        // question: a file with no tags at all still has a store, and saying
        // so is more useful than an empty form with no explanation.
        store = try? MetadataStore.detect(at: fileURL)

        do {
            let metadata = try await LatheMetadata.read(fileURL)
            original = metadata
            fill(from: metadata)
        } catch {
            // A file with nothing in it is not a failure — it is the most
            // common reason to be here.
            original = MediaMetadata()
            fill(from: MediaMetadata())
            if store == nil {
                problem = error.localizedDescription
            }
        }
    }

    /// Said when a drop could only be taken as a copy.
    func reportDropNotInPlace() {
        problem = "That file could only be read as a copy, so tagging it would "
            + "change nothing. Use Choose File instead."
    }

    func close() {
        url = nil
        store = nil
        original = nil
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
                problem = "Nothing matched. Try editing the search text."
            }
            await loadThumbnails()
        } catch {
            candidates = []
            problem = error.localizedDescription
        }
    }

    private func loadThumbnails() async {
        // Serially rather than in a group: ten posters is ten requests against
        // the user's own rate limit, and they are decoration for a list that
        // is already on screen.
        for match in candidates.prefix(10) where thumbnails[match.id] == nil {
            if let data = await LatheMetadata.thumbnail(for: match) {
                thumbnails[match.id] = data
            }
        }
    }

    /// Fills the form from a candidate. Writes nothing.
    func choose(_ match: MetadataMatch) async {
        isLoading = true
        problem = nil
        defer { isLoading = false }

        do {
            let details = try await LatheMetadata.details(for: match)
            selectedCandidate = match
            fill(from: details)
        } catch {
            problem = error.localizedDescription
        }
    }

    // MARK: - Saving

    func save() async {
        guard let url else { return }
        isSaving = true
        problem = nil
        defer { isSaving = false }

        do {
            let metadata = edited
            try await LatheMetadata.write(metadata, to: url)
            // Re-read rather than assume: a store drops fields it cannot
            // represent — an MP3 has nowhere to put a season number — and the
            // form should show what the file now actually says, not what was
            // sent to it.
            let written = (try? await LatheMetadata.read(url)) ?? metadata
            original = written
            fill(from: written)
            saved = true
        } catch {
            problem = error.localizedDescription
        }
    }

    func revert() {
        guard let original else { return }
        fill(from: original)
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

        let show = ShowInfo(
            seriesName: trimmedOrNil(seriesName),
            seasonNumber: Int(season.trimmingCharacters(in: .whitespaces)),
            episodeNumber: Int(episode.trimmingCharacters(in: .whitespaces)),
            episodeID: original?.show?.episodeID,
            network: original?.show?.network)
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

    // MARK: - Artwork

    func setArtwork(from data: Data) {
        guard let art = Artwork(sniffing: data) else {
            problem = "That file is not an image any player would show."
            return
        }
        artwork = art
    }

    func removeArtwork() {
        artwork = nil
    }
}
