//
//  UploadConfirmationTests.swift
//  SamiTests
//
//  A backup that reads back fine from a File Provider's local replica is not
//  yet a backup: the provider uploads later, and can fail. Sami must not
//  call such a copy verified, and so must not queue the original for
//  deletion, until the destination reports it stored. Hermetic: the provider
//  is a scripted fake and the folder is a temp directory classified as a
//  File Provider location.
//

import Foundation
import Testing

@testable import Sami

/// A provider whose upload state is scripted: each poll returns the next
/// status, the last one repeating.
final class ScriptedUploads: UploadStatusProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var script: [UploadStatus]
    private(set) var polls = 0
    let observable: Bool

    init(_ script: [UploadStatus], observable: Bool = true) {
        self.script = script
        self.observable = observable
    }

    func canObserveUploads(at url: URL) -> Bool { observable }

    func status(of url: URL, expecting expected: ExpectedContent) -> UploadStatus {
        lock.lock(); defer { lock.unlock() }
        polls += 1
        return script.count > 1 ? script.removeFirst() : script[0]
    }
}

extension DestinationConfirmation {
    /// Every location is a File Provider location, polled quickly.
    static func fake(
        _ uploads: ScriptedUploads, kind: VolumeKind = .fileProvider,
        failsClosed: Bool = true, timeout: TimeInterval = 0.3
    ) -> DestinationConfirmation {
        var confirmation = DestinationConfirmation()
        confirmation.classify = { _ in kind }
        confirmation.provider = uploads
        confirmation.failsClosedWhenUnobservable = { failsClosed }
        confirmation.timeout = timeout
        confirmation.pollInterval = .milliseconds(10)
        return confirmation
    }
}

@Suite("Upload confirmation")
struct UploadConfirmationTests {

    private static func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("upload-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func source(in directory: URL, _ text: String = "original bytes") throws -> URL {
        let url = directory.appendingPathComponent("source.bin")
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test("A copy whose upload never completes is not verified")
    func pendingForeverIsRefused() async throws {
        let dir = try Self.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let uploads = ScriptedUploads([.pending, .uploading])
        await #expect(throws: ArchiveError.uploadTimedOut("copy.bin")) {
            try await VerifiedCopy.copy(
                from: Self.source(in: dir), to: dir.appendingPathComponent("copy.bin"),
                confirmation: .fake(uploads))
        }
        #expect(uploads.polls > 1, "it waited, rather than giving up at once")
    }

    @Test("A copy whose upload fails is not verified, and says why")
    func failedUploadIsRefused() async throws {
        let dir = try Self.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let uploads = ScriptedUploads([.pending, .failed("quota exceeded")])
        await #expect(throws: ArchiveError.uploadFailed("copy.bin", "quota exceeded")) {
            try await VerifiedCopy.copy(
                from: Self.source(in: dir), to: dir.appendingPathComponent("copy.bin"),
                confirmation: .fake(uploads))
        }
    }

    @Test("A copy whose upload completes is verified, and progress was reported")
    func completedUploadSucceeds() async throws {
        let dir = try Self.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let uploads = ScriptedUploads([.pending, .uploading, .uploaded])
        let seen = Box<[UploadStatus]>([])
        let (_, size) = try await VerifiedCopy.copy(
            from: Self.source(in: dir), to: dir.appendingPathComponent("copy.bin"),
            confirmation: .fake(uploads), uploadProgress: { seen.append($0) })
        #expect(size == 14)
        #expect(seen.value == [.pending, .uploading, .uploaded])
    }

    @Test("A provider whose uploads can't be seen is refused, unless the user trusts it")
    func unobservableFailsClosed() async throws {
        let dir = try Self.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let uploads = ScriptedUploads([.unknown], observable: false)
        await #expect(throws: ArchiveError.uploadNotConfirmable("copy.bin")) {
            try await VerifiedCopy.copy(
                from: Self.source(in: dir), to: dir.appendingPathComponent("copy.bin"),
                confirmation: .fake(uploads))
        }
        // The explicit opt-in (and macOS) trusts the provider.
        _ = try await VerifiedCopy.copy(
            from: Self.source(in: dir), to: dir.appendingPathComponent("copy.bin"),
            confirmation: .fake(uploads, failsClosed: false))
    }

    @Test("Local, external and network destinations are not made to wait")
    func nonProviderDestinationsAreUnchanged() async throws {
        let dir = try Self.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        for kind in [VolumeKind.internalStorage, .externalLocal, .network, .unknown] {
            let uploads = ScriptedUploads([.failed("must not be consulted")])
            _ = try await VerifiedCopy.copy(
                from: Self.source(in: dir), to: dir.appendingPathComponent("copy.bin"),
                confirmation: .fake(uploads, kind: kind))
            #expect(uploads.polls == 0)
        }
    }

    @Test("Cancelling stops the wait")
    func cancellationEndsTheWait() async throws {
        let dir = try Self.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let uploads = ScriptedUploads([.uploading])
        let source = try Self.source(in: dir)
        let task = Task {
            try await VerifiedCopy.copy(
                from: source, to: dir.appendingPathComponent("copy.bin"),
                confirmation: .fake(uploads, timeout: 60))
        }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test("An unconfirmable destination is refused before a run touches anything")
    func preflightRefusesUnobservableProvider() throws {
        let dir = try Self.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let blind = ScriptedUploads([.unknown], observable: false)
        #expect(throws: ArchiveError.uploadNotConfirmable(dir.lastPathComponent)) {
            try PhotoArchive(root: dir, confirmation: .fake(blind)).checkReachable()
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)

        try PhotoArchive(root: dir, confirmation: .fake(ScriptedUploads([.uploaded]))).checkReachable()
        try PhotoArchive(root: dir, confirmation: .fake(blind, failsClosed: false)).checkReachable()
        try PhotoArchive(root: dir, confirmation: .fake(blind, kind: .network)).checkReachable()
    }

    @Test("A run stopped by a pending upload is repeatable: the same names are reused")
    func interruptedRunResumes() async throws {
        let dir = try Self.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let target = dir.appendingPathComponent("IMG_1.HEIC")
        let source = try Self.source(in: dir)

        await #expect(throws: ArchiveError.self) {
            try await VerifiedCopy.copy(
                from: source, to: target, confirmation: .fake(ScriptedUploads([.pending])))
        }
        // Nothing of the failed copy is left, so the repeat takes the same name.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(leftovers == ["source.bin"])
        let archive = PhotoArchive(root: dir, confirmation: .fake(ScriptedUploads([.uploaded])))
        #expect(try archive.chooseStem(
            in: dir, base: "IMG_1", localIdentifier: "A/L0/001", plannedExtensions: ["HEIC"]) == "IMG_1")

        let (_, size) = try await VerifiedCopy.copy(
            from: source, to: target, confirmation: .fake(ScriptedUploads([.uploaded])))
        #expect(size == 14)
        #expect(try Data(contentsOf: target) == Data("original bytes".utf8))
    }

    @Test("An asset with a manifest keeps its stem; another asset's is not taken over")
    func stemReuse() throws {
        let dir = try Self.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let json = """
        {"version":1,"archivedAt":"2026-10-04T12:00:00Z","original":{"localIdentifier":"A/L0/001"},
         "kind":"photo","isFavorite":false,"isHidden":false,"pixelWidth":1,"pixelHeight":1,
         "duration":0,"albums":[],"files":[]}
        """
        try Data(json.utf8).write(to: dir.appendingPathComponent("IMG_1.sami.json"))
        let archive = PhotoArchive(root: dir)
        #expect(try archive.chooseStem(
            in: dir, base: "IMG_1", localIdentifier: "A/L0/001", plannedExtensions: ["HEIC"]) == "IMG_1")
        #expect(try archive.chooseStem(
            in: dir, base: "IMG_1", localIdentifier: "B/L0/002", plannedExtensions: ["HEIC"]) == "IMG_1 (2)")
    }

    @Test("Restore materializes a File Provider file before reading it, and stops if that fails")
    func restoreMaterializes() async throws {
        let dir = try Self.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let source = try Self.source(in: dir)
        let local = dir.appendingPathComponent("restored.bin")
        let order = Box<[String]>([])

        try await ArchiveRestorer.copyFromBackup(source, to: local) { url in
            order.append("materialize:\(url.lastPathComponent)")
        }
        #expect(order.value == ["materialize:source.bin"])
        #expect(try Data(contentsOf: local) == Data("original bytes".utf8))

        let refused = dir.appendingPathComponent("never.bin")
        await #expect(throws: RemoteFileCoordinator.CoordinatorError.self) {
            try await ArchiveRestorer.copyFromBackup(source, to: refused) { url in
                throw RemoteFileCoordinator.CoordinatorError.materializationFailed(url, CocoaError(.fileReadUnknown))
            }
        }
        #expect(!FileManager.default.fileExists(atPath: refused.path))
    }
}

/// A mutable value the `@Sendable` progress callbacks can append to.
final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T { lock.lock(); defer { lock.unlock() }; return stored }
    func append<E>(_ element: E) where T == [E] { lock.lock(); stored.append(element); lock.unlock() }
}

// MARK: - Enter Space's ledger

@Suite("Enter Space upload ledger provider")
struct EnterSpaceLedgerProviderTests {
    private let content = ExpectedContent(size: 14, sha256: "aa11")

    /// A ledger folder, and a "Files" URL of the shape an Enter Space
    /// destination has, holding the file Sami wrote.
    private struct Fixture {
        let ledger: URL
        let file: URL
        let root: URL
        var provider: EnterSpaceLedgerStatusProvider { EnterSpaceLedgerStatusProvider(directory: ledger) }
        func cleanup() { try? FileManager.default.removeItem(at: root) }
    }

    private func fixture(folder: String = "Enter Space") throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("es-\(UUID().uuidString)", isDirectory: true)
        let ledger = root.appendingPathComponent("UploadLedger", isDirectory: true)
        let dir = root.appendingPathComponent("\(folder)/pcloud/Photos/2026", isDirectory: true)
        try FileManager.default.createDirectory(at: ledger, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("IMG_1.HEIC")
        try Data("original bytes".utf8).write(to: file)
        return Fixture(ledger: ledger, file: file, root: root)
    }

    private func record(
        _ f: Fixture, _ state: UploadLedgerEntry.State, size: Int64 = 14, sha: String? = "aa11",
        at date: Date = Date().addingTimeInterval(5), error: String? = nil
    ) {
        UploadLedger.record(
            UploadLedgerEntry(key: "pcloud/Photos/2026/IMG_1.HEIC", state: state, size: size,
                              remoteModTime: nil, sha256: sha, updatedAt: date, error: error),
            in: f.ledger)
    }

    @Test("A completed upload that matches size and checksum is confirmed")
    func uploadedMatches() throws {
        let f = try fixture(); defer { f.cleanup() }
        record(f, .uploaded)
        #expect(f.provider.status(of: f.file, expecting: content) == .uploaded)
    }

    @Test("With no checksum recorded, a matching size is enough")
    func sizeOnly() throws {
        let f = try fixture(); defer { f.cleanup() }
        record(f, .uploaded, sha: nil)
        #expect(f.provider.status(of: f.file, expecting: content) == .uploaded)
    }

    @Test("No entry yet is pending; a started upload is uploading")
    func notYetUploaded() throws {
        let f = try fixture(); defer { f.cleanup() }
        #expect(f.provider.status(of: f.file, expecting: content) == .pending)
        record(f, .pending)
        #expect(f.provider.status(of: f.file, expecting: content) == .uploading)
    }

    @Test("A failed upload is refused with its reason")
    func failed() throws {
        let f = try fixture(); defer { f.cleanup() }
        record(f, .failed, error: "quota")
        #expect(f.provider.status(of: f.file, expecting: content) == .failed("quota"))
    }

    @Test("An older upload of the same name is stale, not a confirmation")
    func stale() throws {
        let f = try fixture(); defer { f.cleanup() }
        record(f, .uploaded, at: Date().addingTimeInterval(-3600))
        #expect(f.provider.status(of: f.file, expecting: content) == .pending)
    }

    @Test("The composite takes the strongest answer from every provider that can observe")
    func compositeAnswers() {
        let url = URL(fileURLWithPath: "/tmp/x")
        func composite(_ a: UploadStatus, _ b: UploadStatus) -> UploadStatus {
            CompositeUploadStatusProvider(providers: [ScriptedUploads([a]), ScriptedUploads([b])])
                .status(of: url, expecting: content)
        }
        // A system flag that never flips must not hide the ledger's confirmation.
        #expect(composite(.pending, .uploaded) == .uploaded)
        #expect(composite(.uploading, .uploaded) == .uploaded)
        // A failure is not outvoted by a flag.
        #expect(composite(.uploaded, .failed("checksum")) == .failed("checksum"))
        #expect(composite(.pending, .uploading) == .uploading)
        #expect(composite(.pending, .pending) == .pending)
        #expect(composite(.unknown, .pending) == .pending)
        #expect(composite(.unknown, .unknown) == .unknown)
        // Providers that cannot observe the file are not asked.
        let blind = CompositeUploadStatusProvider(providers: [
            ScriptedUploads([.failed("not mine")], observable: false), ScriptedUploads([.uploaded]),
        ])
        #expect(blind.status(of: url, expecting: content) == .uploaded)
        let nobody = CompositeUploadStatusProvider(providers: [ScriptedUploads([.uploaded], observable: false)])
        #expect(!nobody.canObserveUploads(at: url))
        #expect(nobody.status(of: url, expecting: content) == .unknown)
    }

    @Test("A backed-up photo backed up again is confirmed by the new upload, not the old entry")
    func newerPartialEntryBeatsAnOldFinalEntry() throws {
        // The first run left an `uploaded` entry under the final name. The
        // second run's upload is only under the partial name; the old entry
        // is older than the file Sami just wrote, and used to be all it saw.
        let f = try fixture(); defer { f.cleanup() }
        let finalKey = "pcloud/Photos/2026/IMG_1.HEIC"
        let partialKey = "pcloud/Photos/2026/.IMG_1.HEIC.sami-partial"
        UploadLedger.record(
            UploadLedgerEntry(key: finalKey, state: .uploaded, size: 14, remoteModTime: nil,
                              sha256: "aa11", updatedAt: Date().addingTimeInterval(-3600), error: nil),
            in: f.ledger)
        #expect(f.provider.status(of: f.file, expecting: content) == .pending)

        UploadLedger.record(
            UploadLedgerEntry(key: partialKey, state: .pending, size: 14, remoteModTime: nil,
                              sha256: nil, updatedAt: Date().addingTimeInterval(5), error: nil),
            in: f.ledger)
        #expect(f.provider.status(of: f.file, expecting: content) == .uploading)

        UploadLedger.record(
            UploadLedgerEntry(key: partialKey, state: .uploaded, size: 14, remoteModTime: nil,
                              sha256: "aa11", updatedAt: Date().addingTimeInterval(5), error: nil),
            in: f.ledger)
        #expect(f.provider.status(of: f.file, expecting: content) == .uploaded)
    }

    @Test("An upload recorded under the hidden partial name confirms the renamed file")
    func recordedUnderPartialName() throws {
        // VerifiedCopy writes `.IMG_1.HEIC.sami-partial` and renames it once
        // it has been read back; the extension uploads the first name and
        // moves it on the server, so the ledger only ever has the first.
        let f = try fixture(); defer { f.cleanup() }
        let partialKey = "pcloud/Photos/2026/.IMG_1.HEIC.sami-partial"
        UploadLedger.record(
            UploadLedgerEntry(key: partialKey, state: .pending, size: 14, remoteModTime: nil,
                              sha256: nil, updatedAt: Date().addingTimeInterval(5), error: nil),
            in: f.ledger)
        #expect(f.provider.status(of: f.file, expecting: content) == .uploading)

        UploadLedger.record(
            UploadLedgerEntry(key: partialKey, state: .uploaded, size: 14, remoteModTime: nil,
                              sha256: "aa11", updatedAt: Date().addingTimeInterval(5), error: nil),
            in: f.ledger)
        #expect(f.provider.status(of: f.file, expecting: content) == .uploaded)

        // The partial entry is checked like any other: wrong bytes fail.
        UploadLedger.record(
            UploadLedgerEntry(key: partialKey, state: .uploaded, size: 14, remoteModTime: nil,
                              sha256: "ffff", updatedAt: Date().addingTimeInterval(5), error: nil),
            in: f.ledger)
        guard case .failed = f.provider.status(of: f.file, expecting: content) else {
            Issue.record("a checksum mismatch under the partial name must fail"); return
        }
    }

    @Test("An entry under the final name is preferred over the partial one")
    func finalNameWins() throws {
        let f = try fixture(); defer { f.cleanup() }
        UploadLedger.record(
            UploadLedgerEntry(key: "pcloud/Photos/2026/.IMG_1.HEIC.sami-partial", state: .failed,
                              size: 14, remoteModTime: nil, sha256: nil,
                              updatedAt: Date().addingTimeInterval(5), error: "old"),
            in: f.ledger)
        record(f, .uploaded)
        #expect(f.provider.status(of: f.file, expecting: content) == .uploaded)
    }

    @Test("A size or checksum that differs is refused")
    func mismatches() throws {
        let f = try fixture(); defer { f.cleanup() }
        record(f, .uploaded, size: 99)
        guard case .failed = f.provider.status(of: f.file, expecting: content) else {
            Issue.record("a size mismatch must fail"); return
        }
        record(f, .uploaded, sha: "ffff")
        guard case .failed = f.provider.status(of: f.file, expecting: content) else {
            Issue.record("a checksum mismatch must fail"); return
        }
    }

    @Test("Other providers' folders, and a missing ledger, can't be observed")
    func otherDestinations() throws {
        let other = try fixture(folder: "Dropbox"); defer { other.cleanup() }
        record(other, .uploaded)
        #expect(!other.provider.canObserveUploads(at: other.file))
        #expect(other.provider.status(of: other.file, expecting: content) == .unknown)

        let es = try fixture(); defer { es.cleanup() }
        let noLedger = EnterSpaceLedgerStatusProvider(directory: es.root.appendingPathComponent("absent"))
        #expect(!noLedger.canObserveUploads(at: es.file))
        #expect(!EnterSpaceLedgerStatusProvider(directory: nil).canObserveUploads(at: es.file))
    }

    @Test("End to end: a ledger-confirmed copy succeeds, a pending one is refused")
    func throughVerifiedCopy() async throws {
        let f = try fixture(); defer { f.cleanup() }
        let source = f.root.appendingPathComponent("source.bin")
        try Data("original bytes".utf8).write(to: source)
        let sha = try VerifiedCopy.sha256(of: source).0
        let destination = f.file.deletingLastPathComponent().appendingPathComponent("IMG_2.HEIC")
        func make(_ state: UploadLedgerEntry.State) {
            UploadLedger.record(
                UploadLedgerEntry(key: "pcloud/Photos/2026/IMG_2.HEIC", state: state, size: 14,
                                  remoteModTime: nil, sha256: sha,
                                  updatedAt: Date().addingTimeInterval(5), error: nil),
                in: f.ledger)
        }
        var confirmation = DestinationConfirmation.fake(ScriptedUploads([.unknown]))
        confirmation.provider = f.provider
        confirmation.classify = { _ in .fileProvider }

        make(.pending)
        await #expect(throws: ArchiveError.uploadTimedOut("IMG_2.HEIC")) {
            try await VerifiedCopy.copy(from: source, to: destination, confirmation: confirmation)
        }
        make(.uploaded)
        _ = try await VerifiedCopy.copy(from: source, to: destination, confirmation: confirmation)
    }
}
