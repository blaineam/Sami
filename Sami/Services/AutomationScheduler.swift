import Foundation

#if os(iOS)
import BackgroundTasks
import UIKit
#endif

/// Starts tasks whose schedule says they are due.
///
/// While Sami is running — the window open, or on a Mac just the menu bar
/// item — it looks every quarter of an hour and hands due tasks to the
/// executor. On an iPhone it also books a background run for the next due
/// time, which the system starts when the phone is idle (overnight on the
/// charger, typically) — see ``BackgroundRunner``.
@MainActor
final class AutomationScheduler {
    private weak var appState: AppState?
    private var loop: Task<Void, Never>?

    static let checkInterval: TimeInterval = 15 * 60
    /// A failed attempt (destination offline, say) is not retried sooner than
    /// this, so an unplugged drive costs one notification an hour, not four.
    static let retryInterval: TimeInterval = 60 * 60

    init(appState: AppState) {
        self.appState = appState
    }

    func start() {
        guard loop == nil else { return }
        loop = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                // Wait for the first real entitlement answer so a grandfathered buyer is not skipped at launch.
                _ = await SamiSuite.shared.isEntitled()
                self?.checkNow()
                try? await Task.sleep(nanoseconds: UInt64(Self.checkInterval * 1_000_000_000))
            }
        }
    }

    /// Queue every due task and start the first. Also called when Sami comes
    /// to the foreground.
    func checkNow() {
        guard let appState, !SamiDeterministic.isActive,
              appState.executor?.isHostingUnitTests != true else { return }
        // Schedules are a Miller Suite feature.
        guard SamiSuite.shared.isPro else { return }
        #if os(iOS)
        // A background launch keeps this loop alive too, but runs there belong
        // to BackgroundRunner, as `.background` — no GPU, no video encoding.
        guard UIApplication.shared.applicationState == .active else { return }
        #endif
        let now = Date()
        for task in Self.dueTasks(in: appState.taskDefinitions, now: now, inForeground: true)
        where !appState.pendingWatchedTaskTriggers.contains(task.id) && appState.runningTaskId != task.id {
            Self.noteAttempted(task.id, at: now)
            Self.noteForegroundAttempted(task.id, at: now)
            appState.pendingWatchedTaskTriggers.append(task.id)
        }
        appState.executor?.drainTriggers()
        #if os(iOS)
        BackgroundRunner.schedule(tasks: appState.taskDefinitions, settings: appState.settings)
        #endif
    }

    // MARK: - When a task is due

    static func isScheduled(_ task: TaskDefinition) -> Bool {
        task.isEnabled && !task.isOneOffShortcutJob
            && task.automationRules?.isAutomated == true
            && task.automationRules?.scheduleInterval != nil
    }

    static func nextDueDate(for task: TaskDefinition) -> Date? {
        guard isScheduled(task), let interval = task.automationRules?.scheduleInterval else { return nil }
        let lastDone = [task.lastRunDate, lastChecked(task.id)].compactMap { $0 }.max()
        let dueBySchedule = lastDone.map { $0.addingTimeInterval(interval.duration) } ?? .distantPast
        let dueByRetry = lastAttempted(task.id).map { $0.addingTimeInterval(retryInterval) } ?? .distantPast
        return max(dueBySchedule, dueByRetry)
    }

    /// - Parameter inForeground: Sami is open, so work a background run had
    ///   to leave (videos, Live Photos) makes a task due straight away.
    static func dueTasks(
        in tasks: [TaskDefinition], now: Date, inForeground: Bool = false
    ) -> [TaskDefinition] {
        tasks.filter { task in
            // A background run's own attempt doesn't hold this back — it is
            // the reason the work is waiting. Only a foreground attempt that
            // failed (the destination offline, say) waits out the retry.
            if inForeground, isScheduled(task), hasForegroundWork(task.id),
               (lastForegroundAttempted(task.id).map { now.timeIntervalSince($0) >= retryInterval } ?? true) {
                return true
            }
            guard let due = nextDueDate(for: task) else { return false }
            return due <= now
        }
    }

    /// The soonest any scheduled task falls due, or nil when none is scheduled.
    static func nextDueDate(in tasks: [TaskDefinition]) -> Date? {
        tasks.compactMap(nextDueDate(for:)).min()
    }

    // MARK: - Bookkeeping

    /// A run that finished finding nothing to do still counts as done: the
    /// last-run date is only set by a run that processed something.
    static func noteChecked(_ taskID: UUID, at date: Date = Date()) {
        UserDefaults.standard.set(date, forKey: "com.sami.automation.checked.\(taskID.uuidString)")
    }

    static func lastChecked(_ taskID: UUID) -> Date? {
        UserDefaults.standard.object(forKey: "com.sami.automation.checked.\(taskID.uuidString)") as? Date
    }

    /// A background run left items only a foreground run can do.
    static func setForegroundWork(_ pending: Bool, for taskID: UUID) {
        let key = "com.sami.automation.foreground.\(taskID.uuidString)"
        if pending {
            UserDefaults.standard.set(true, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    static func hasForegroundWork(_ taskID: UUID) -> Bool {
        UserDefaults.standard.bool(forKey: "com.sami.automation.foreground.\(taskID.uuidString)")
    }

    static func noteForegroundAttempted(_ taskID: UUID, at date: Date = Date()) {
        UserDefaults.standard.set(date, forKey: "com.sami.automation.foreground-attempted.\(taskID.uuidString)")
    }

    static func lastForegroundAttempted(_ taskID: UUID) -> Date? {
        UserDefaults.standard.object(forKey: "com.sami.automation.foreground-attempted.\(taskID.uuidString)") as? Date
    }

    static func noteAttempted(_ taskID: UUID, at date: Date = Date()) {
        UserDefaults.standard.set(date, forKey: "com.sami.automation.attempted.\(taskID.uuidString)")
    }

    static func lastAttempted(_ taskID: UUID) -> Date? {
        UserDefaults.standard.object(forKey: "com.sami.automation.attempted.\(taskID.uuidString)") as? Date
    }
}

#if os(iOS)
/// Scheduled tasks on an iPhone with Sami closed.
///
/// A `BGProcessingTask` the system starts when it chooses — when the phone is
/// idle, and on the charger if any scheduled task asks for power. It runs the
/// due tasks through the same executor as everything else, as
/// ``TaskExecutor/Origin/background``: photos on the CPU, videos and Live
/// Photos left for a run with Sami open, no prompts.
@MainActor
enum BackgroundRunner {
    static let identifier = "com.blainemiller.sami.optimize"

    /// Book (or cancel) the next background run. Safe to call often: a new
    /// request replaces the pending one.
    /// What `schedule` books: nothing, or one request with these terms.
    struct Plan: Equatable {
        var earliestBeginDate: Date
        var requiresExternalPower: Bool
        var requiresNetworkConnectivity: Bool
    }

    /// The request the schedule calls for, worked out without touching
    /// `BGTaskScheduler`. Nil means no scheduled work: nothing is booked.
    static func plan(
        tasks: [TaskDefinition], settings: OptimizationSettings, now: Date = Date()
    ) -> Plan? {
        let scheduled = tasks.filter(AutomationScheduler.isScheduled)
        guard settings.enableBackgroundOptimization, !scheduled.isEmpty,
              let next = AutomationScheduler.nextDueDate(in: scheduled) else {
            return nil
        }
        return Plan(
            earliestBeginDate: max(next, now.addingTimeInterval(60)),
            // Ask for power only when every scheduled task wants it; a task that
            // doesn't mind battery shouldn't wait for the charger.
            requiresExternalPower: scheduled.allSatisfy { $0.automationRules?.runWhenCharging ?? true },
            requiresNetworkConnectivity: scheduled.contains { $0.optimizationConfig.createBackup })
    }

    static func schedule(tasks: [TaskDefinition], settings: OptimizationSettings) {
        guard !SamiUITestMode.isActive else { return }
        guard let plan = plan(tasks: tasks, settings: settings) else {
            // A request the shortcut queue asked for stays booked.
            if ShortcutTaskQueue.shared.getQueue().isEmpty {
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            }
            return
        }
        let request = BGProcessingTaskRequest(identifier: identifier)
        request.earliestBeginDate = plan.earliestBeginDate
        request.requiresExternalPower = plan.requiresExternalPower
        request.requiresNetworkConnectivity = plan.requiresNetworkConnectivity
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            #if DEBUG
            print("Failed to schedule background run: \(error)")
            #endif
        }
    }

    /// A background launch as soon as the system allows, for work queued
    /// from a shortcut that could not finish in the foreground.
    static func requestRun(requiresExternalPower: Bool) {
        let request = BGProcessingTaskRequest(identifier: identifier)
        request.requiresNetworkConnectivity = false
        request.requiresExternalPower = requiresExternalPower
        try? BGTaskScheduler.shared.submit(request)
    }

    static func handle(_ task: BGProcessingTask, appState: AppState) {
        task.expirationHandler = {
            Task { @MainActor in appState.cancelOptimization() }
        }
        Task { @MainActor in
            let completed = await runDueTasks(appState: appState)
            task.setTaskCompleted(success: completed)
            schedule(tasks: appState.taskDefinitions, settings: appState.settings)
        }
    }

    /// The work of a background launch: every due scheduled task, as
    /// ``TaskExecutor/Origin/background``.
    ///
    /// - Parameter includeNotDue: run every scheduled task whether due or not.
    ///   For the QA hook, which has no other way to make one due now.
    /// - Returns: false when it stopped early.
    @discardableResult
    static func runDueTasks(appState: AppState, includeNotDue: Bool = false) async -> Bool {
        // Schedules are a Miller Suite feature; a background launch waits for the first real answer.
        guard await SamiSuite.shared.isEntitled() else { return true }
        guard appState.settings.enableBackgroundOptimization, let executor = appState.executor else {
            return true
        }
        let now = Date()
        let tasks = includeNotDue
            ? appState.taskDefinitions.filter(AutomationScheduler.isScheduled)
            : AutomationScheduler.dueTasks(in: appState.taskDefinitions, now: now)
        for due in tasks {
            guard !appState.isOptimizing else { return false }
            AutomationScheduler.noteAttempted(due.id, at: now)
            await executor.runToCompletion(due, origin: .background)
        }
        return true
    }
}
#endif
