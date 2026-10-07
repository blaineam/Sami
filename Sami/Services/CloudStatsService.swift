import Foundation

/// Optimization totals, kept on this device and shared across the person's
/// devices through iCloud key-value storage.
///
/// ## One key per device
///
/// The first version kept one shared total and had every device read it, add
/// its own work and write it back. iCloud key-value storage resolves a
/// conflict by keeping the last write, so two devices finishing work near the
/// same time lost one device's additions — and a device that was offline lost
/// everything it did while away, the moment it came back and synced.
///
/// So each device owns one key, `sami.stats.device.<id>`, holding its own
/// totals, and nothing else ever writes it. The figures shown are the sum over
/// every device's key. Conflicts cannot lose counts because no two writers
/// share a key.
///
/// ## Local first
///
/// A device's totals are kept in its own defaults and published to iCloud
/// when sync is on. With sync off the screen still shows what this device did;
/// before, it showed nothing, because nothing was recorded at all.
///
/// ## Reset
///
/// Deleting other devices' keys would not stick: each would publish its
/// totals again on its next optimization. A reset writes a time instead, and a
/// device whose totals predate it zeroes them before it next reads or writes.
@MainActor
final class CloudStatsService {
    static let shared: CloudStatsService = {
        #if DEBUG
        if SamiUITestMode.isActive { return SamiUITestMode.makeCloudStats() }
        #endif
        return CloudStatsService()
    }()

    struct Totals: Codable, Equatable, Sendable {
        var items = 0
        var originalBytes: Int64 = 0
        var optimizedBytes: Int64 = 0
        var byType: [String: Int] = [:]
        var updated = Date(timeIntervalSince1970: 0)

        var isEmpty: Bool { items == 0 && originalBytes == 0 && optimizedBytes == 0 }

        static func + (left: Totals, right: Totals) -> Totals {
            Totals(
                items: left.items + right.items,
                originalBytes: left.originalBytes + right.originalBytes,
                optimizedBytes: left.optimizedBytes + right.optimizedBytes,
                byType: left.byType.merging(right.byType, uniquingKeysWith: +),
                updated: max(left.updated, right.updated))
        }
    }

    enum Keys {
        static let devicePrefix = "sami.stats.device."
        /// Whatever the old shared total held, imported once. A fixed name,
        /// so two devices importing it at the same moment write the same
        /// thing rather than counting it twice.
        static let legacyDevice = devicePrefix + "legacy"
        static let resetAt = "sami.stats.resetAt"

        static let legacyItems = "sami.stats.totalItemsOptimized"
        static let legacyOriginal = "sami.stats.totalOriginalSize"
        static let legacyOptimized = "sami.stats.totalOptimizedSize"
        static let legacyByType = "sami.stats.countByType"

        // Local.
        static let deviceID = "sami.stats.deviceID"
        static let local = "sami.stats.local"
        static let legacyImported = "sami.stats.legacyImported"
        /// Set by the first version once it had merged this device's
        /// SwiftData history into the shared total.
        static let migrated = "sami.stats.migrated"
    }

    private let cloud: CloudKeyValueStore
    private let defaults: UserDefaults
    private let syncEnabled: @MainActor () -> Bool

    init(
        cloud: CloudKeyValueStore = NSUbiquitousKeyValueStore.default,
        defaults: UserDefaults = .standard,
        syncEnabled: @escaping @MainActor () -> Bool = { OptimizationSettings.load().enableCloudStatsSync }
    ) {
        self.cloud = cloud
        self.defaults = defaults
        self.syncEnabled = syncEnabled

        if let store = cloud as? NSUbiquitousKeyValueStore {
            NotificationCenter.default.addObserver(
                self, selector: #selector(cloudStoreDidChange),
                name: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: store)
        }
        cloud.synchronize()
        importLegacyTotals()
    }

    @objc private func cloudStoreDidChange(_ notification: Notification) {
        NotificationCenter.default.post(name: .cloudStatsDidUpdate, object: nil)
    }

    var isSyncEnabled: Bool { syncEnabled() }

    // MARK: - Reading

    /// Every device's totals added together, or just this device's when sync
    /// is off.
    var totals: Totals {
        applyResetIfNeeded()
        var sum = local
        guard isSyncEnabled else { return sum }
        let resetAt = self.resetAt
        let ownKey = Keys.devicePrefix + deviceID
        for key in cloud.dictionaryRepresentation.keys
        where key.hasPrefix(Keys.devicePrefix) && key != ownKey {
            guard let other = decode(cloud.data(forKey: key)) else { continue }
            // A device that has not synced since a reset still holds its old
            // totals; they are left out until it catches up and zeroes them.
            if let resetAt, other.updated < resetAt { continue }
            sum = sum + other
        }
        return sum
    }

    var totalItemsOptimized: Int { totals.items }
    var totalOriginalSize: Int64 { totals.originalBytes }
    var totalOptimizedSize: Int64 { totals.optimizedBytes }
    var totalBytesSaved: Int64 { totals.originalBytes - totals.optimizedBytes }
    var countByType: [String: Int] { totals.byType }
    var lastSyncDate: Date? { totals.updated.timeIntervalSince1970 > 1 ? totals.updated : nil }

    // MARK: - Recording

    /// The name a type is counted under.
    ///
    /// Matched without regard to letter case. The first version compared the
    /// type's display name — "JPEG", "Video" — against a lowercase list, so
    /// every optimization it ever recorded was filed under "unknown".
    nonisolated static func typeName(_ raw: String) -> String {
        MediaResourceType.allCases.first { $0.rawValue.caseInsensitiveCompare(raw) == .orderedSame }?
            .rawValue ?? MediaResourceType.unknown.rawValue
    }

    /// The type a file of this extension is counted under.
    nonisolated static func typeName(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "jpg", "jpeg": MediaResourceType.jpeg.rawValue
        case "heic", "heif": MediaResourceType.heif.rawValue
        case "png": MediaResourceType.png.rawValue
        case "gif": MediaResourceType.gif.rawValue
        case "webp": MediaResourceType.webp.rawValue
        case "pdf": MediaResourceType.pdf.rawValue
        case "mp4", "mov", "m4v", "webm", "mkv": MediaResourceType.video.rawValue
        case "dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2": MediaResourceType.raw.rawValue
        default: MediaResourceType.unknown.rawValue
        }
    }

    func recordOptimization(itemsSaved: Int, originalSize: Int64, optimizedSize: Int64, type: String) {
        applyResetIfNeeded()
        var totals = local
        totals.items += itemsSaved
        totals.originalBytes += originalSize
        totals.optimizedBytes += optimizedSize
        totals.byType[Self.typeName(type), default: 0] += itemsSaved
        totals.updated = Date()
        save(totals)
    }

    /// Records one file, from any actor, typed by its name. Only a file that
    /// actually got smaller counts: the totals are of work that saved space.
    nonisolated static func record(original: Int, optimized: Int, filename: String) async {
        guard optimized < original else { return }
        let type = typeName(forExtension: (filename as NSString).pathExtension)
        await MainActor.run {
            shared.recordOptimization(
                itemsSaved: 1, originalSize: Int64(original), optimizedSize: Int64(optimized), type: type)
        }
    }

    /// Zeroes the totals on every device.
    func resetStats() {
        let now = Date()
        if isSyncEnabled {
            cloud.set(now.timeIntervalSince1970, forKey: Keys.resetAt)
            cloud.removeObject(forKey: Keys.legacyDevice)
        }
        save(Totals(updated: now))
    }

    /// Adds this device's history from before the totals were kept, once.
    ///
    /// Skipped when the first version already merged it into the shared
    /// total, or when that total exists at all: it was kept by recording each
    /// optimization as it happened, so it holds this device's history already,
    /// and adding the records again would count them twice.
    func mergeLocalStats(totalItems: Int, totalOriginal: Int64, totalOptimized: Int64, typeBreakdown: [String: Int]) {
        guard !defaults.bool(forKey: Keys.migrated) else { return }
        defaults.set(true, forKey: Keys.migrated)
        guard cloud.data(forKey: Keys.legacyDevice) == nil,
              cloud.longLong(forKey: Keys.legacyItems) == 0
        else { return }

        applyResetIfNeeded()
        var totals = local
        totals.items += totalItems
        totals.originalBytes += totalOriginal
        totals.optimizedBytes += totalOptimized
        for (type, count) in typeBreakdown {
            totals.byType[Self.typeName(type), default: 0] += count
        }
        totals.updated = Date()
        save(totals)
    }

    // MARK: - Storage

    var deviceID: String {
        if let id = defaults.string(forKey: Keys.deviceID) { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: Keys.deviceID)
        return id
    }

    private var local: Totals {
        decode(defaults.data(forKey: Keys.local)) ?? Totals()
    }

    private var resetAt: Date? {
        guard isSyncEnabled else { return nil }
        let stamp = cloud.double(forKey: Keys.resetAt)
        return stamp > 0 ? Date(timeIntervalSince1970: stamp) : nil
    }

    private func save(_ totals: Totals) {
        guard let data = try? JSONEncoder().encode(totals) else { return }
        defaults.set(data, forKey: Keys.local)
        guard isSyncEnabled else { return }
        cloud.set(data, forKey: Keys.devicePrefix + deviceID)
        cloud.synchronize()
    }

    private func decode(_ data: Data?) -> Totals? {
        data.flatMap { try? JSONDecoder().decode(Totals.self, from: $0) }
    }

    private func applyResetIfNeeded() {
        guard let resetAt, local.updated < resetAt else { return }
        save(Totals(updated: resetAt))
    }

    /// The first version's shared total, as a device of its own.
    private func importLegacyTotals() {
        guard isSyncEnabled, !defaults.bool(forKey: Keys.legacyImported) else { return }
        defer { defaults.set(true, forKey: Keys.legacyImported) }
        guard cloud.data(forKey: Keys.legacyDevice) == nil, resetAt == nil else { return }

        let items = Int(cloud.longLong(forKey: Keys.legacyItems))
        guard items > 0 else { return }
        var byType: [String: Int] = [:]
        if let data = cloud.data(forKey: Keys.legacyByType),
           let counts = try? JSONDecoder().decode([String: Int].self, from: data) {
            for (type, count) in counts { byType[Self.typeName(type), default: 0] += count }
        }
        // Dated at the epoch, not now: any reset made later outranks it.
        let legacy = Totals(
            items: items,
            originalBytes: cloud.longLong(forKey: Keys.legacyOriginal),
            optimizedBytes: cloud.longLong(forKey: Keys.legacyOptimized),
            byType: byType,
            updated: Date(timeIntervalSince1970: 1))
        if let data = try? JSONEncoder().encode(legacy) {
            cloud.set(data, forKey: Keys.legacyDevice)
            cloud.synchronize()
        }
    }
}

/// The parts of `NSUbiquitousKeyValueStore` the service uses, so tests can
/// stand in for iCloud.
protocol CloudKeyValueStore: AnyObject {
    var dictionaryRepresentation: [String: Any] { get }
    func data(forKey key: String) -> Data?
    func longLong(forKey key: String) -> Int64
    func double(forKey key: String) -> Double
    func set(_ value: Data?, forKey key: String)
    func set(_ value: Double, forKey key: String)
    func removeObject(forKey key: String)
    @discardableResult func synchronize() -> Bool
}

extension NSUbiquitousKeyValueStore: CloudKeyValueStore {}

// MARK: - Notification

extension Notification.Name {
    static let cloudStatsDidUpdate = Notification.Name("CloudStatsDidUpdate")
}
