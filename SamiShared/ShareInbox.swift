import Foundation

/// What the share extension leaves for the app: the shared files, copied into
/// the two targets' App Group.
///
/// The extension does no optimizing of its own. iOS gives a share extension a
/// small fraction of an app's memory — developing a single RAW takes hundreds
/// of megabytes — and would end it partway through. So it takes the files in,
/// which costs next to nothing, and the app does the work.
///
/// A batch is a folder of files with a manifest written last. One without a
/// manifest is still being written, or never finished.
nonisolated struct ShareInbox: Sendable {
    static let appGroup = "group.com.blainemiller.Sami"
    /// Opens the app on whatever is waiting.
    static let openURL = URL(string: "sami-share://inbox")!
    static let urlScheme = "sami-share"

    private static let manifestName = ".manifest.json"
    private static let abandonedAfter: TimeInterval = 24 * 60 * 60

    let root: URL

    init(root: URL) { self.root = root }

    /// The inbox both targets share, or nil in a build without the App Group.
    static var shared: ShareInbox? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroup)
            .map { ShareInbox(root: $0.appendingPathComponent("ShareInbox", isDirectory: true)) }
    }

    struct Manifest: Codable, Equatable, Sendable {
        var created: Date
        /// Names inside the batch folder, in the order they were shared.
        var files: [String]
    }

    struct Batch: Sendable {
        let directory: URL
        let manifest: Manifest

        var files: [URL] {
            // A manifest names files in its own folder and nowhere else.
            manifest.files
                .filter {
                    !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0")
                        && $0 == ($0 as NSString).lastPathComponent
                }
                .map { directory.appendingPathComponent($0) }
                // A symlink planted in the shared container must not make the
                // app copy a file from outside the batch.
                .filter { (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true }
        }
    }

    // MARK: Writing (the extension)

    func makeBatchDirectory() throws -> URL {
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Copies one file into a batch while the system still lends it, and
    /// returns the name it landed under.
    static func add(_ source: URL, named name: String, to directory: URL) throws -> String {
        var cleaned = (name as NSString).lastPathComponent
        // A leading dot would hide the file from every folder scan.
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        if cleaned.isEmpty { cleaned = "Shared" }

        let base = (cleaned as NSString).deletingPathExtension
        let ext = (cleaned as NSString).pathExtension
        var candidate = cleaned
        var number = 2
        while FileManager.default.fileExists(atPath: directory.appendingPathComponent(candidate).path) {
            candidate = ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)"
            number += 1
        }
        try FileManager.default.copyItem(at: source, to: directory.appendingPathComponent(candidate))
        return candidate
    }

    func finish(_ directory: URL, files: [String], date: Date = Date()) throws {
        let data = try JSONEncoder().encode(Manifest(created: date, files: files))
        try data.write(to: directory.appendingPathComponent(Self.manifestName), options: .atomic)
    }

    // MARK: Reading (the app)

    /// Finished batches, oldest first. Old unfinished ones are cleared away.
    func pendingBatches(now: Date = Date()) -> [Batch] {
        let manager = FileManager.default
        let folders = (try? manager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.creationDateKey])) ?? []
        var batches: [Batch] = []
        for folder in folders {
            if let data = try? Data(contentsOf: folder.appendingPathComponent(Self.manifestName)),
               let manifest = try? JSONDecoder().decode(Manifest.self, from: data) {
                batches.append(Batch(directory: folder, manifest: manifest))
            } else if let created = try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate,
                      now.timeIntervalSince(created) > Self.abandonedAfter {
                try? manager.removeItem(at: folder)
            }
        }
        return batches.sorted { $0.manifest.created < $1.manifest.created }
    }

    func remove(_ batch: Batch) {
        try? FileManager.default.removeItem(at: batch.directory)
    }
}
