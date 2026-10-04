#if os(macOS)
import Foundation
import Observation
import Lathe

/// The folder Sami and the Lathe downloader agree to meet in.
///
/// Sami is sandboxed; the downloader is not. That asymmetry decides who does
/// what. Only Sami can create the grant — a security-scoped bookmark, which
/// exists only because a person stood in front of an open panel and chose a
/// folder — and only the downloader can write wherever it likes. So Sami owns
/// the choice and announces it; the downloader reads the announcement and
/// drops finished files there; Sami finds them already inside a folder it has
/// permission to read.
///
/// What is announced is the plain path. A bookmark is meaningful only to the
/// process that made it, so publishing one would publish bytes the other side
/// could not open.
///
/// Nothing here is required for Sami to work. Never choosing a folder leaves
/// the downloader using its own Downloads directory, and Sami receiving files
/// the way it always has — one hand-off at a time, through
/// ``HandoffReceiver``. The shared folder is the standing arrangement that
/// makes the hand-off unnecessary.
@MainActor
@Observable
final class SharedDownloadFolder {

    static let shared = SharedDownloadFolder()

    nonisolated static let defaultBookmarkKey = "com.sami.sharedDownloadFolderBookmark"

    /// Which keychain entry holds the grant, and which file the choice is
    /// announced in. Both are injectable so a test can exercise the whole
    /// arrangement without writing over the person's real one — the keychain
    /// and the container are shared with the running app.
    private let bookmarkKey: String
    private let publicationURL: () throws -> URL

    /// The chosen folder, or nil if there isn't one.
    private(set) var url: URL?

    /// Set when the last restore or publish failed, for the settings screen to
    /// show. A failure here is never fatal — it costs the arrangement, not the
    /// app.
    private(set) var problem: String?

    /// The folder whose security scope this process currently holds open, so
    /// it can be closed before another is opened. Access is held for the life
    /// of the app: the point of the arrangement is that files arrive while
    /// nobody is looking, and reading them later needs the scope still open.
    private var accessed: URL?

    init(
        bookmarkKey: String = SharedDownloadFolder.defaultBookmarkKey,
        publicationURL: @escaping () throws -> URL = { try SharedFolder.selfPublicationURL() }
    ) {
        self.bookmarkKey = bookmarkKey
        self.publicationURL = publicationURL
    }

    var displayPath: String? {
        url.map { $0.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") }
    }

    // MARK: - Lifecycle

    /// Reopens the folder chosen in an earlier run and re-announces it.
    ///
    /// Re-announcing every launch rather than once at choosing time is what
    /// makes this self-healing: the container can be reset, the file removed,
    /// the app reinstalled. None of those should silently end the arrangement
    /// while the bookmark — which lives in the keychain — is still good.
    func restore() {
        do {
            guard let restored = try FolderService.restoreBookmark(for: bookmarkKey) else {
                return
            }
            adopt(restored)
            try announce(restored)
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Records a folder the person just chose in an open panel.
    ///
    /// The bookmark is made first. If that fails there is nothing worth
    /// announcing — the downloader would write into a folder Sami could not
    /// read on the next launch, which is worse than no arrangement at all.
    ///
    /// The folder is adopted as its bookmark resolves, not as the panel spelled
    /// it. Resolution yields the real path — `/private/var` rather than `/var`,
    /// the target of a symlinked folder rather than the link — and that is what
    /// every later launch will see. Announcing the panel's spelling now and the
    /// resolved one after a relaunch would hand the downloader two different
    /// paths for one folder.
    func choose(_ folder: URL) throws {
        try FolderService.saveBookmark(for: folder, key: bookmarkKey)
        let resolved = (try? FolderService.restoreBookmark(for: bookmarkKey)) ?? folder
        adopt(resolved)
        do {
            try announce(resolved)
            problem = nil
        } catch {
            problem = error.localizedDescription
            throw error
        }
    }

    /// Ends the arrangement. The folder and its contents are left alone.
    func clear() {
        if let url = try? publicationURL() {
            try? FileManager.default.removeItem(at: url)
        }
        FolderService.deleteBookmark(for: bookmarkKey)
        releaseAccess()
        url = nil
        problem = nil
    }

    // MARK: - Internals

    private func adopt(_ folder: URL) {
        releaseAccess()
        if folder.startAccessingSecurityScopedResource() {
            accessed = folder
        }
        url = folder
    }

    private func releaseAccess() {
        accessed?.stopAccessingSecurityScopedResource()
        accessed = nil
    }

    private func announce(_ folder: URL) throws {
        try SharedFolder(path: folder.path, chosenBy: "Sami").publish(to: publicationURL())
    }

    /// What the downloader would read, as this process can see it. For the
    /// settings screen, and for tests that need to prove the announcement
    /// actually landed.
    var announced: SharedFolder? {
        guard let url = try? publicationURL(),
              let data = try? Data(contentsOf: url)
        else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(SharedFolder.self, from: data)
    }
}
#endif
