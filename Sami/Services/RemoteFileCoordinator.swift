import Foundation
import os

/// Coordinates materialization (and best-effort eviction) of File Provider-backed files.
///
/// Many users store media in iCloud Drive, Dropbox, Box, or other File Provider extensions.
/// These extensions can keep files "dataless" on disk — present as placeholders but with
/// zero local bytes. Reading a dataless file transparently materializes it, but that
/// triggers a synchronous network fetch that can saturate the link, fail silently, and
/// leave large local copies behind after optimization.
///
/// This service gives us explicit control using cross-provider APIs (NSFileCoordinator +
/// the iCloud/FileManager ubiquity hooks), which work across iCloud Drive, most
/// third-party providers, and dataless files exposed via the unified File Provider
/// framework. The NSFileProviderManager identifier-based eviction path was attempted
/// earlier but its public surface is too provider-specific to rely on across vendors;
/// we fall back to NSFileCoordinator hints plus a ubiquity evict for iCloud.
actor RemoteFileCoordinator {
    enum CoordinatorError: LocalizedError {
        case materializationFailed(URL, Error)

        var errorDescription: String? {
            switch self {
            case .materializationFailed(let url, let error):
                return String(localized: "Couldn't download \(url.lastPathComponent) from its File Provider: \(error.localizedDescription)")
            }
        }
    }

    /// Materialize the file at `url` so it has local bytes available. No-op for local
    /// files. For iCloud Drive we use the ubiquity download API; for other File Provider
    /// extensions we use NSFileCoordinator with `.forUploading`, which triggers a
    /// materialization on the extension's side as a side effect.
    func materialize(_ url: URL) async throws {
        guard VolumeInfo.classify(url).mayRequireMaterialization else { return }

        // 1) iCloud Drive: direct ubiquity hook.
        if (try? url.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true {
            do {
                try FileManager.default.startDownloadingUbiquitousItem(at: url)
            } catch {
                throw CoordinatorError.materializationFailed(url, error)
            }
            try await waitForUbiquityDownload(url)
            return
        }

        // 2) Generic File Provider: NSFileCoordinator with a reading option that asks
        // the provider to materialize before returning. We don't actually need the bytes
        // here — the side effect (download trigger) is what matters.
        try await coordinateMaterialization(url)
    }

    /// Best-effort eviction of the local cached copy. Never throws, never blocks for long.
    /// Currently only iCloud Drive exposes a public eviction hook; third-party providers
    /// typically require their own UI. We attempt the iCloud path and log for others.
    func evictIfPossible(_ url: URL) async {
        guard VolumeInfo.classify(url).mayRequireMaterialization else { return }

        // iCloud, and on a Mac any File Provider's item, which reports itself
        // ubiquitous too: evictUbiquitousItem drops the local copy and leaves
        // the placeholder.
        if (try? url.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true {
            do {
                try FileManager.default.evictUbiquitousItem(at: url)
                Self.logger.notice("evicted \(url.lastPathComponent, privacy: .public)")
            } catch {
                Self.logger.notice("eviction refused for \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
            return
        }
        Self.logger.notice("eviction not available for \(url.lastPathComponent, privacy: .public)")
    }

    private static let logger = Logger(subsystem: "com.blainemiller.Sami", category: "Eviction")

    /// Convenience: materialize before running `block`, and evict after if requested.
    func withMaterialized<T>(
        _ url: URL,
        evictAfter: Bool,
        perform block: () async throws -> T
    ) async throws -> T {
        try await materialize(url)
        let result = try await block()
        if evictAfter {
            await evictIfPossible(url)
        }
        return result
    }

    // MARK: - Private

    /// Poll the ubiquitous download status until the item is materialized (or the timeout
    /// elapses). Timeout guards against networks that stall silently — better to fail fast
    /// than to hang the task forever.
    private func waitForUbiquityDownload(_ url: URL, timeout: TimeInterval = 120) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let keys: Set<URLResourceKey> = [
                .ubiquitousItemDownloadingStatusKey,
                .ubiquitousItemIsDownloadingKey
            ]
            guard let values = try? url.resourceValues(forKeys: keys) else { break }
            if values.ubiquitousItemDownloadingStatus == .current {
                return
            }
            try await Task.sleep(nanoseconds: 250_000_000)  // 0.25s
        }
        throw CoordinatorError.materializationFailed(
            url,
            NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError, userInfo: [
                NSLocalizedDescriptionKey: "Timed out waiting for \(url.lastPathComponent) to download."
            ])
        )
    }

    /// NSFileCoordinator-based materialization for non-iCloud File Provider backends.
    /// Reading with `.forUploading` asks the coordinator to produce a durable, fully-
    /// downloaded URL suitable for upload — which forces a materialization.
    private func coordinateMaterialization(_ url: URL) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let coordinator = NSFileCoordinator(filePresenter: nil)
            var coordinatorError: NSError?
            coordinator.coordinate(
                readingItemAt: url,
                options: [.forUploading],
                error: &coordinatorError
            ) { _ in
                // Reading the file triggers the provider to download. We don't need the
                // bytes; returning immediately is sufficient — coordination blocks until
                // the provider has made the item available.
            }
            if let coordinatorError {
                cont.resume(throwing: CoordinatorError.materializationFailed(url, coordinatorError))
            } else {
                cont.resume()
            }
        }
    }
}
