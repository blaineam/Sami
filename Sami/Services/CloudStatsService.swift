import Foundation

/// Service for syncing aggregate optimization statistics across devices using iCloud Key-Value Storage
@MainActor
final class CloudStatsService {
    static let shared = CloudStatsService()

    private let store = NSUbiquitousKeyValueStore.default

    // Keys for iCloud KV store
    private enum Keys {
        static let totalItemsOptimized = "sami.stats.totalItemsOptimized"
        static let totalOriginalSize = "sami.stats.totalOriginalSize"
        static let totalOptimizedSize = "sami.stats.totalOptimizedSize"
        static let countByType = "sami.stats.countByType"
        static let lastSyncDate = "sami.stats.lastSyncDate"
    }

    private init() {
        // Listen for external changes from other devices
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(cloudStoreDidChange),
            name: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: store
        )

        // Initial sync
        store.synchronize()
    }

    @objc private func cloudStoreDidChange(_ notification: Notification) {
        // Stats updated from another device
        #if DEBUG
        print("☁️ Cloud stats updated from another device")
        #endif
        NotificationCenter.default.post(name: .cloudStatsDidUpdate, object: nil)
    }

    // MARK: - Read Stats

    var totalItemsOptimized: Int {
        Int(store.longLong(forKey: Keys.totalItemsOptimized))
    }

    var totalOriginalSize: Int64 {
        store.longLong(forKey: Keys.totalOriginalSize)
    }

    var totalOptimizedSize: Int64 {
        store.longLong(forKey: Keys.totalOptimizedSize)
    }

    var totalBytesSaved: Int64 {
        totalOriginalSize - totalOptimizedSize
    }

    var countByType: [String: Int] {
        if let data = store.data(forKey: Keys.countByType),
           let dict = try? JSONDecoder().decode([String: Int].self, from: data) {
            return dict
        }
        return [:]
    }

    var lastSyncDate: Date? {
        if let timestamp = store.object(forKey: Keys.lastSyncDate) as? Double {
            return Date(timeIntervalSince1970: timestamp)
        }
        return nil
    }

    // MARK: - Update Stats

    /// Whether cloud sync is enabled by user preference
    var isSyncEnabled: Bool {
        OptimizationSettings.load().enableCloudStatsSync
    }

    /// Valid media type keys for stats tracking
    private static let validTypes: Set<String> = [
        "raw", "heif", "jpeg", "png", "gif", "video", "pdf", "webp", "unknown"
    ]

    func recordOptimization(itemsSaved: Int, originalSize: Int64, optimizedSize: Int64, type: String) {
        guard isSyncEnabled else { return }

        // Validate type against allowlist to prevent dictionary pollution
        let sanitizedType = Self.validTypes.contains(type) ? type : "unknown"

        let currentItems = totalItemsOptimized
        let currentOriginal = totalOriginalSize
        let currentOptimized = totalOptimizedSize
        var currentCountByType = countByType

        // Update counts
        store.set(Int64(currentItems + itemsSaved), forKey: Keys.totalItemsOptimized)
        store.set(currentOriginal + originalSize, forKey: Keys.totalOriginalSize)
        store.set(currentOptimized + optimizedSize, forKey: Keys.totalOptimizedSize)

        // Update type count
        currentCountByType[sanitizedType, default: 0] += itemsSaved
        if let data = try? JSONEncoder().encode(currentCountByType) {
            store.set(data, forKey: Keys.countByType)
        }

        store.set(Date().timeIntervalSince1970, forKey: Keys.lastSyncDate)

        store.synchronize()

        let saved = originalSize - optimizedSize
        #if DEBUG
        print("☁️ Updated cloud stats: +\(itemsSaved) \(sanitizedType), +\(ByteCountFormatter.string(fromByteCount: saved, countStyle: .file))")
        #endif
    }

    func resetStats() {
        store.set(Int64(0), forKey: Keys.totalItemsOptimized)
        store.set(Int64(0), forKey: Keys.totalOriginalSize)
        store.set(Int64(0), forKey: Keys.totalOptimizedSize)
        if let emptyData = try? JSONEncoder().encode([String: Int]()) {
            store.set(emptyData, forKey: Keys.countByType)
        }
        store.set(Date().timeIntervalSince1970, forKey: Keys.lastSyncDate)
        store.synchronize()
    }

    // MARK: - Migration

    /// Merge local stats into cloud (can be called from multiple devices)
    func mergeLocalStats(totalItems: Int, totalOriginal: Int64, totalOptimized: Int64, typeBreakdown: [String: Int]) {
        guard isSyncEnabled else { return }

        // Check if this installation already migrated
        let migrationKey = "sami.stats.migrated"
        guard !UserDefaults.standard.bool(forKey: migrationKey) else {
            #if DEBUG
            print("☁️ Already migrated, skipping")
            #endif
            return
        }

        let currentItems = totalItemsOptimized
        let currentOriginal = totalOriginalSize
        let currentOptimized = totalOptimizedSize
        var currentCountByType = countByType

        // Merge counts
        store.set(Int64(currentItems + totalItems), forKey: Keys.totalItemsOptimized)
        store.set(currentOriginal + totalOriginal, forKey: Keys.totalOriginalSize)
        store.set(currentOptimized + totalOptimized, forKey: Keys.totalOptimizedSize)

        // Merge type counts (validate against allowlist)
        for (type, count) in typeBreakdown {
            let sanitizedType = Self.validTypes.contains(type) ? type : "unknown"
            currentCountByType[sanitizedType, default: 0] += count
        }
        if let data = try? JSONEncoder().encode(currentCountByType) {
            store.set(data, forKey: Keys.countByType)
        }

        store.set(Date().timeIntervalSince1970, forKey: Keys.lastSyncDate)
        store.synchronize()

        // Mark this installation as migrated
        UserDefaults.standard.set(true, forKey: migrationKey)

        let saved = totalOriginal - totalOptimized
        #if DEBUG
        print("☁️ Merged local stats: \(totalItems) items, \(ByteCountFormatter.string(fromByteCount: saved, countStyle: .file))")
        #endif
    }
}

// MARK: - Notification

extension Notification.Name {
    static let cloudStatsDidUpdate = Notification.Name("CloudStatsDidUpdate")
}
