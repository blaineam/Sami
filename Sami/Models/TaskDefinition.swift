import Foundation
import Photos
import Security

// MARK: - Task Definition

/// A task definition represents a reusable optimization configuration
/// with its own rules for filtering and processing media
struct TaskDefinition: Identifiable, Codable, Equatable, Hashable, Sendable {
    let id: UUID
    var name: String
    var description: String?
    var createdDate: Date
    var lastRunDate: Date?
    var isEnabled: Bool

    // MARK: - Source
    var sourceType: TaskSourceType

    // MARK: - Album Rules
    var albumRules: [AlbumRule]

    // MARK: - Media Type Filters
    var mediaTypeFilter: MediaTypeFilter

    // MARK: - Optimization Settings (per-task)
    var optimizationConfig: TaskOptimizationConfig

    // MARK: - Automation Rules
    var automationRules: AutomationRules?

    // MARK: - Preview Behavior
    var requirePreviewBeforeOptimization: Bool

    // MARK: - Notifications
    var notifyOnSuccess: Bool
    var notifyOnFailure: Bool

    // MARK: - Last Run Summary (non-persisted convenience, populated at runtime)
    var lastRunSummary: OptimizationSummary?

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    init(name: String, sourceType: TaskSourceType = .photosLibrary) {
        self.id = UUID()
        self.name = name
        self.sourceType = sourceType
        self.createdDate = Date()
        self.isEnabled = true
        self.albumRules = []
        self.mediaTypeFilter = MediaTypeFilter()
        self.optimizationConfig = TaskOptimizationConfig()
        self.requirePreviewBeforeOptimization = true
        self.notifyOnSuccess = true
        self.notifyOnFailure = true
    }

    // MARK: - Backwards Compatibility

    private enum CodingKeys: String, CodingKey {
        case id, name, description, createdDate, lastRunDate, lastRunSummary, isEnabled
        case sourceType, albumRules, mediaTypeFilter, optimizationConfig
        case automationRules, requirePreviewBeforeOptimization
        case notifyOnSuccess, notifyOnFailure
        case sendCompletionNotifications // Old property for migration
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        createdDate = try container.decode(Date.self, forKey: .createdDate)
        lastRunDate = try container.decodeIfPresent(Date.self, forKey: .lastRunDate)
        // Optional, and never fatal: tasks saved before it was kept have none.
        lastRunSummary = try? container.decodeIfPresent(OptimizationSummary.self, forKey: .lastRunSummary)
        isEnabled = try container.decode(Bool.self, forKey: .isEnabled)
        sourceType = try container.decode(TaskSourceType.self, forKey: .sourceType)
        albumRules = try container.decode([AlbumRule].self, forKey: .albumRules)
        mediaTypeFilter = try container.decode(MediaTypeFilter.self, forKey: .mediaTypeFilter)
        optimizationConfig = try container.decode(TaskOptimizationConfig.self, forKey: .optimizationConfig)
        automationRules = try container.decodeIfPresent(AutomationRules.self, forKey: .automationRules)
        requirePreviewBeforeOptimization = try container.decode(Bool.self, forKey: .requirePreviewBeforeOptimization)

        // Migrate old notification setting if present
        if let oldSetting = try? container.decode(Bool.self, forKey: .sendCompletionNotifications) {
            notifyOnSuccess = oldSetting
            notifyOnFailure = oldSetting
        } else {
            notifyOnSuccess = try container.decodeIfPresent(Bool.self, forKey: .notifyOnSuccess) ?? true
            notifyOnFailure = try container.decodeIfPresent(Bool.self, forKey: .notifyOnFailure) ?? true
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(description, forKey: .description)
        try container.encode(createdDate, forKey: .createdDate)
        try container.encodeIfPresent(lastRunDate, forKey: .lastRunDate)
        try container.encodeIfPresent(lastRunSummary, forKey: .lastRunSummary)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encode(sourceType, forKey: .sourceType)
        try container.encode(albumRules, forKey: .albumRules)
        try container.encode(mediaTypeFilter, forKey: .mediaTypeFilter)
        try container.encode(optimizationConfig, forKey: .optimizationConfig)
        try container.encodeIfPresent(automationRules, forKey: .automationRules)
        try container.encode(requirePreviewBeforeOptimization, forKey: .requirePreviewBeforeOptimization)
        try container.encode(notifyOnSuccess, forKey: .notifyOnSuccess)
        try container.encode(notifyOnFailure, forKey: .notifyOnFailure)
        // Don't encode sendCompletionNotifications - it's deprecated
    }

    // MARK: - Persistence
    static let userDefaultsKey = "com.sami.taskDefinitions"
    private static let keychainKey = "com.sami.taskDefinitions.data"
    /// The Keychain service task definitions are stored under. A unit-test
    /// host gets a service of its own, so tests never read the person's real
    /// tasks — on a Mac, reading those from a differently signed test build
    /// raised a Keychain prompt that hung the test host at launch.
    static let keychainService = SamiTestHost.isActive ? "com.sami.tasks.unit-tests"
        : SamiUITestMode.isActive ? "com.sami.tasks.ui-tests" : "com.sami.tasks"

    /// `keychainService` and `defaults` exist so tests can persist into their
    /// own Keychain service and defaults suite; production takes the defaults.
    static func saveAll(
        _ tasks: [TaskDefinition],
        keychainService: String = keychainService, defaults: UserDefaults = SamiAppDefaults.store
    ) {
        guard let encoded = try? JSONEncoder().encode(tasks) else { return }
        // Store in Keychain for encrypted at-rest storage
        let deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainKey
        ]
        SecItemDelete(deleteQuery as CFDictionary)

        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainKey,
            kSecValueData as String: encoded,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        var status = SecItemAdd(addQuery as CFDictionary, nil)
        // Retry once on transient failure (e.g. errSecDuplicateItem after partial delete)
        if status == errSecDuplicateItem {
            SecItemDelete(deleteQuery as CFDictionary)
            status = SecItemAdd(addQuery as CFDictionary, nil)
        }
        if status != errSecSuccess {
            // Fall back to UserDefaults to prevent silent data loss
            // (task definitions contain config, not secrets — bookmarks are in Keychain separately)
            defaults.set(encoded, forKey: userDefaultsKey)
        } else {
            // Clean up legacy UserDefaults entry
            defaults.removeObject(forKey: userDefaultsKey)
        }
    }

    static func loadAll(
        keychainService: String = keychainService, defaults: UserDefaults = SamiAppDefaults.store
    ) -> [TaskDefinition] {
        // Try Keychain first
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainKey,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        if status == errSecSuccess, let data = result as? Data,
           let tasks = try? JSONDecoder().decode([TaskDefinition].self, from: data) {
            return tasks
        }

        // Migrate from UserDefaults if present
        if let data = defaults.data(forKey: userDefaultsKey),
           let tasks = try? JSONDecoder().decode([TaskDefinition].self, from: data) {
            // Migrate to Keychain
            saveAll(tasks, keychainService: keychainService, defaults: defaults)
            return tasks
        }

        return []
    }
}

// MARK: - Task Source Type

enum TaskSourceType: Codable, Equatable, Hashable, Sendable {
    case photosLibrary
    case localFolder(bookmark: Data?, options: FolderSourceOptions = FolderSourceOptions())

    var displayName: String {
        switch self {
        case .photosLibrary: return "Photos Library"
        case .localFolder: return "Local Folder"
        }
    }

    var icon: String {
        switch self {
        case .photosLibrary: return "photo.on.rectangle"
        case .localFolder(_, let options):
            if options.watchForChanges { return "folder.badge.gearshape" }
            return "folder"
        }
    }

    /// Convenience accessor for the folder bookmark key (only valid for .localFolder).
    var folderBookmark: Data? {
        if case .localFolder(let bookmark, _) = self { return bookmark }
        return nil
    }

    /// Convenience accessor for the folder options (only valid for .localFolder).
    var folderOptions: FolderSourceOptions? {
        if case .localFolder(_, let options) = self { return options }
        return nil
    }

    // Backward-compatible decoder: older saved tasks used `.localFolder(bookmark:)` without options.
    private enum CodingKeys: String, CodingKey {
        case type, bookmark, options
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "photosLibrary":
            self = .photosLibrary
        case "localFolder":
            let bookmark = try container.decodeIfPresent(Data.self, forKey: .bookmark)
            let options = try container.decodeIfPresent(FolderSourceOptions.self, forKey: .options)
                ?? FolderSourceOptions()
            self = .localFolder(bookmark: bookmark, options: options)
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: container,
                debugDescription: "Unknown TaskSourceType: \(type)"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .photosLibrary:
            try container.encode("photosLibrary", forKey: .type)
        case .localFolder(let bookmark, let options):
            try container.encode("localFolder", forKey: .type)
            try container.encodeIfPresent(bookmark, forKey: .bookmark)
            try container.encode(options, forKey: .options)
        }
    }
}

// MARK: - Folder Source Options

/// Per-folder options for local folder tasks.
struct FolderSourceOptions: Codable, Equatable, Hashable, Sendable {
    /// When true, the folder is monitored and changes trigger automatic re-scans/runs.
    var watchForChanges: Bool = false
    /// Debounce interval (seconds) before acting on detected file system changes.
    var watchDebounceInterval: TimeInterval = 10
    /// When the source lives on a network volume, cap concurrency to avoid saturating the link.
    var networkVolumeMaxConcurrency: Int = 1
    /// When processing File Provider items, evict local copies after successful optimization.
    var evictAfterOptimization: Bool = false
    /// Re-run only on files modified since the last successful run (watched mode).
    var processOnlyChangedFiles: Bool = true

    init(
        watchForChanges: Bool = false,
        watchDebounceInterval: TimeInterval = 10,
        networkVolumeMaxConcurrency: Int = 1,
        evictAfterOptimization: Bool = false,
        processOnlyChangedFiles: Bool = true
    ) {
        self.watchForChanges = watchForChanges
        self.watchDebounceInterval = watchDebounceInterval
        self.networkVolumeMaxConcurrency = networkVolumeMaxConcurrency
        self.evictAfterOptimization = evictAfterOptimization
        self.processOnlyChangedFiles = processOnlyChangedFiles
    }
}

// MARK: - Task Status (runtime only, not persisted)

enum TaskStatus: Equatable, Sendable {
    case idle
    case scanning(found: Int)
    case running(progress: OptimizationProgress)
    case paused(progress: OptimizationProgress)
    case completed(summary: OptimizationSummary)
    case failed(error: String)
}

// MARK: - Favorite Filter

enum FavoriteFilter: String, Codable, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case favoritedOnly = "Favorited Only"
    case unfavoritedOnly = "Unfavorited Only"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .all: return "heart.slash"
        case .favoritedOnly: return "heart.fill"
        case .unfavoritedOnly: return "heart"
        }
    }
}

// MARK: - Album Membership Filter

enum AlbumMembershipFilter: String, Codable, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case inAlbumOnly = "In Album Only"
    case notInAlbumOnly = "Not in Album Only"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .all: return "rectangle.stack"
        case .inAlbumOnly: return "rectangle.stack.fill"
        case .notInAlbumOnly: return "rectangle.stack.badge.minus"
        }
    }
}

// MARK: - Album Rule

/// Rules for including/excluding albums in a task
struct AlbumRule: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var albumIdentifier: String  // PHAssetCollection.localIdentifier
    var albumTitle: String
    var ruleType: AlbumRuleType

    init(albumIdentifier: String, albumTitle: String, ruleType: AlbumRuleType) {
        self.id = UUID()
        self.albumIdentifier = albumIdentifier
        self.albumTitle = albumTitle
        self.ruleType = ruleType
    }
}

enum AlbumRuleType: String, Codable, CaseIterable, Identifiable, Sendable {
    case include = "Include"
    case exclude = "Exclude"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .include: return "checkmark.circle.fill"
        case .exclude: return "xmark.circle.fill"
        }
    }

    var color: String {
        switch self {
        case .include: return "green"
        case .exclude: return "red"
        }
    }
}

// MARK: - Media Type Filter

/// Filter configuration for media types
struct MediaTypeFilter: Codable, Equatable, Sendable {
    // Main media types
    var includePhotos: Bool = true
    var includeVideos: Bool = true
    var includePDFs: Bool = true

    // Photo sub-types
    var includeRAW: Bool = true
    var includeJPEG: Bool = true
    var includePNG: Bool = true
    var includeHEIF: Bool = false  // Already optimized
    var includeGIF: Bool = true

    // Video filters
    var minVideoDuration: TimeInterval?  // nil = no minimum
    var maxVideoDuration: TimeInterval?  // nil = no maximum

    // Size filters
    var minFileSize: Int64 = 5 * 1024 * 1024  // 5MB default
    var maxFileSize: Int64?  // nil = no maximum

    // Date filters
    var olderThan: TimeWindow = .oneMonth
    var newerThan: Date?  // Optional lower bound

    // Special filters
    var favoriteFilter: FavoriteFilter = .unfavoritedOnly
    var albumMembershipFilter: AlbumMembershipFilter = .all
    var excludeLivePhotos: Bool = true
    var includeScreenshots: Bool = false

    // Legacy computed property for backwards compatibility
    var excludeFavorites: Bool {
        favoriteFilter == .unfavoritedOnly
    }

    /// Check if a media asset matches this filter
    func matches(_ asset: MediaAsset) -> Bool {
        // Check media type
        if asset.isImage && !includePhotos { return false }
        if asset.isVideo && !includeVideos { return false }

        // Check resource type for photos
        if asset.isImage {
            switch asset.resourceType {
            case .raw: if !includeRAW { return false }
            case .jpeg: if !includeJPEG { return false }
            case .png: if !includePNG { return false }
            // A Live Photo's still is HEIF; whether Live Photos are
            // included is the Live Photo setting's call, not this one's.
            case .heif: if !includeHEIF && !asset.isLivePhoto { return false }
            case .gif: if !includeGIF { return false }
            default: break
            }
        }

        // Check file size
        if asset.fileSize < minFileSize { return false }
        if let maxSize = maxFileSize, asset.fileSize > maxSize { return false }

        // Check video duration
        if asset.isVideo {
            if let minDuration = minVideoDuration, asset.duration < minDuration { return false }
            if let maxDuration = maxVideoDuration, asset.duration > maxDuration { return false }
        }

        // Check date
        if let creationDate = asset.creationDate {
            let cutoffDate = olderThan.date
            if creationDate > cutoffDate { return false }

            if let newerThanDate = newerThan, creationDate < newerThanDate { return false }
        }

        // Check favorites
        switch favoriteFilter {
        case .all: break
        case .favoritedOnly: if !asset.isFavorite { return false }
        case .unfavoritedOnly: if asset.isFavorite { return false }
        }

        // Check album membership
        switch albumMembershipFilter {
        case .all: break
        case .inAlbumOnly: if !asset.isInAlbum { return false }
        case .notInAlbumOnly: if asset.isInAlbum { return false }
        }

        // Check live photos
        if excludeLivePhotos && asset.isLivePhoto { return false }

        return true
    }
}

// MARK: - Task Optimization Config

/// Optimization settings specific to a task (subset of global settings)
struct TaskOptimizationConfig: Codable, Equatable, Sendable {
    // Image settings
    var rawOutputFormat: OutputFormat = .heifMax
    var imageQuality: Double = 0.85
    var preserveImageHDR: Bool = true
    /// Optional so tasks saved before this existed still decode.
    var visuallyLosslessImages: Bool?

    // Video settings
    var videoCodec: VideoCodec = .hevc
    var maxVideoResolution: VideoResolution = .fhd1080
    var maxFrameRate: MaxFrameRate = .unlimited
    var autoVideoQuality: Bool = true
    var videoQuality: Double = 0.7
    var preserveVideoHDR: Bool = true
    var visuallyLosslessVideo: Bool?

    // PDF settings
    var pdfImageQuality: Double = 0.80

    // Backup
    var createBackup: Bool = false
    var backupFolderBookmark: Data?
    /// Optional so tasks saved before these existed still decode — a
    /// synthesized decoder ignores defaults and fails on a missing key.
    var deleteVerifiedOriginalsStored: Bool?
    var livePhotoHandlingStored: LivePhotoHandling?

    /// Delete the library originals once their backup has been verified,
    /// rather than leaving them in the Deletion Queue for review. Nothing in
    /// iCloud gets smaller until they are deleted.
    var deleteVerifiedOriginals: Bool {
        get { deleteVerifiedOriginalsStored ?? false }
        set { deleteVerifiedOriginalsStored = newValue }
    }

    var livePhotoHandling: LivePhotoHandling {
        get { livePhotoHandlingStored ?? .skip }
        set { livePhotoHandlingStored = newValue }
    }

    /// Convert to full OptimizationSettings for use with existing services
    nonisolated func toOptimizationSettings(baseSettings: OptimizationSettings? = nil) -> OptimizationSettings {
        var settings = baseSettings ?? OptimizationSettings()

        settings.rawOutputFormat = rawOutputFormat
        settings.imageQuality = imageQuality
        settings.preserveImageHDR = preserveImageHDR
        settings.visuallyLosslessImagesStored = visuallyLosslessImages

        settings.videoCodec = videoCodec
        settings.maxVideoResolution = maxVideoResolution
        settings.maxFrameRate = maxFrameRate
        settings.autoVideoQuality = autoVideoQuality
        settings.videoQuality = videoQuality
        settings.preserveVideoHDR = preserveVideoHDR
        settings.visuallyLosslessVideoStored = visuallyLosslessVideo

        settings.pdfImageQuality = pdfImageQuality

        settings.createBackup = createBackup
        settings.backupFolderBookmark = backupFolderBookmark

        return settings
    }

    /// Create from existing OptimizationSettings
    static func from(_ settings: OptimizationSettings) -> TaskOptimizationConfig {
        TaskOptimizationConfig(
            rawOutputFormat: settings.rawOutputFormat,
            imageQuality: settings.imageQuality,
            preserveImageHDR: settings.preserveImageHDR,
            visuallyLosslessImages: settings.visuallyLosslessImagesStored,
            videoCodec: settings.videoCodec,
            maxVideoResolution: settings.maxVideoResolution,
            maxFrameRate: settings.maxFrameRate,
            autoVideoQuality: settings.autoVideoQuality,
            videoQuality: settings.videoQuality,
            preserveVideoHDR: settings.preserveVideoHDR,
            visuallyLosslessVideo: settings.visuallyLosslessVideoStored,
            pdfImageQuality: settings.pdfImageQuality,
            createBackup: settings.createBackup,
            backupFolderBookmark: settings.backupFolderBookmark
        )
    }
}

// MARK: - Library Scan

extension TaskDefinition {
    /// Settings for scanning the library for this task.
    ///
    /// The scan pre-filters by age, size, favourites and album membership.
    /// Those used to come from global defaults (skip favourites, skip album
    /// members, 5 MB / 50 MB minimums) that the task editor never showed, so a
    /// task set to "All" still skipped every favourite and everything in an
    /// album. They are the task's own filters now.
    var photosScanSettings: OptimizationSettings {
        var settings = optimizationConfig.toOptimizationSettings()
        settings.timeWindow = mediaTypeFilter.olderThan
        settings.excludeFavorites = mediaTypeFilter.favoriteFilter == .unfavoritedOnly
        settings.excludeAlbumMembers = mediaTypeFilter.albumMembershipFilter == .notInAlbumOnly
        settings.minImageSizeBytes = mediaTypeFilter.minFileSize
        settings.minVideoSizeBytes = mediaTypeFilter.minFileSize
        return settings
    }

    /// Settings for scanning a folder for this task.
    ///
    /// The size floors are the task's own minimum. Taken from
    /// `OptimizationSettings`' defaults instead — 5 MB for an image, 50 MB for
    /// a video, which the task editor never shows — a folder task set to a
    /// 1 MB minimum, or a Shortcuts job with none, silently skipped every
    /// smaller file: the same bug `photosScanSettings` fixed for Photos tasks.
    var folderScanSettings: OptimizationSettings {
        var settings = optimizationConfig.toOptimizationSettings()
        settings.minImageSizeBytes = mediaTypeFilter.minFileSize
        settings.minVideoSizeBytes = mediaTypeFilter.minFileSize
        return settings
    }

    /// Whether the scan has to look up album membership for the filter.
    var scanNeedsAlbumMembership: Bool {
        mediaTypeFilter.albumMembershipFilter != .all
    }
}

// MARK: - Live Photo Handling

/// What a Photos Library task does with a Live Photo.
enum LivePhotoHandling: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Leave Live Photos alone.
    case skip
    /// Compress both halves and keep it a Live Photo.
    case keepLive
    /// Keep only the still. The motion is kept in the backup, not the library.
    case stillOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .skip: return String(localized: "Leave Alone")
        case .keepLive: return String(localized: "Compress, Keep Live")
        case .stillOnly: return String(localized: "Keep Still Only")
        }
    }

    var explanation: String {
        switch self {
        case .skip:
            return String(localized: "Live Photos are not changed.")
        case .keepLive:
            return String(localized: "The photo and its video are both compressed and saved as one Live Photo again.")
        case .stillOnly:
            return String(localized: "Only the photo stays in your library. The motion is kept with the original in the backup, so a backup is required.")
        }
    }
}

// MARK: - Automation Rules

/// Rules for automatic task execution
struct AutomationRules: Codable, Equatable, Sendable {
    var isAutomated: Bool = false

    // Triggers
    var runOnSchedule: Bool = false
    var scheduleInterval: ScheduleInterval?
    var runWhenCharging: Bool = true
    var runOnWiFi: Bool = true

    // Thresholds
    var autoRunWhenAssetsExceed: Int?  // Auto-run when N assets match
    var autoRunWhenSizeExceeds: Int64?  // Auto-run when total size exceeds
}

enum ScheduleInterval: String, Codable, CaseIterable, Identifiable, Sendable {
    case daily = "Daily"
    case weekly = "Weekly"
    case monthly = "Monthly"

    var id: String { rawValue }

    /// The name shown on screen. The raw value is persisted, so it stays
    /// English; drawn as-is it put "Daily" into every translation.
    var localizedName: String {
        switch self {
        case .daily: return String(localized: "Daily")
        case .weekly: return String(localized: "Weekly")
        case .monthly: return String(localized: "Monthly")
        }
    }

    /// How long after one run the next is due.
    nonisolated var duration: TimeInterval {
        switch self {
        case .daily: return 24 * 60 * 60
        case .weekly: return 7 * 24 * 60 * 60
        case .monthly: return 30 * 24 * 60 * 60
        }
    }

    var icon: String {
        switch self {
        case .daily: return "sun.max"
        case .weekly: return "calendar.badge.clock"
        case .monthly: return "calendar"
        }
    }
}

// MARK: - Optimization Progress

/// Comprehensive progress tracking for optimization tasks
struct OptimizationProgress: Equatable, Sendable {
    // Current item progress
    var currentItem: ItemProgress?

    // Overall batch progress
    var overall: BatchProgress

    init() {
        self.overall = BatchProgress(
            totalItems: 0,
            completedItems: 0,
            failedItems: 0,
            totalBytes: 0,
            processedBytes: 0,
            startTime: Date()
        )
    }

    init(totalItems: Int, totalBytes: Int64) {
        self.overall = BatchProgress(
            totalItems: totalItems,
            completedItems: 0,
            failedItems: 0,
            totalBytes: totalBytes,
            processedBytes: 0,
            startTime: Date()
        )
    }
}

struct ItemProgress: Equatable {
    let assetId: String
    let fileName: String
    var phase: ProcessingPhase
    var progress: Double  // 0.0 to 1.0
    let startTime: Date

    var elapsedTime: TimeInterval {
        Date().timeIntervalSince(startTime)
    }

    var estimatedTimeRemaining: TimeInterval? {
        guard progress > 0 else { return nil }
        return (elapsedTime / progress) * (1 - progress)
    }

    init(assetId: String, fileName: String) {
        self.assetId = assetId
        self.fileName = fileName
        self.phase = .loading
        self.progress = 0
        self.startTime = Date()
    }
}

struct BatchProgress: Equatable {
    var totalItems: Int
    var completedItems: Int
    var failedItems: Int
    var totalBytes: Int64
    var processedBytes: Int64
    let startTime: Date

    var remainingItems: Int {
        totalItems - completedItems - failedItems
    }

    var progress: Double {
        guard totalItems > 0 else { return 0 }
        return Double(completedItems) / Double(totalItems)
    }

    var bytesProgress: Double {
        guard totalBytes > 0 else { return 0 }
        return Double(processedBytes) / Double(totalBytes)
    }

    var estimatedTimeRemaining: TimeInterval? {
        let elapsed = Date().timeIntervalSince(startTime)
        guard progress > 0 else { return nil }
        return (elapsed / progress) * (1 - progress)
    }
}

enum ProcessingPhase: String, Codable, Equatable, CaseIterable, Sendable {
    case loading = "Loading"
    case analyzing = "Analyzing"
    case compressing = "Compressing"
    case encoding = "Encoding"
    case saving = "Saving"
    case verifying = "Verifying"

    var icon: String {
        switch self {
        case .loading: return "arrow.down.circle"
        case .analyzing: return "magnifyingglass"
        case .compressing: return "arrow.down.right.and.arrow.up.left"
        case .encoding: return "gearshape.2"
        case .saving: return "square.and.arrow.down"
        case .verifying: return "checkmark.circle"
        }
    }
}

// MARK: - Grid Selection Mode

enum GridSelectionMode: String, CaseIterable, Identifiable {
    case preview = "Preview"
    case selection = "Select"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .preview: return "eye"
        case .selection: return "checkmark.circle"
        }
    }

    var description: String {
        switch self {
        case .preview: return "Tap to preview optimization"
        case .selection: return "Tap to select for batch processing"
        }
    }
}

// MARK: - Unit-test host

/// Whether this process is hosting unit tests. Never true in the app as
/// people run it: XCTest sets these variables only for a test run.
enum SamiTestHost {
    nonisolated static let isActive: Bool = {
        let environment = ProcessInfo.processInfo.environment
        return environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestSessionIdentifier"] != nil
    }()
}
