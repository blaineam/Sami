import Foundation

// Deliberately no UIKit/AppKit imports (see VolumeInfo.swift).

/// Where a file written into a File Provider location has got to on its way
/// to the provider's remote.
nonisolated enum UploadStatus: Equatable, Sendable {
    /// The remote has it.
    case uploaded
    /// The provider is sending it now.
    case uploading
    /// Written to the provider's local replica, upload not started.
    case pending
    /// The provider gave up. Carries its message.
    case failed(String)
    /// Nothing observable says either way.
    case unknown
}

/// Reads the upload state of a file in a File Provider location.
///
/// The seam tests replace: a real File Provider cannot be driven from a
/// hermetic test, and the real signal differs per provider.
nonisolated protocol UploadStatusProvider: Sendable {
    /// Whether this provider's uploads can be observed from here at all.
    func canObserveUploads(at url: URL) -> Bool
    /// `expected` is what Sami wrote, so a provider that records what it
    /// stored can compare rather than just report.
    func status(of url: URL, expecting expected: ExpectedContent) -> UploadStatus
}

/// The bytes Sami wrote to a destination.
nonisolated struct ExpectedContent: Sendable, Equatable {
    var size: Int64
    var sha256: String
}

/// What Foundation exposes to a client app.
///
/// Only the `ubiquitousItem…` resource keys carry upload state, and the
/// system fills them in for iCloud Drive. A third-party File Provider
/// extension (Dropbox, Enter Space, …) reports `isUbiquitousItem == false`
/// for its items, so there is no client-visible "uploaded" flag for them:
/// `NSFileProviderItem.isUploaded` lives on the provider's side,
/// `NSFileProviderManager` only vends managers for the calling app's own
/// domains, and file coordination returns once the local replica is
/// readable, not once the remote has the bytes. Those items are `.unknown`.
nonisolated struct SystemUploadStatusProvider: UploadStatusProvider {
    func canObserveUploads(at url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true
    }

    func status(of url: URL, expecting expected: ExpectedContent) -> UploadStatus {
        let keys: Set<URLResourceKey> = [
            .isUbiquitousItemKey, .ubiquitousItemIsUploadedKey,
            .ubiquitousItemIsUploadingKey, .ubiquitousItemUploadingErrorKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys),
              values.isUbiquitousItem == true else { return .unknown }
        if let error = values.ubiquitousItemUploadingError {
            return .failed(error.localizedDescription)
        }
        if values.ubiquitousItemIsUploaded == true { return .uploaded }
        if values.ubiquitousItemIsUploading == true { return .uploading }
        return .pending
    }
}

/// Asks each provider in turn; the first that can observe `url` answers.
nonisolated struct CompositeUploadStatusProvider: UploadStatusProvider {
    var providers: [any UploadStatusProvider]

    func canObserveUploads(at url: URL) -> Bool {
        providers.contains { $0.canObserveUploads(at: url) }
    }

    func status(of url: URL, expecting expected: ExpectedContent) -> UploadStatus {
        providers.first { $0.canObserveUploads(at: url) }?
            .status(of: url, expecting: expected) ?? .unknown
    }
}

/// Holds the line between "the bytes are in the provider's local replica"
/// and "the destination has them". Only the second may let an original be
/// queued for deletion.
nonisolated struct DestinationConfirmation: Sendable {
    var classify: @Sendable (URL) -> VolumeKind = { VolumeInfo.classify($0) }
    var provider: any UploadStatusProvider = DestinationConfirmation.defaultProvider
    /// What to do with a File Provider location whose uploads can't be
    /// observed: refuse (true) or trust the provider (false). The user can
    /// choose to trust it; see ``trustUnobservableProviderKey``.
    var failsClosedWhenUnobservable: @Sendable () -> Bool = DestinationConfirmation.defaultFailsClosed
    var timeout: TimeInterval = 15 * 60
    var pollInterval: Duration = .milliseconds(500)

    /// UserDefaults key for the explicit opt-in.
    static let trustUnobservableProviderKey = "backup.trustUnobservableFileProviderUploads"

    static let system = DestinationConfirmation()

    /// iCloud Drive's own flags, then Enter Space's upload ledger.
    static let defaultProvider = CompositeUploadStatusProvider(providers: [
        SystemUploadStatusProvider(), EnterSpaceLedgerStatusProvider(),
    ])

    /// On iPhone/iPad/Vision the File Provider replica is a cache that a
    /// provider uploads from later, so an unobservable one is refused unless
    /// the user opted in. On macOS the behaviour is as it always was.
    static let defaultFailsClosed: @Sendable () -> Bool = {
        #if os(macOS)
        return false
        #else
        return !SamiAppDefaults.store.bool(forKey: trustUnobservableProviderKey)
        #endif
    }

    /// Before a run touches anything: refuse a destination that can't be
    /// confirmed, rather than failing photo by photo after compressing.
    func preflight(_ root: URL) throws {
        guard classify(root).mayRequireMaterialization else { return }
        if !provider.canObserveUploads(at: root), failsClosedWhenUnobservable() {
            throw ArchiveError.uploadNotConfirmable(root.lastPathComponent)
        }
    }

    /// Returns once `url` is confirmed stored at its destination, or throws.
    ///
    /// Non File Provider locations return at once. Waiting is bounded by
    /// `timeout`, reports each state it sees through `progress`, and ends
    /// with `CancellationError` when the task is cancelled.
    func confirmStored(
        at url: URL, expecting expected: ExpectedContent,
        progress: (@Sendable (UploadStatus) -> Void)? = nil
    ) async throws {
        guard classify(url).mayRequireMaterialization else { return }
        let name = url.lastPathComponent
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
        while true {
            try Task.checkCancellation()
            let status = provider.status(of: url, expecting: expected)
            progress?(status)
            switch status {
            case .uploaded:
                return
            case .failed(let message):
                throw ArchiveError.uploadFailed(name, message)
            case .unknown:
                if failsClosedWhenUnobservable() { throw ArchiveError.uploadNotConfirmable(name) }
                return
            case .pending, .uploading:
                break
            }
            if ContinuousClock.now >= deadline { throw ArchiveError.uploadTimedOut(name) }
            try await Task.sleep(for: pollInterval)
        }
    }
}

/// Enter Space's File Provider extension records every upload it finishes,
/// fails or starts in a ledger in a shared App Group (`UploadLedger`). An
/// item is confirmed only when its ledger entry says uploaded, is not older
/// than the file Sami wrote, and matches its size — and its SHA-256 when the
/// extension recorded one. No entry yet reads as pending; a mismatch fails.
///
/// How an item is recognised as Enter Space's is a path heuristic (a folder
/// named for the "Enter Space" domain in its URL) and the ledger key is the
/// item identifier "<remote>/<path>" matched against the end of the URL; both
/// are unverified on a device, and a miss only ever fails closed.
nonisolated struct EnterSpaceLedgerStatusProvider: UploadStatusProvider {
    var directory: URL? = UploadLedger.defaultDirectory()
    /// Slack for clocks and for the replica's mtime being set just before
    /// the upload finishes.
    var tolerance: TimeInterval = 2

    func canObserveUploads(at url: URL) -> Bool {
        guard let directory, FileManager.default.fileExists(atPath: directory.path) else { return false }
        return url.pathComponents.contains {
            let name = $0.lowercased()
            return name.contains("enter space") || name.contains("enterspace")
        }
    }

    func status(of url: URL, expecting expected: ExpectedContent) -> UploadStatus {
        guard canObserveUploads(at: url) else { return .unknown }
        guard let entry = entry(for: url) else { return .pending }
        switch entry.state {
        case .failed:
            return .failed(entry.error ?? "upload failed")
        case .pending:
            return .uploading
        case .uploaded:
            let written = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantFuture
            // An older upload of the same name is not this file's upload.
            guard entry.updatedAt.addingTimeInterval(tolerance) >= written else { return .pending }
            guard entry.size == expected.size else {
                return .failed("the remote has \(entry.size) bytes, expected \(expected.size)")
            }
            if let hash = entry.sha256, hash.lowercased() != expected.sha256.lowercased() {
                return .failed("the remote's checksum doesn't match")
            }
            return .uploaded
        }
    }

    /// The entry for `url`: under its own name, or under the hidden partial
    /// name `VerifiedCopy` wrote it as.
    ///
    /// The extension records an upload under the name the file had when its
    /// bytes went up, and the rename that follows is a server-side move
    /// that records nothing. A backup is written as `.IMG_1.HEIC.sami-partial`
    /// and renamed to `IMG_1.HEIC` once it has been read back, so its upload
    /// is in the ledger under the first name only — and a lookup of the
    /// final name alone waited the whole timeout for an entry that could
    /// never appear. The final name is still tried first: a file written
    /// straight to its name (or renamed before the extension saw it) is
    /// recorded there, and that entry is the newer one.
    private func entry(for url: URL) -> UploadLedgerEntry? {
        if let entry = entry(forPath: url) { return entry }
        return entry(forPath: VerifiedCopy.partialURL(for: url))
    }

    /// The longest tail of the URL's path that is a ledger key.
    private func entry(forPath url: URL) -> UploadLedgerEntry? {
        let components = url.standardizedFileURL.pathComponents.filter { $0 != "/" }
        for count in stride(from: min(components.count, 24), through: 2, by: -1) {
            let key = components.suffix(count).joined(separator: "/")
            if let entry = UploadLedger.entry(forKey: key, in: directory) { return entry }
        }
        return nil
    }
}
