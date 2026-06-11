import Foundation

/// User-configurable optimization settings
struct OptimizationSettings: Codable, Equatable, Sendable {
    // MARK: - Time Window
    var timeWindow: TimeWindow = .oneMonth

    // MARK: - File Size Thresholds
    var minImageSizeBytes: Int64 = 5 * 1024 * 1024  // 5 MB
    var minVideoSizeBytes: Int64 = 50 * 1024 * 1024  // 50 MB

    // MARK: - Filtering
    var excludeFavorites: Bool = true
    var excludeAlbumMembers: Bool = true
    var skipLivePhotos: Bool = true  // Always true per design decision

    // MARK: - Image Settings
    var rawOutputFormat: OutputFormat = .heifMax
    var imageQuality: Double = 0.85  // 0.5 - 1.0
    var preserveImageHDR: Bool = true

    // MARK: - Video Settings
    var videoCodec: VideoCodec = .hevc
    var maxVideoResolution: VideoResolution = .fhd1080
    var maxFrameRate: MaxFrameRate = .unlimited
    var autoVideoQuality: Bool = true
    var videoQuality: Double = 0.7  // 0.3 - 1.0, used when autoVideoQuality is false
    var preserveVideoHDR: Bool = true

    // MARK: - PDF Settings
    var pdfImageQuality: Double = 0.80

    // MARK: - Backup Settings
    var createBackup: Bool = false
    var backupFolderBookmark: Data?

    // MARK: - Cloud Sync
    var enableCloudStatsSync: Bool = true

    // MARK: - Background Processing
    var enableBackgroundOptimization: Bool = false
    var requireExternalPower: Bool = true

    // MARK: - Background Presence (macOS only, but stored on all platforms for Codable)
    /// When true, Sami keeps running after the last window closes so watched folders
    /// and scheduled automations continue firing. Ignored on iOS.
    var keepRunningInBackground: Bool = true
    /// When true, Sami appears only in the menu bar (no Dock icon). Requires
    /// `keepRunningInBackground` to be true to be useful. Ignored on iOS.
    var hideDockIconWhenBackgrounded: Bool = false
    /// When true, the menu bar extra is installed. Default true on macOS so the user
    /// always has a way to re-open the window if they accidentally hide the Dock icon.
    var showMenuBarExtra: Bool = true

    // MARK: - Run Conditions (cross-platform)
    //
    // Gate the executor based on environmental conditions. Each flag maps to one
    // RunConditions check; flipped off, Sami ignores that condition entirely.

    /// Pause runs while the device reports Low Power Mode. Sensible default — the
    /// user asked for power conservation, so don't spin up heavy encodes.
    var skipOnLowPowerMode: Bool = true
    /// Pause runs unless the device is connected to external power (on iPhone/iPad)
    /// or AC power (on laptops; desktop Macs are always "external"). Off by default
    /// so an explicit user run isn't blocked.
    var requireExternalPowerToRun: Bool = false
    /// Pause folder runs when the current network path is expensive (cellular /
    /// personal hotspot). On by default — nobody wants a 40 GB backup over LTE.
    var skipOnExpensiveNetwork: Bool = true
    /// Pause folder runs when Low Data Mode is on (constrained path). Same default
    /// rationale as expensive — if the user flipped the OS flag, honor it.
    var skipOnConstrainedNetwork: Bool = true

    // MARK: - Resource Usage (cross-platform)

    /// How aggressively Sami should consume CPU/IO during runs. Drives the
    /// dispatch QoS of optimization work and (on supported platforms) the POSIX
    /// process priority. Memory is intentionally not capped — macOS pages via
    /// swap, iOS already has a dynamic 50% RAM ceiling in the image path.
    var resourceUsageLevel: ResourceUsageLevel = .normal

    /// Hard cap on concurrent file operations across volumes. 0 means "no
    /// override — trust VolumeInfo.recommendedConcurrency." When non-zero, the
    /// executor clamps below the volume's recommendation so the user can force
    /// a quieter footprint regardless of what the disk could handle.
    var maxConcurrencyCap: Int = 0

    // MARK: - Initialization
    nonisolated init() {}

    // MARK: - UserDefaults Key
    static let userDefaultsKey = "com.sami.optimizationSettings"

    // MARK: - Persistence
    @MainActor func save() {
        if let encoded = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(encoded, forKey: Self.userDefaultsKey)
        }
    }

    @MainActor static func load() -> OptimizationSettings {
        guard let data = UserDefaults.standard.data(forKey: userDefaultsKey),
              let settings = try? JSONDecoder().decode(OptimizationSettings.self, from: data) else {
            return OptimizationSettings()
        }
        return settings
    }

    /// Synchronous, nonisolated accessor used by the App scene graph to decide whether
    /// to install the `MenuBarExtra`. The scene is built before `@State` AppState
    /// initializes, so we read the persisted value directly from UserDefaults. Falls
    /// back to `true` (the default) if decoding fails.
    nonisolated static func readShowMenuBarExtraAtLaunch() -> Bool {
        // Decode just the one flag with JSONSerialization: the Codable
        // conformance (and userDefaultsKey) are MainActor-isolated under the
        // project's default actor isolation, and this runs before the actor
        // context exists. The key string mirrors `userDefaultsKey`.
        guard let data = UserDefaults.standard.data(forKey: "com.sami.optimizationSettings"),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let flag = object["showMenuBarExtra"] as? Bool else {
            return true
        }
        return flag
    }
}

// MARK: - Resource Usage Level

/// User-facing knob for how aggressively Sami should use the CPU. Maps to
/// `TaskPriority` (which shapes the Swift concurrency QoS) and, on macOS, a
/// `setpriority` nice value applied to heavy work.
enum ResourceUsageLevel: String, Codable, CaseIterable, Identifiable, Sendable {
    case low
    case normal
    case unlimited

    nonisolated var id: String { rawValue }

    nonisolated var displayName: String {
        switch self {
        case .low: return "Low"
        case .normal: return "Normal"
        case .unlimited: return "Maximum"
        }
    }

    nonisolated var description: String {
        switch self {
        case .low: return "Yield aggressively — Sami runs in the background without slowing foreground apps."
        case .normal: return "Balanced. Uses CPU like any ordinary app."
        case .unlimited: return "Run as fast as possible — best for overnight batches."
        }
    }

    /// Swift concurrency priority for the optimization task tree.
    nonisolated var taskPriority: TaskPriority {
        switch self {
        case .low: return .utility
        case .normal: return .medium
        case .unlimited: return .userInitiated
        }
    }

    /// Concurrency multiplier applied to the VolumeInfo recommendation — low cuts
    /// parallelism in half, normal leaves it alone, unlimited takes the full
    /// recommendation.
    nonisolated var concurrencyMultiplier: Double {
        switch self {
        case .low: return 0.5
        case .normal: return 1.0
        case .unlimited: return 1.0
        }
    }

    #if os(macOS)
    /// POSIX nice value. Positive = lower priority; we only nice *up* for `.low`
    /// since nicing down requires root on macOS.
    nonisolated var niceValue: Int32 {
        switch self {
        case .low: return 10
        case .normal, .unlimited: return 0
        }
    }
    #endif
}

// MARK: - Time Window
enum TimeWindow: String, Codable, CaseIterable, Identifiable, Sendable {
    case immediately = "No Minimum"
    case oneWeek = "1 Week"
    case twoWeeks = "2 Weeks"
    case oneMonth = "1 Month"
    case threeMonths = "3 Months"
    case sixMonths = "6 Months"
    case oneYear = "1 Year"

    var id: String { rawValue }

    /// True when no age restriction applies — optimize everything regardless of modification date.
    nonisolated var isImmediate: Bool {
        self == .immediately
    }

    nonisolated var days: Int {
        switch self {
        case .immediately: return 0
        case .oneWeek: return 7
        case .twoWeeks: return 14
        case .oneMonth: return 30
        case .threeMonths: return 90
        case .sixMonths: return 180
        case .oneYear: return 365
        }
    }

    /// Cutoff date for "older than" comparison. For `.immediately`, this is the distant future
    /// so every asset (past or present) is older than the cutoff.
    nonisolated var date: Date {
        if isImmediate { return .distantFuture }
        return Calendar.current.date(byAdding: .day, value: -days, to: Date()) ?? Date()
    }

    var description: String {
        switch self {
        case .immediately: return "Optimize everything, regardless of age"
        case .oneWeek: return "Files at least one week old"
        case .twoWeeks: return "Files at least two weeks old"
        case .oneMonth: return "Files at least one month old"
        case .threeMonths: return "Files at least three months old"
        case .sixMonths: return "Files at least six months old"
        case .oneYear: return "Files at least one year old"
        }
    }
}

// MARK: - Output Format
enum OutputFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case heifMax = "HEIF MAX"
    case heifHigh = "HEIF High"
    case jpeg = "JPEG"

    var id: String { rawValue }

    nonisolated var quality: Double {
        switch self {
        case .heifMax: return 0.95
        case .heifHigh: return 0.85
        case .jpeg: return 0.85
        }
    }

    var description: String {
        switch self {
        case .heifMax: return "Highest quality HEIF (recommended for RAW)"
        case .heifHigh: return "High quality HEIF with better compression"
        case .jpeg: return "Compatible JPEG format"
        }
    }
}

// MARK: - Video Resolution
enum VideoResolution: String, Codable, CaseIterable, Identifiable, Sendable {
    case uhd8k = "8K"
    case uhd4k = "4K"
    case fhd1080 = "1080p"
    case hd720 = "720p"
    case sd480 = "480p"

    var id: String { rawValue }

    nonisolated var width: Int {
        switch self {
        case .uhd8k: return 7680
        case .uhd4k: return 3840
        case .fhd1080: return 1920
        case .hd720: return 1280
        case .sd480: return 854
        }
    }

    nonisolated var height: Int {
        switch self {
        case .uhd8k: return 4320
        case .uhd4k: return 2160
        case .fhd1080: return 1080
        case .hd720: return 720
        case .sd480: return 480
        }
    }

    /// Auto bitrate in bits per second
    nonisolated var autoBitrate: Int {
        switch self {
        case .uhd8k: return 50_000_000  // 50 Mbps
        case .uhd4k: return 15_000_000  // 15 Mbps
        case .fhd1080: return 6_000_000  // 6 Mbps
        case .hd720: return 3_000_000   // 3 Mbps
        case .sd480: return 1_500_000   // 1.5 Mbps
        }
    }

    var description: String {
        switch self {
        case .uhd8k: return "8K Ultra HD (7680x4320)"
        case .uhd4k: return "4K Ultra HD (3840x2160)"
        case .fhd1080: return "Full HD (1920x1080)"
        case .hd720: return "HD (1280x720)"
        case .sd480: return "SD (854x480)"
        }
    }
}

// MARK: - Compression Quality
enum CompressionQuality: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto = "Auto"
    case high = "High"
    case medium = "Medium"
    case low = "Low"

    var id: String { rawValue }

    func bitrate(for resolution: VideoResolution) -> Int {
        switch self {
        case .auto:
            return resolution.autoBitrate
        case .high:
            return Int(Double(resolution.autoBitrate) * 1.2)
        case .medium:
            return Int(Double(resolution.autoBitrate) * 0.8)
        case .low:
            return Int(Double(resolution.autoBitrate) * 0.5)
        }
    }
}

// MARK: - Video Codec
enum VideoCodec: String, Codable, CaseIterable, Identifiable, Sendable {
    case h264 = "H.264"
    case hevc = "H.265 / HEVC"
    case av1 = "AV1"

    var id: String { rawValue }

    var description: String {
        switch self {
        case .h264: return "Widely compatible, larger files"
        case .hevc: return "Better compression, smaller files"
        case .av1: return "Best compression, smallest files (newest)"
        }
    }

    var icon: String {
        switch self {
        case .h264: return "film"
        case .hevc: return "film.fill"
        case .av1: return "sparkles"
        }
    }

    /// Available codecs for UI selection (excludes AV1 - not production ready)
    static var availableCases: [VideoCodec] {
        [.h264, .hevc]
    }
}

// MARK: - Max Frame Rate
enum MaxFrameRate: String, Codable, CaseIterable, Identifiable, Sendable {
    case unlimited = "Unlimited"
    case fps120 = "120 fps"
    case fps60 = "60 fps"
    case fps30 = "30 fps"
    case fps24 = "24 fps"

    var id: String { rawValue }

    nonisolated var value: Float? {
        switch self {
        case .unlimited: return nil
        case .fps120: return 120
        case .fps60: return 60
        case .fps30: return 30
        case .fps24: return 24
        }
    }

    var description: String {
        switch self {
        case .unlimited: return "Keep original frame rate"
        case .fps120: return "High motion (sports, action)"
        case .fps60: return "Smooth playback"
        case .fps30: return "Standard video (recommended)"
        case .fps24: return "Cinematic look"
        }
    }
}
