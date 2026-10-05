import Foundation
import Network

#if os(iOS)
import UIKit
#elseif os(macOS)
import IOKit.ps
#endif

/// Environmental conditions that may block or pause an optimization run: power
/// state, Low Power Mode, expensive (cellular / hotspot) network, and constrained
/// (Low Data Mode) network.
///
/// The service polls the relevant system APIs on a lightweight interval and caches
/// the most recent snapshot. Callers can either ask `evaluate(task:settings:)` for
/// a decision on a specific task, or subscribe to the published state to react to
/// live changes. The executor uses both: one check before starting and periodic
/// checks during the loop.
@MainActor
@Observable
final class RunConditions {
    static let shared = RunConditions()

    /// Current read of the environment. Updated by the internal monitors as
    /// conditions change. Kept @Observable so the Settings UI can show live
    /// badges ("On battery, Low Data Mode") without its own polling.
    private(set) var snapshot: Snapshot = .unknown

    struct Snapshot: Equatable, Sendable {
        var isOnExternalPower: Bool
        var isLowPowerMode: Bool
        var isNetworkExpensive: Bool
        var isNetworkConstrained: Bool

        static let unknown = Snapshot(
            isOnExternalPower: true,         // fail open — don't block when we can't tell
            isLowPowerMode: false,
            isNetworkExpensive: false,
            isNetworkConstrained: false
        )
    }

    /// Result of evaluating the conditions for a run about to start (or in flight).
    enum Decision: Equatable, Sendable {
        case allowed
        case blocked(reason: String)
    }

    // MARK: - Init / Monitors

    private let pathMonitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "com.sami.run-conditions")
    private var powerPollingTask: Task<Void, Never>?

    private init() {
        startNetworkMonitor()
        startPowerMonitor()
        refreshPowerState()
        refreshLowPowerMode()
    }

    private func startNetworkMonitor() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let expensive = path.isExpensive
            let constrained = path.isConstrained
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.snapshot.isNetworkExpensive = expensive
                self.snapshot.isNetworkConstrained = constrained
            }
        }
        pathMonitor.start(queue: monitorQueue)
    }

    private func startPowerMonitor() {
        // Power state updates aren't push-notified uniformly across platforms, so
        // we poll. 30 s is tight enough to catch plug/unplug events before a
        // typical per-file iteration completes on anything sizable.
        powerPollingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.refreshPowerState()
                self?.refreshLowPowerMode()
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }

        #if os(iOS)
        UIDevice.current.isBatteryMonitoringEnabled = true
        NotificationCenter.default.addObserver(
            forName: UIDevice.batteryStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshPowerState() }
        }
        NotificationCenter.default.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshLowPowerMode() }
        }
        #elseif os(macOS)
        NotificationCenter.default.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshLowPowerMode() }
        }
        #endif
    }

    private func refreshLowPowerMode() {
        snapshot.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    private func refreshPowerState() {
        #if os(iOS)
        let state = UIDevice.current.batteryState
        // Treat "unknown" as external power to fail open (matches Snapshot.unknown).
        snapshot.isOnExternalPower = (state == .charging || state == .full || state == .unknown)
        #elseif os(macOS)
        snapshot.isOnExternalPower = Self.isMacOnExternalPower()
        #endif
    }

    #if os(macOS)
    private static func isMacOnExternalPower() -> Bool {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return true  // fail open
        }
        for source in sources {
            guard let desc = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            // When any power source reports AC, we're on external power.
            if let state = desc[kIOPSPowerSourceStateKey] as? String,
               state == kIOPSACPowerValue {
                return true
            }
        }
        // Desktop Macs (no battery) have no power sources enumerated → treat as
        // always on external power.
        return sources.isEmpty
    }
    #endif

    /// Whether the network is metered right now, read from the monitor's
    /// current path rather than the last update — a background launch asks
    /// before the first update has arrived.
    var isOnExpensiveNetworkNow: Bool {
        pathMonitor.currentPath.isExpensive || snapshot.isNetworkExpensive
    }

    // MARK: - Evaluation

    /// Check whether an optimization run should currently proceed given the task
    /// and global settings. The first failing gate wins; we surface one reason
    /// at a time to keep UI copy readable.
    func evaluate(task: TaskDefinition, settings: OptimizationSettings) -> Decision {
        Self.evaluate(snapshot: snapshot, task: task, settings: settings)
    }

    /// The decision for a given read of the environment — pure, so every gate
    /// can be checked without the live monitors.
    static func evaluate(
        snapshot: Snapshot, task: TaskDefinition, settings: OptimizationSettings
    ) -> Decision {
        if settings.skipOnLowPowerMode && snapshot.isLowPowerMode {
            return .blocked(reason: "Low Power Mode is on")
        }
        if settings.requireExternalPowerToRun && !snapshot.isOnExternalPower {
            return .blocked(reason: "Not connected to power")
        }
        // Network gates apply only to folder tasks on network/File Provider
        // volumes. Photos Library tasks touch local storage + iCloud Photos
        // which Apple already manages under Low Data Mode.
        if case .localFolder = task.sourceType {
            if settings.skipOnExpensiveNetwork && snapshot.isNetworkExpensive {
                return .blocked(reason: "On a metered network")
            }
            if settings.skipOnConstrainedNetwork && snapshot.isNetworkConstrained {
                return .blocked(reason: "Low Data Mode is on")
            }
        }
        return .allowed
    }
}
