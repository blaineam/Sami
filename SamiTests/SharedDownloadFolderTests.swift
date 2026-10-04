#if os(macOS)
import Foundation
import Testing
import Lathe
@testable import Sami

/// The Sami half of the arrangement with the Lathe downloader.
///
/// Every test builds its own instance against a temporary publication file
/// and a per-test keychain key. The shared instance writes into the container
/// the running app uses and into the keychain entry holding the person's real
/// grant — a test that used it would quietly destroy a working setup.
@MainActor
@Suite("Shared download folder")
struct SharedDownloadFolderTests {

    private func makeFolder() -> (SharedDownloadFolder, URL, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let publication = root.appendingPathComponent(SharedFolder.fileName)
        let target = root.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let service = SharedDownloadFolder(
            bookmarkKey: "com.sami.tests.sharedFolder.\(UUID().uuidString)",
            publicationURL: { publication }
        )
        return (service, target, root)
    }

    /// The folder's real path, symlinks resolved.
    ///
    /// The temporary directory is spelled `/var/folders/…`, but `/var` is a
    /// symlink to `/private/var`, and a resolved bookmark reports the latter.
    /// The service announces the resolved form — the one every later launch
    /// sees — so that is what the tests expect. Left on the symlinked spelling
    /// on purpose: it is the case that once let `choose` and `restore`
    /// announce different paths for the same folder.
    private func real(_ url: URL) throws -> String {
        try #require(url.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath)
    }

    @Test("nothing is shared until a folder is chosen")
    func startsEmpty() {
        let (service, _, root) = makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(service.url == nil)
        #expect(service.announced == nil)
        #expect(service.displayPath == nil)
    }

    @Test("choosing a folder announces its path")
    func choosingAnnounces() throws {
        let (service, target, root) = makeFolder()
        defer { service.clear(); try? FileManager.default.removeItem(at: root) }

        try service.choose(target)
        let expected = try real(target)

        #expect(service.url?.path == expected)
        // The plain path, which is the only thing the other side can use — a
        // bookmark would be bytes it could not resolve.
        #expect(service.announced?.path == expected)
        #expect(service.announced?.chosenBy == "Sami")
        #expect(service.problem == nil)
    }

    @Test("what is announced is exactly what the downloader reads")
    func announcementDecodesAsTheOtherSideWouldRead() throws {
        let (service, target, root) = makeFolder()
        defer { service.clear(); try? FileManager.default.removeItem(at: root) }

        try service.choose(target)

        // Decoded the way the downloader decodes it — same type, same date
        // strategy — rather than trusting the service's own accessor.
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let data = try Data(contentsOf: root.appendingPathComponent(SharedFolder.fileName))
        let read = try decoder.decode(SharedFolder.self, from: data)

        let expected = try real(target)
        #expect(read.url == URL(fileURLWithPath: expected, isDirectory: true))
    }

    @Test("choosing again replaces the announcement rather than adding one")
    func rechoosingReplaces() throws {
        let (service, target, root) = makeFolder()
        defer { service.clear(); try? FileManager.default.removeItem(at: root) }
        let second = root.appendingPathComponent("Elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)

        try service.choose(target)
        try service.choose(second)

        let expected = try real(second)
        #expect(service.url?.path == expected)
        #expect(service.announced?.path == expected)
    }

    @Test("a file is not a folder")
    func refusesAFile() throws {
        let (service, _, root) = makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("not-a-folder.txt")
        try Data("x".utf8).write(to: file)

        #expect(throws: (any Error).self) { try service.choose(file) }
        // Nothing announced, because nothing was ever grantable. Announcing a
        // path the grant does not cover would point the downloader at a place
        // Sami could not read afterwards.
        #expect(service.announced == nil)
    }

    @Test("clearing withdraws the announcement and leaves the folder alone")
    func clearingWithdraws() throws {
        let (service, target, root) = makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let bystander = target.appendingPathComponent("already-here.txt")
        try Data("x".utf8).write(to: bystander)

        try service.choose(target)
        service.clear()

        #expect(service.url == nil)
        #expect(service.announced == nil)
        #expect(FileManager.default.fileExists(atPath: bystander.path))
    }

    @Test("a folder chosen in an earlier run comes back and is re-announced")
    func restoreReopensAndReannounces() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let publication = root.appendingPathComponent(SharedFolder.fileName)
        let target = root.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let key = "com.sami.tests.sharedFolder.\(UUID().uuidString)"

        let first = SharedDownloadFolder(bookmarkKey: key, publicationURL: { publication })
        try first.choose(target)
        let announcedAtChoosing = try #require(first.announced?.path)

        // The announcement is removed behind the service's back, standing in
        // for a container reset between launches. The bookmark is still good,
        // so the arrangement should come back on its own.
        try FileManager.default.removeItem(at: publication)

        let next = SharedDownloadFolder(bookmarkKey: key, publicationURL: { publication })
        next.restore()
        defer { next.clear() }

        let expected = try real(target)
        #expect(next.url?.path == expected)
        // The same path the downloader was given when the folder was chosen,
        // not merely the same folder spelled differently: it compares strings.
        #expect(next.announced?.path == announcedAtChoosing)
        #expect(next.problem == nil)
    }

    @Test("restoring without a previous choice is quiet, not an error")
    func restoreWithNothingSavedIsQuiet() {
        let (service, _, root) = makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }

        service.restore()

        #expect(service.url == nil)
        #expect(service.problem == nil)
    }

    /// The one thing the injected tests above deliberately do not cover: that
    /// the real, uninjected publication file is the file the downloader reads.
    ///
    /// The two sides compute it from opposite sides of the sandbox — Sami by
    /// asking for its own Application Support, the downloader by spelling out
    /// a Containers path under the real home — and nothing but this assertion
    /// makes them agree. It runs in the app host, so the sandbox is real here.
    @Test("the real publication file is where the downloader looks")
    func publicationLandsInTheContainerTheDownloaderReads() throws {
        let resolved = try SharedFolder.selfPublicationURL()

        let expectedSuffix = "/Library/Containers/com.blainemiller.Sami/Data"
            + "/Library/Application Support/" + SharedFolder.fileName
        #expect(
            resolved.path.hasSuffix(expectedSuffix),
            "resolved to \(resolved.path), which the downloader would never read"
        )
    }
}
#endif
