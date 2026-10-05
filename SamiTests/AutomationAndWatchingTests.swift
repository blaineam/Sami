//
//  AutomationAndWatchingTests.swift
//  SamiTests
//
//  The pieces that start work without anyone pressing Run: the background
//  request the schedule books, the folder watcher's change batching, the
//  Shortcuts task queue, and the volume classification and concurrency
//  gate the folder runs lean on.
//

import Foundation
import Testing

@testable import Sami

// MARK: - Background booking

#if os(iOS)
@MainActor
@Suite("Background run booking")
struct BackgroundRunPlanTests {

    private static func scheduled(
        _ interval: ScheduleInterval = .daily, lastRun: Date? = nil,
        charging: Bool = true, backup: Bool = false, enabled: Bool = true
    ) -> TaskDefinition {
        var task = TaskDefinition(name: "Scheduled \(UUID().uuidString.prefix(4))")
        var rules = AutomationRules()
        rules.isAutomated = true
        rules.scheduleInterval = interval
        rules.runWhenCharging = charging
        task.automationRules = rules
        task.lastRunDate = lastRun
        task.isEnabled = enabled
        task.optimizationConfig.createBackup = backup
        return task
    }

    private static var backgroundOn: OptimizationSettings {
        var settings = OptimizationSettings()
        settings.enableBackgroundOptimization = true
        return settings
    }

    @Test("Nothing is booked without a scheduled task, or with background runs off")
    func nothingToBook() {
        #expect(BackgroundRunner.plan(tasks: [], settings: Self.backgroundOn) == nil)
        #expect(BackgroundRunner.plan(tasks: [TaskDefinition(name: "Manual")], settings: Self.backgroundOn) == nil)
        #expect(BackgroundRunner.plan(tasks: [Self.scheduled(enabled: false)], settings: Self.backgroundOn) == nil)
        #expect(BackgroundRunner.plan(tasks: [Self.scheduled()], settings: OptimizationSettings()) == nil,
                "background runs are off by default")
    }

    @Test("The request starts when the next task is due, but never sooner than a minute from now")
    func earliestBegin() throws {
        let now = Date()
        let lastRun = now.addingTimeInterval(-3600)  // due in 23 h
        let plan = try #require(BackgroundRunner.plan(
            tasks: [Self.scheduled(lastRun: lastRun), Self.scheduled(.weekly, lastRun: lastRun)],
            settings: Self.backgroundOn, now: now))
        #expect(abs(plan.earliestBeginDate.timeIntervalSince(lastRun.addingTimeInterval(24 * 3600))) < 1)

        let overdue = try #require(BackgroundRunner.plan(
            tasks: [Self.scheduled(lastRun: now.addingTimeInterval(-3 * 24 * 3600))],
            settings: Self.backgroundOn, now: now))
        #expect(abs(overdue.earliestBeginDate.timeIntervalSince(now.addingTimeInterval(60))) < 1)
    }

    @Test("Power is required only when every scheduled task wants it")
    func externalPower() throws {
        let allCharging = try #require(BackgroundRunner.plan(
            tasks: [Self.scheduled(charging: true), Self.scheduled(charging: true)], settings: Self.backgroundOn))
        #expect(allCharging.requiresExternalPower)

        let mixed = try #require(BackgroundRunner.plan(
            tasks: [Self.scheduled(charging: true), Self.scheduled(charging: false)], settings: Self.backgroundOn))
        #expect(!mixed.requiresExternalPower)
    }

    @Test("Network is required only when a scheduled task backs up")
    func network() throws {
        let local = try #require(BackgroundRunner.plan(tasks: [Self.scheduled()], settings: Self.backgroundOn))
        #expect(!local.requiresNetworkConnectivity)

        let backingUp = try #require(BackgroundRunner.plan(
            tasks: [Self.scheduled(), Self.scheduled(backup: true)], settings: Self.backgroundOn))
        #expect(backingUp.requiresNetworkConnectivity)
    }

    @Test("A background run with background runs off does nothing and reports done")
    func runDueTasksDisabled() async {
        let state = AppState()
        state.settings.enableBackgroundOptimization = false
        #expect(await BackgroundRunner.runDueTasks(appState: state))
        #expect(!state.isOptimizing)
    }
}
#endif

// MARK: - Folder watcher

@Suite("Folder watcher", .serialized)
struct FolderWatcherTests {

    /// Collects the watcher's batches and lets a test wait for the next one.
    actor Batches {
        private(set) var received: [FolderWatcher.ChangeBatch] = []
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func add(_ batch: FolderWatcher.ChangeBatch) {
            received.append(batch)
            waiters.forEach { $0.resume() }
            waiters.removeAll()
        }

        /// Waits until `count` batches have arrived, or `timeout` passes.
        func wait(for count: Int, timeout: Duration) async -> Bool {
            let deadline = ContinuousClock.now + timeout
            while received.count < count {
                guard ContinuousClock.now < deadline else { return false }
                await withCheckedContinuation { continuation in
                    waiters.append(continuation)
                    Task {
                        try? await Task.sleep(for: .milliseconds(200))
                        self.wake()
                    }
                }
            }
            return true
        }

        private func wake() {
            waiters.forEach { $0.resume() }
            waiters.removeAll()
        }
    }

    @Test("A burst of new and changed files arrives as one batch after the debounce")
    func burstIsOneBatch() async throws {
        let root = try MediaFixtures.directory("watch")
        defer { try? FileManager.default.removeItem(at: root) }
        let batches = Batches()
        let watcher = FolderWatcher(rootURL: root, debounceInterval: 1) { await batches.add($0) }
        await watcher.start()

        let file = root.appendingPathComponent("a.jpg")
        try Data("1".utf8).write(to: file)
        try Data("2".utf8).write(to: root.appendingPathComponent("b.jpg"))
        try Data("1 changed".utf8).write(to: file)

        #expect(await batches.wait(for: 1, timeout: .seconds(10)), "the change was never reported")
        let batch = try #require(await batches.received.first)
        #expect(batch.folderURL == root)
        // The debounce coalesced the burst: no second batch follows it.
        #expect(!(await batches.wait(for: 2, timeout: .seconds(2))))
        await watcher.stop()
    }

    @Test("A folder created while watching is watched too")
    func newSubfolderIsWatched() async throws {
        let root = try MediaFixtures.directory("watch-sub")
        defer { try? FileManager.default.removeItem(at: root) }
        let batches = Batches()
        let watcher = FolderWatcher(rootURL: root, debounceInterval: 1) { await batches.add($0) }
        await watcher.start()

        let sub = root.appendingPathComponent("Trip", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        #expect(await batches.wait(for: 1, timeout: .seconds(10)))

        try Data("x".utf8).write(to: sub.appendingPathComponent("inside.jpg"))
        #expect(await batches.wait(for: 2, timeout: .seconds(10)), "a write inside the new folder was missed")
        await watcher.stop()
    }

    @Test("After stop, changes are not reported")
    func stopSilences() async throws {
        let root = try MediaFixtures.directory("watch-stop")
        defer { try? FileManager.default.removeItem(at: root) }
        let batches = Batches()
        let watcher = FolderWatcher(rootURL: root, debounceInterval: 1) { await batches.add($0) }
        await watcher.start()
        await watcher.stop()

        try Data("x".utf8).write(to: root.appendingPathComponent("late.jpg"))

        #expect(!(await batches.wait(for: 1, timeout: .seconds(3))))
    }
}

// MARK: - Shortcut task queue

@MainActor
@Suite("Shortcut task queue")
struct ShortcutTaskQueueTests {

    private static func queue() -> (ShortcutTaskQueue, UserDefaults, String) {
        let name = "sami.tests.queue.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        return (ShortcutTaskQueue(defaults: defaults), defaults, name)
    }

    @Test("Tasks come out in the order they went in, and the queue empties")
    func fifo() {
        let (queue, defaults, name) = Self.queue()
        defer { defaults.removePersistentDomain(forName: name) }
        let ids = [UUID(), UUID(), UUID()]
        for (index, id) in ids.enumerated() {
            queue.enqueueTask(taskId: id, taskName: "Task \(index)", estimatedItemCount: index)
        }
        #expect(queue.hasQueuedTasks())
        #expect(queue.dequeueNextTask()?.taskId == ids[0])
        #expect(queue.dequeueNextTask()?.taskId == ids[1])
        let last = queue.dequeueNextTask()
        #expect(last?.taskId == ids[2])
        #expect(last?.estimatedItemCount == 2)
        #expect(queue.dequeueNextTask() == nil)
        #expect(!queue.hasQueuedTasks())
    }

    @Test("The same task queued twice is queued once")
    func dedupe() {
        let (queue, defaults, name) = Self.queue()
        defer { defaults.removePersistentDomain(forName: name) }
        let id = UUID()
        queue.enqueueTask(taskId: id, taskName: "Once", estimatedItemCount: 1)
        queue.enqueueTask(taskId: id, taskName: "Twice", estimatedItemCount: 9)
        #expect(queue.getQueue().map(\.taskName) == ["Once"])
    }

    @Test("The queue holds at most 50, and clear empties it")
    func capAndClear() {
        let (queue, defaults, name) = Self.queue()
        defer { defaults.removePersistentDomain(forName: name) }
        for index in 0..<60 {
            queue.enqueueTask(taskId: UUID(), taskName: "\(index)", estimatedItemCount: 1)
        }
        #expect(queue.getQueue().count == 50)
        #expect(queue.getQueue().last?.taskName == "49", "the overflow is refused, not the oldest dropped")
        queue.clearQueue()
        #expect(queue.getQueue().isEmpty)
    }

    @Test("The queue survives a relaunch and is announced when something is added")
    func persistsAndNotifies() async {
        let (queue, defaults, name) = Self.queue()
        defer { defaults.removePersistentDomain(forName: name) }
        let id = UUID()
        let announced = NotificationCenter.default.notifications(named: .shortcutTaskQueued)

        queue.enqueueTask(taskId: id, taskName: "Persisted", estimatedItemCount: 3)

        let note = await announced.first { _ in true }
        #expect((note?.object as? ShortcutTaskQueue.QueuedTask)?.taskId == id)
        #expect(ShortcutTaskQueue(defaults: defaults).getQueue().map(\.taskId) == [id])
    }
}

// MARK: - Volumes and concurrency

@MainActor
@Suite("Volumes and concurrency")
struct VolumeAndConcurrencyTests {

    @Test("The app's own temporary folder is internal storage, with no materialization or throttling")
    func temporaryIsInternal() throws {
        let directory = try MediaFixtures.directory("volume")
        defer { try? FileManager.default.removeItem(at: directory) }
        let kind = VolumeInfo.classify(directory)
        #expect(kind == .internalStorage)
        #expect(!kind.mayRequireMaterialization)
        #expect(!kind.isBandwidthSensitive)
        #expect(VolumeInfo.availableBytes(at: directory).map { $0 > 0 } == true)
    }

    @Test("iCloud Drive and File Provider paths are treated as File Provider storage")
    func fileProviderPaths() {
        let home = FileManager.default.temporaryDirectory
        #expect(VolumeInfo.classify(home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/a.jpg"))
                == .fileProvider)
        #expect(VolumeInfo.classify(home.appendingPathComponent("Library/CloudStorage/Dropbox/a.jpg")) == .fileProvider)
        #expect(VolumeKind.fileProvider.mayRequireMaterialization)
        #expect(VolumeKind.network.isBandwidthSensitive)
    }

    @Test("Recommended concurrency follows the volume, and a user override wins")
    func recommendedConcurrency() {
        #expect(VolumeKind.internalStorage.recommendedConcurrency() == 4)
        #expect(VolumeKind.externalLocal.recommendedConcurrency() == 3)
        #expect(VolumeKind.fileProvider.recommendedConcurrency() == 2)
        #expect(VolumeKind.network.recommendedConcurrency() == 1)
        #expect(VolumeKind.network.recommendedConcurrency(userOverride: 3) == 3)
        #expect(VolumeKind.internalStorage.recommendedConcurrency(userOverride: 0) == 4, "0 means no override")
    }

    @Test("The concurrency gate never lets more than its limit through at once")
    func gateLimit() async {
        let gate = ConcurrencyGate(limit: 2)
        final class Counter: @unchecked Sendable {
            let lock = NSLock()
            var current = 0
            var peak = 0
            func enter() { lock.withLock { current += 1; peak = max(peak, current) } }
            func leave() { lock.withLock { current -= 1 } }
        }
        let counter = Counter()

        await withTaskGroup(of: Void.self) { group in
            // Each worker comes back for more, so fresh acquires race the
            // waiters a release has just woken.
            for _ in 0..<16 {
                group.addTask {
                    for _ in 0..<25 {
                        await gate.acquire()
                        counter.enter()
                        await Task.yield()
                        counter.leave()
                        await gate.release()
                    }
                }
            }
        }

        #expect(counter.peak <= 2, "peak in flight was \(counter.peak)")
        #expect(counter.peak >= 1)
        #expect(await ConcurrencyGate(limit: 0).limit == 1, "a gate always lets one through")
    }
}
