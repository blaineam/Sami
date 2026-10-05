//
//  MacPlatformTests.swift
//  SamiTests
//
//  What only the Mac app does: keeping running with just the menu bar item
//  when there is background work, and watching folder tasks' folders. Runs
//  in the `macos` Soren suite; compiled out of the iOS bundle.
//

#if os(macOS)
import Foundation
import Testing

@testable import Sami

@MainActor
@Suite("macOS shell", .serialized)
struct MacPlatformTests {

    private static func state(_ change: (inout OptimizationSettings) -> Void = { _ in }) -> AppState {
        let state = AppState()
        state.taskDefinitions = []
        var settings = OptimizationSettings()
        settings.keepRunningInBackground = false
        settings.hideDockIconWhenBackgrounded = false
        change(&settings)
        state.settings = settings
        return state
    }

    @Test("With nothing to do in the background, closing the last window quits")
    func quitsWhenIdle() {
        let state = Self.state()
        state.taskDefinitions = [TaskDefinition(name: "Manual only")]
        #expect(!state.shouldStayAliveWithoutWindow)
    }

    @Test("Keep running, menu-bar-only mode or a run in progress keep Sami alive")
    func staysAliveForPreferences() {
        #expect(Self.state { $0.keepRunningInBackground = true }.shouldStayAliveWithoutWindow)
        #expect(Self.state { $0.hideDockIconWhenBackgrounded = true }.shouldStayAliveWithoutWindow)
        let running = Self.state()
        running.isOptimizing = true
        #expect(running.shouldStayAliveWithoutWindow)
    }

    @Test("A schedule or a watched folder keeps Sami alive with only the menu bar open; a disabled one does not")
    func staysAliveForBackgroundWork() {
        var scheduled = TaskDefinition(name: "Nightly")
        var rules = AutomationRules()
        rules.isAutomated = true
        rules.scheduleInterval = .daily
        scheduled.automationRules = rules
        let withSchedule = Self.state()
        withSchedule.taskDefinitions = [scheduled]
        #expect(withSchedule.shouldStayAliveWithoutWindow)

        var options = FolderSourceOptions()
        options.watchForChanges = true
        var watched = TaskDefinition(name: "Inbox", sourceType: .localFolder(bookmark: nil, options: options))
        let withWatch = Self.state()
        withWatch.taskDefinitions = [watched]
        #expect(withWatch.shouldStayAliveWithoutWindow)

        watched.isEnabled = false
        scheduled.isEnabled = false
        let disabled = Self.state()
        disabled.taskDefinitions = [watched, scheduled]
        #expect(!disabled.shouldStayAliveWithoutWindow)
    }

    @Test("Watched folder tasks get a watcher that queues a run when files change, and lose it when unwatched")
    func watchedFoldersTrigger() async throws {
        let folder = try MediaFixtures.directory("mac-watch")
        let key = "com.sami.tests.watch.\(UUID().uuidString)"
        try FolderService.saveBookmark(for: folder, key: key)
        defer {
            FolderService.deleteBookmark(for: key)
            try? FileManager.default.removeItem(at: folder)
        }
        var options = FolderSourceOptions()
        options.watchForChanges = true
        options.watchDebounceInterval = 1
        var task = TaskDefinition(name: "Watched", sourceType: .localFolder(bookmark: Data(key.utf8), options: options))

        final class Triggers: @unchecked Sendable {
            let lock = NSLock()
            var ids: [UUID] = []
            func add(_ id: UUID) { lock.withLock { ids.append(id) } }
        }
        let triggers = Triggers()
        let manager = WatchedFoldersManager { triggers.add($0) }
        manager.sync(with: [task])

        // The watcher starts asynchronously; write until it notices, within a deadline.
        let deadline = ContinuousClock.now + .seconds(15)
        var attempt = 0
        while triggers.lock.withLock({ triggers.ids.isEmpty }), ContinuousClock.now < deadline {
            attempt += 1
            try Data("\(attempt)".utf8).write(to: folder.appendingPathComponent("new-\(attempt).jpg"))
            try await Task.sleep(for: .milliseconds(1500))
        }
        #expect(triggers.lock.withLock { triggers.ids.first } == task.id)

        task.optionsForTest(watch: false)
        manager.sync(with: [task])
        let count = triggers.lock.withLock { triggers.ids.count }
        try Data("late".utf8).write(to: folder.appendingPathComponent("late.jpg"))
        try await Task.sleep(for: .seconds(3))
        #expect(triggers.lock.withLock { triggers.ids.count } == count, "an unwatched folder no longer triggers")
        manager.stopAll()
    }
}

private extension TaskDefinition {
    mutating func optionsForTest(watch: Bool) {
        guard case .localFolder(let bookmark, var options) = sourceType else { return }
        options.watchForChanges = watch
        sourceType = .localFolder(bookmark: bookmark, options: options)
    }
}
#endif
