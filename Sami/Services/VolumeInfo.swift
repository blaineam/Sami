import Foundation

// Deliberately no UIKit/AppKit imports — pulling either in taints the file with implicit
// @MainActor isolation inference under Swift 6 concurrency, which then trips up calls
// from the BackupService and RemoteFileCoordinator actors.

/// Describes the kind of storage a URL lives on. Different volumes need different
/// handling: network volumes must not be saturated, remote File Provider items need
/// materialization, and internal SSDs can safely run many parallel operations.
enum VolumeKind: Sendable {
    case internalStorage        // Built-in SSD / device storage
    case externalLocal          // External SSD, USB drive, Thunderbolt SSD
    case network                // SMB, NFS, AFP, WebDAV — anything NSURLVolumeIsLocalKey reports false
    case fileProvider           // NSFileProviderExtension-backed storage (iCloud Drive, Dropbox, Box, etc.)
    case unknown

    /// Default parallelism ceiling for batch operations on this volume kind.
    /// Network volumes get 1 to avoid saturating the link; File Provider gets 2 to
    /// keep materialization pipelined but bounded; local storage uses larger limits.
    nonisolated func recommendedConcurrency(userOverride: Int? = nil) -> Int {
        if let userOverride, userOverride > 0 {
            return userOverride
        }
        switch self {
        case .internalStorage: return 4
        case .externalLocal: return 3
        case .network: return 1
        case .fileProvider: return 2
        case .unknown: return 2
        }
    }

    nonisolated var displayName: String {
        switch self {
        case .internalStorage: return "Internal"
        case .externalLocal: return "External"
        case .network: return "Network"
        case .fileProvider: return "Cloud / File Provider"
        case .unknown: return "Unknown"
        }
    }

    nonisolated var icon: String {
        switch self {
        case .internalStorage: return "internaldrive"
        case .externalLocal: return "externaldrive"
        case .network: return "network"
        case .fileProvider: return "cloud"
        case .unknown: return "questionmark.circle"
        }
    }

    /// True when materialization APIs should be considered (NSFileProviderManager).
    nonisolated var mayRequireMaterialization: Bool {
        // Pattern-matched rather than `== .fileProvider` to dodge Swift 6's complaint
        // about the implicit Equatable conformance being main-actor isolated.
        if case .fileProvider = self { return true }
        return false
    }

    /// True when the caller should throttle aggressively to avoid saturating the link.
    nonisolated var isBandwidthSensitive: Bool {
        switch self {
        case .network, .fileProvider: return true
        default: return false
        }
    }
}

/// Detects volume kind for a URL. Wraps the Foundation URL resource-value APIs,
/// with a File-Provider probe on top (NSFileProviderManager only knows about provider
/// URLs on macOS 11+ / iOS 14+).
enum VolumeInfo {
    /// Classify the volume hosting `url`. Falls back to `.unknown` on failure — callers
    /// should treat unknown conservatively (throttle, don't assume local).
    nonisolated static func classify(_ url: URL) -> VolumeKind {
        // Step 1: check if the URL represents a File Provider item. This takes precedence
        // because File Provider storage sits on the local volume but behaves like network
        // storage for materialization purposes.
        if isFileProviderURL(url) {
            return .fileProvider
        }

        // Step 2: use URLResourceKey for local vs. remote classification.
        let keys: Set<URLResourceKey> = [
            .volumeIsLocalKey,
            .volumeIsInternalKey,
            .volumeIsRemovableKey,
            .volumeIsEjectableKey
        ]

        guard let values = try? url.resourceValues(forKeys: keys) else {
            return .unknown
        }

        if values.volumeIsLocal == false {
            return .network
        }

        if values.volumeIsInternal == true {
            return .internalStorage
        }

        // Local but not internal: external drive (USB / Thunderbolt / eSATA / etc.).
        return .externalLocal
    }

    /// Heuristic: File Provider URLs live under the user's Mobile Documents / File Provider
    /// staging area, or carry the `NSURLFileProviderDomainIdentifier` metadata. We also
    /// recognize Library/CloudStorage on macOS 12+.
    private nonisolated static func isFileProviderURL(_ url: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().path

        // macOS File Provider mount points
        if path.contains("/Library/CloudStorage/") { return true }
        if path.contains("/Mobile Documents/") { return true }        // iCloud Drive
        if path.contains("/Library/Mobile Documents/") { return true }

        // iOS: third-party providers vend URLs under LiveFiles or the
        // extension's "File Provider Storage". (Layouts as documented by
        // Apple's File Provider docs; not verified on a device here.)
        if path.contains("/LiveFiles/com.apple.filesystems.UserFS.FileProvider") { return true }
        if path.contains("/File Provider Storage/") { return true }

        // Look for file-provider-specific resource value (available on macOS 14+ / iOS 17+)
        if #available(macOS 14.0, iOS 17.0, *) {
            if let values = try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]),
               values.fileResourceIdentifier != nil {
                // Further check: isUbiquitousItem indicates iCloud Drive
                if let ubiquitous = try? url.resourceValues(forKeys: [.isUbiquitousItemKey]),
                   ubiquitous.isUbiquitousItem == true {
                    return true
                }
            }
        }

        return false
    }

    /// Free space in bytes for the volume containing `url`, or nil if unavailable.
    nonisolated static func availableBytes(at url: URL) -> Int64? {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
        return values.volumeAvailableCapacityForImportantUsage
    }

    /// Volume localized name, for display purposes.
    nonisolated static func volumeName(at url: URL) -> String? {
        let keys: Set<URLResourceKey> = [.volumeLocalizedNameKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
        return values.volumeLocalizedName
    }
}

/// Bounded-concurrency gate for batch work. Used to throttle optimization on
/// bandwidth-sensitive volumes (network, File Provider) so we don't saturate the link.
actor ConcurrencyGate {
    private var inFlight: Int = 0
    private var pending: [CheckedContinuation<Void, Never>] = []
    let limit: Int

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    /// Blocks until a slot is available, then increments the in-flight counter.
    /// Pair every `acquire()` with exactly one `release()` (using `defer`).
    func acquire() async {
        if inFlight < limit {
            inFlight += 1
            return
        }
        await withCheckedContinuation { cont in
            pending.append(cont)
        }
        // `release()` handed its slot straight to this waiter, so `inFlight`
        // already counts it. Counting it again here — after a fresh caller
        // could have taken the slot the release appeared to free — let more
        // than `limit` through.
    }

    func release() {
        if pending.isEmpty {
            inFlight = max(0, inFlight - 1)
        } else {
            // Pass the slot to the longest waiter rather than freeing it.
            pending.removeFirst().resume()
        }
    }

}
