import Foundation
import UniformTypeIdentifiers
import Observation
import Lathe
import LatheLookup
import LatheMeta

/// A pile of files being tagged together.
///
/// Tagging one file at a time is the rare case. The common one is a folder of
/// downloads — a season of a show, a handful of films — where every file needs
/// the same treatment and the only per-file decisions are which episode it is
/// and whether the match is right.
///
/// So the unit of work here is the batch: files are added, grouped by what
/// their names say they are, looked up as groups, edited individually or
/// several at once, and written in one pass.
@MainActor
@Observable
final class TagBatch {

    private(set) var items: [TagItem] = []

    /// Which items the inspector is editing. Several at once is normal: a
    /// whole season usually wants the same genre and artwork.
    var selection: Set<UUID> = []

    // MARK: - Progress

    private(set) var isWorking = false

    /// Set by Cancel. The file in flight finishes — a rewrite cannot be
    /// left half done — and the batch stops before the next one.
    private(set) var cancelRequested = false

    func cancel() {
        guard isWorking else { return }
        cancelRequested = true
        activity = String(localized: "Stopping after this file…")
    }
    private(set) var activity: String?
    private(set) var completed = 0
    private(set) var total = 0

    /// The item being written, so the progress bar can show how far
    /// through its file the write is.
    private(set) var writing: TagItem?

    /// Whole files done plus the fraction of the one in flight.
    var progressValue: Double {
        Double(completed) + (writing?.saveProgress?.fraction ?? 0)
    }
    private(set) var problem: String?

    /// What the last write actually did, per file, so a partial failure names
    /// the files that failed rather than reporting one number.
    private(set) var report: [String] = []

    var hasAPIKey: Bool { LatheMetadata.hasAPIKey }

    var selectedItems: [TagItem] {
        items.filter { selection.contains($0.id) }
    }

    /// The items an action applies to: the selection, or everything when
    /// nothing is selected. Acting on everything is what a batch screen is
    /// for, and requiring a select-all first is friction with no safety value
    /// — nothing here writes without a separate, explicit command.
    var targets: [TagItem] {
        selection.isEmpty ? items : selectedItems
    }

    // MARK: - Grouping

    struct Group: Identifiable {
        var id: String { name }
        let name: String
        let items: [TagItem]

        var isFilms: Bool { name == TagItem.filmsGroup }
    }

    /// Films last, series alphabetically.
    ///
    /// Sorted within a group by season and episode when they are known, so a
    /// season reads in order rather than in whatever order the files were
    /// dropped — which for a directory listing is alphabetical, and puts
    /// episode 10 before episode 2.
    var groups: [Group] {
        let grouped = Dictionary(grouping: items, by: \.groupKey)
        return grouped
            .map { name, items in Group(name: name, items: items.sorted(by: Self.inOrder)) }
            .sorted { left, right in
                if left.isFilms != right.isFilms { return !left.isFilms }
                return left.name.localizedStandardCompare(right.name) == .orderedAscending
            }
    }

    private static func inOrder(_ left: TagItem, _ right: TagItem) -> Bool {
        let leftSeason = Int(left.season) ?? Int.max
        let rightSeason = Int(right.season) ?? Int.max
        if leftSeason != rightSeason { return leftSeason < rightSeason }
        let leftEpisode = Int(left.episode) ?? Int.max
        let rightEpisode = Int(right.episode) ?? Int.max
        if leftEpisode != rightEpisode { return leftEpisode < rightEpisode }
        return left.displayName.localizedStandardCompare(right.displayName) == .orderedAscending
    }

    // MARK: - Adding

    func add(_ urls: [URL]) async {
        isWorking = true
        problem = nil
        defer { isWorking = false; activity = nil }

        let known = Set(items.compactMap(\.url))
        let fresh = await expandingFolders(urls).filter { !known.contains($0) }
        total = fresh.count
        completed = 0

        // Ask for anything that is not on this machine yet, all at once and
        // before reading a single file.
        //
        // A file provider — iCloud Drive, or any other — hands out URLs for
        // files whose bytes are still on a server. Reading one blocks until it
        // has been fetched, so opening two dozen episodes one after another is
        // two dozen downloads in a queue, and the window sits there looking
        // hung because the first one is still arriving. Requesting them
        // up-front lets the provider fetch in parallel while this loop works
        // through whatever has landed.
        for url in fresh {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        }

        cancelRequested = false
        for url in fresh {
            if cancelRequested { break }
            activity = String(localized: "Reading \(url.lastPathComponent)")
            let item = TagItem()
            await item.open(url)
            // A file with no tag store at all is not something this screen can
            // do anything with, and silently dropping it would look like the
            // drop failed.
            if item.store == nil {
                report.append("\(url.lastPathComponent): no tags can be stored in this file")
            } else {
                items.append(item)
            }
            completed += 1
            // Hand the run loop a turn between files. Every iteration of this
            // loop ends by mutating observed state, and without a suspension
            // SwiftUI coalesces the lot into one update at the end — which is
            // why the progress bar only appeared once the work was nearly
            // done, making a slow job look like a frozen one.
            await Task.yield()
        }
    }

    func remove(_ ids: Set<UUID>) {
        items.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
    }

    func removeAll() {
        items.removeAll()
        selection.removeAll()
        report.removeAll()
        problem = nil
        folderGrants.removeAll()
        copiedTags = nil
    }

    // MARK: - Folders

    /// Access to a chosen folder, held for as long as the batch holds files
    /// from it.
    ///
    /// A folder from the open panel comes with one security-scoped grant that
    /// covers everything inside it, and the files found inside carry none of
    /// their own: reading them later — and writing them, which happens in
    /// the folder — works only while that grant is on. Released when the
    /// batch is emptied or goes away.
    private final class FolderGrant {
        let url: URL
        init?(_ url: URL) {
            guard url.startAccessingSecurityScopedResource() else { return nil }
            self.url = url
        }
        deinit { url.stopAccessingSecurityScopedResource() }
    }
    private var folderGrants: [FolderGrant] = []

    /// The kinds of file the editor can tag, which is what a folder is
    /// listed for.
    nonisolated static let taggableTypes: [UTType] = [.movie, .video, .audio, .image, .pdf]

    /// `urls` with every folder replaced by the taggable files inside it, at
    /// any depth and in name order; files are kept as they are.
    ///
    /// Choosing the folder is how a whole library gets in. Selecting four
    /// hundred films one by one in the open panel asked the sandbox for four
    /// hundred separate grants, each a lookup on the volume, and on a mounted
    /// remote volume one of them timing out failed the whole selection
    /// before a single file reached the editor. A folder is one grant and
    /// one listing.
    func expandingFolders(_ urls: [URL]) async -> [URL] {
        var result: [URL] = []
        for url in urls {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
            if isDirectory.boolValue {
                if let grant = FolderGrant(url) { folderGrants.append(grant) }
                activity = String(localized: "Listing \(url.lastPathComponent)")
                result.append(contentsOf: await Self.taggableFiles(in: url))
            } else {
                result.append(url)
            }
        }
        return result
    }

    /// The taggable files under `folder`, at any depth, in name order.
    /// Hidden files and the insides of packages are left out. Decided by
    /// name, not by reading: a listing of a remote folder should cost a
    /// listing, not a read of every file in it.
    @concurrent nonisolated static func taggableFiles(in folder: URL) async -> [URL] {
        listTaggableFiles(in: folder)
    }

    /// The synchronous walk, kept apart because a directory enumerator
    /// cannot be iterated from an async function.
    nonisolated static func listTaggableFiles(in folder: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var files: [URL] = []
        while let next = enumerator.nextObject() {
            guard let url = next as? URL,
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                  !url.pathExtension.isEmpty,
                  let type = UTType(filenameExtension: url.pathExtension),
                  taggableTypes.contains(where: { type.conforms(to: $0) })
            else { continue }
            files.append(url)
        }
        return files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    // MARK: - Looking up

    /// Looks up everything in `targets`, a group at a time.
    ///
    /// Each series is identified once and that match reused for its episodes,
    /// which is both fewer requests and a more consistent answer: searching
    /// per episode can land on a remake for one file and the original for the
    /// next.
    func findTags() async {
        guard hasAPIKey else {
            problem = String(localized: "Add a TMDb API key to look anything up.")
            return
        }

        isWorking = true
        problem = nil
        report.removeAll()
        defer { isWorking = false; activity = nil }

        let working = targets
        total = working.count
        completed = 0

        let byGroup = Dictionary(grouping: working, by: \.groupKey)
        for (name, groupItems) in byGroup {
            var seriesMatch: MetadataMatch?
            if name != TagItem.filmsGroup {
                activity = String(localized: "Identifying \(name)")
                seriesMatch = try? await groupItems.first?.identifySeries()
                if seriesMatch == nil {
                    report.append("\(name): no series matched, falling back to per-file search")
                }
            }

            for item in groupItems {
                activity = String(localized: "Looking up \(item.displayName)")
                await item.autoTag(seriesMatch: seriesMatch)
                if item.problem != nil {
                    report.append("\(item.displayName): \(item.problem ?? "")")
                }
                completed += 1
            }
        }
    }

    /// Copies one file's descriptive tags onto the selection.
    // MARK: - Copying between items

    /// The tags last copied with ``copyTags()``, as the item's form stood,
    /// unsaved edits included.
    private(set) var copiedTags: MediaMetadata?

    /// Whether there is exactly one item to copy from.
    var canCopyTags: Bool { selectedItems.count == 1 }

    /// Whether there is something copied and somewhere to paste it.
    var canPasteTags: Bool { copiedTags != nil && !targets.isEmpty && !isWorking }

    /// Keeps the selected item's tags for pasting onto others.
    ///
    /// Copied from the form rather than the file, so a file that was just
    /// edited into shape can be the baseline before it is even written.
    func copyTags() {
        guard let source = selectedItems.first, selectedItems.count == 1 else { return }
        copiedTags = source.edited
    }

    /// Puts the copied tags onto the selection — or onto every item when
    /// nothing is selected — leaving each one's title, season and episode
    /// as they are. See ``TagItem/pasteTags(from:)``.
    func pasteTags() {
        guard let copiedTags else { return }
        for item in targets { item.pasteTags(from: copiedTags) }
    }

    func importTags(from url: URL) async {
        isWorking = true
        problem = nil
        defer { isWorking = false; activity = nil }

        do {
            activity = String(localized: "Reading \(url.lastPathComponent)")
            let metadata = try await LatheMetadata.read(url)
            for item in targets { item.importTags(from: metadata) }
        } catch {
            problem = error.localizedDescription
        }
    }

    // MARK: - Writing

    /// Where the tagged files end up.
    enum Destination: Equatable {
        /// Write into the files themselves.
        case inPlace
        /// Copy to a folder first and write there, leaving the originals alone.
        case folder(URL)
    }

    /// Writes the edited tags.
    ///
    /// - Parameter convert: also run the file through Sami's optimizer first,
    ///   and write the tags into the converted file. Tagging first and
    ///   converting afterwards would be the wrong order — an encode rebuilds
    ///   the container and does not carry arbitrary tags across.
    func write(
        to destination: Destination,
        convert: Bool,
        settings: OptimizationSettings,
        renameToTitle: Bool = false
    ) async {
        isWorking = true
        problem = nil
        report.removeAll()
        defer { isWorking = false; activity = nil }

        // Only files with something to write. A whole folder selected and
        // Write pressed queued every file, and each write is a rewrite of
        // the film — on a mounted remote volume, minutes a file — so an
        // unchanged file costs the same as a changed one for nothing.
        // Conversion is different: it produces a new file either way.
        let candidates = targets
        let working = convert ? candidates : candidates.filter(\.hasChanges)
        let unchanged = candidates.count - working.count
        if unchanged > 0 {
            report.append(String(localized: "\(unchanged) files had no changes and were left alone."))
        }
        // Renaming is about the name, not the tags: a file whose tags are
        // already right but whose name is not gets its name without a write.
        if renameToTitle, !convert, case .inPlace = destination {
            for item in candidates where !item.hasChanges {
                if let url = item.url { renameIfAsked(item, at: url) }
            }
        }
        total = working.count
        completed = 0
        cancelRequested = false

        for item in working {
            if cancelRequested {
                report.append(String(localized: "Stopped. \(total - completed) files were not written."))
                break
            }
            guard let source = item.url else { completed += 1; continue }
            activity = "\(convert ? "Converting" : "Writing") \(item.displayName)"
            writing = item
            defer { writing = nil }

            // Checked before anything is copied or converted, so a list with a
            // chapter past the end costs nothing but the message.
            if let issue = item.chapterIssues.first {
                item.reportFailure(issue.message)
                report.append("\(item.displayName): \(issue.message)")
                completed += 1
                continue
            }

            do {
                let target = try await prepare(
                    item: item, source: source, destination: destination,
                    convert: convert, settings: settings)

                if target == source {
                    await item.save()
                    if let problem = item.problem {
                        report.append("\(item.displayName): \(problem)")
                    } else if renameToTitle {
                        renameIfAsked(item, at: source)
                    }
                } else {
                    // A copy, so the item's own save — which rewrites its
                    // original — is the wrong call. The edited tags go into
                    // the new file and the original is left untouched.
                    try await LatheMetadata.write(
                        item.edited, to: target,
                        chapters: item.chaptersToWrite(into: target),
                        chaptersChanged: item.chaptersChanged,
                        progress: { stage in
                            Task { @MainActor in item.noteSaveProgress(stage) }
                        })
                    item.markWritten(to: target)
                    report.append("\(item.displayName) → \(target.lastPathComponent)")
                    if renameToTitle { renameIfAsked(item, at: target) }
                }
            } catch {
                item.reportFailure(error.localizedDescription)
                report.append("\(item.displayName): \(error.localizedDescription)")
            }
            completed += 1
        }
    }

    /// Gives the written file the name its title calls for, when it differs.
    ///
    /// Only after a successful write, and never over an existing file: a
    /// second film with the same title keeps its own name and the report
    /// says so. The rename stays inside the file's folder, which is what
    /// the folder grant covers.
    private func renameIfAsked(_ item: TagItem, at url: URL) {
        guard let name = item.preferredFileName(for: url) else { return }
        let target = url.deletingLastPathComponent().appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: target.path) {
            report.append(String(localized: "\(url.lastPathComponent) was not renamed: a file called “\(name)” already exists."))
            return
        }
        do {
            try FileManager.default.moveItem(at: url, to: target)
            item.noteRenamed(to: target)
            report.append(String(localized: "Renamed “\(url.lastPathComponent)” to “\(name)”."))
        } catch {
            report.append(String(localized: "\(url.lastPathComponent) was not renamed: \(error.localizedDescription)"))
        }
    }

    /// Produces the file the tags should be written into, converting and
    /// copying as asked, and returns it.
    private func prepare(
        item: TagItem,
        source: URL,
        destination: Destination,
        convert: Bool,
        settings: OptimizationSettings
    ) async throws -> URL {
        switch (destination, convert) {
        case (.inPlace, false):
            return source

        case (.folder(let folder), false):
            let target = Self.uniqueURL(in: folder, named: source.lastPathComponent)
            try FileManager.default.copyItem(at: source, to: target)
            return target

        case (.inPlace, true), (.folder, true):
            let data = try Data(contentsOf: source, options: .mappedIfSafe)
            let converted = try await SamiOnTheFlyOptimizer().optimize(
                data: data, filename: source.lastPathComponent, settings: settings)

            let folder: URL
            if case .folder(let chosen) = destination {
                folder = chosen
            } else {
                folder = source.deletingLastPathComponent()
            }
            let target = Self.uniqueURL(in: folder, named: converted.filename)
            try converted.data.write(to: target, options: .atomic)
            return target
        }
    }

    /// A name nothing is already using.
    ///
    /// Converting in place produces a file beside the original — frequently
    /// with the same name, when the format did not change — and overwriting
    /// the source with its own conversion mid-batch is not recoverable.
    static func uniqueURL(in folder: URL, named name: String) -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = folder.appendingPathComponent(name)
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let numbered = ext.isEmpty ? "\(base) \(suffix)" : "\(base) \(suffix).\(ext)"
            candidate = folder.appendingPathComponent(numbered)
            suffix += 1
        }
        return candidate
    }
}
