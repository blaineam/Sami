//
//  ExecutionEngineTests.swift
//  SamiTests
//
//  The task execution engine: when a run may start (run conditions), how
//  progress and the end-of-run summary are counted, and whole folder-task
//  runs through `TaskExecutor.runToCompletion` on temporary folders —
//  files optimized, run history written, a cancel stopping the run, and a
//  blocked condition changing nothing.
//

import CryptoKit
import Foundation
import ImageIO
import Observation
import SwiftData
import Testing
import UniformTypeIdentifiers

@testable import Sami

// MARK: - Run conditions

@MainActor
@Suite("Run conditions")
struct RunConditionsTests {

    private typealias Snapshot = RunConditions.Snapshot

    private static let fine = Snapshot(
        isOnExternalPower: true, isLowPowerMode: false, isNetworkExpensive: false, isNetworkConstrained: false)

    private static func with(_ change: (inout Snapshot) -> Void) -> Snapshot {
        var snapshot = fine
        change(&snapshot)
        return snapshot
    }

    private static let photosTask = TaskDefinition(name: "Photos")
    private static let folderTask = TaskDefinition(
        name: "Folder", sourceType: .localFolder(bookmark: Data("k".utf8)))

    private static func decide(
        _ snapshot: Snapshot, _ task: TaskDefinition, _ change: (inout OptimizationSettings) -> Void = { _ in }
    ) -> RunConditions.Decision {
        var settings = OptimizationSettings()
        change(&settings)
        return RunConditions.evaluate(snapshot: snapshot, task: task, settings: settings)
    }

    @Test("Nothing in the way: every kind of task may run")
    func allowed() {
        #expect(Self.decide(Self.fine, Self.photosTask) == .allowed)
        #expect(Self.decide(Self.fine, Self.folderTask) == .allowed)
        #expect(Self.decide(.unknown, Self.folderTask) == .allowed, "an unknown environment fails open")
    }

    @Test("Low Power Mode blocks, unless that gate is turned off")
    func lowPower() {
        let low = Self.with { $0.isLowPowerMode = true }
        #expect(Self.decide(low, Self.photosTask) == .blocked(reason: "Low Power Mode is on"))
        #expect(Self.decide(low, Self.folderTask) == .blocked(reason: "Low Power Mode is on"))
        #expect(Self.decide(low, Self.photosTask) { $0.skipOnLowPowerMode = false } == .allowed)
    }

    @Test("Battery blocks only when external power is required")
    func power() {
        let battery = Self.with { $0.isOnExternalPower = false }
        #expect(Self.decide(battery, Self.photosTask) == .allowed, "off by default")
        #expect(Self.decide(battery, Self.photosTask) { $0.requireExternalPowerToRun = true }
                == .blocked(reason: "Not connected to power"))
    }

    @Test("Metered and Low Data networks block folder tasks only")
    func networkGatesFolderOnly() {
        let metered = Self.with { $0.isNetworkExpensive = true }
        let lowData = Self.with { $0.isNetworkConstrained = true }

        #expect(Self.decide(metered, Self.folderTask) == .blocked(reason: "On a metered network"))
        #expect(Self.decide(lowData, Self.folderTask) == .blocked(reason: "Low Data Mode is on"))
        #expect(Self.decide(metered, Self.photosTask) == .allowed)
        #expect(Self.decide(lowData, Self.photosTask) == .allowed)
        #expect(Self.decide(metered, Self.folderTask) { $0.skipOnExpensiveNetwork = false } == .allowed)
        #expect(Self.decide(lowData, Self.folderTask) { $0.skipOnConstrainedNetwork = false } == .allowed)
    }

    @Test("The first failing gate is the one reported")
    func firstGateWins() {
        let everything = Snapshot(
            isOnExternalPower: false, isLowPowerMode: true, isNetworkExpensive: true, isNetworkConstrained: true)
        #expect(Self.decide(everything, Self.folderTask) { $0.requireExternalPowerToRun = true }
                == .blocked(reason: "Low Power Mode is on"))
        #expect(Self.decide(everything, Self.folderTask) {
            $0.skipOnLowPowerMode = false
            $0.requireExternalPowerToRun = true
        } == .blocked(reason: "Not connected to power"))
    }
}

// MARK: - Progress and summary

@MainActor
@Suite("AppState run progress", .serialized)
struct AppStateProgressTests {

    private static func result(_ original: Int64, _ optimized: Int64, success: Bool = true) -> OptimizationResult {
        OptimizationResult(
            assetIdentifier: UUID().uuidString, fileName: "f", resourceType: .jpeg,
            originalSize: original, optimizedSize: optimized, success: success)
    }

    @Test("A run counts successes, failures and bytes, and ends in a summary")
    func startCompleteFinish() throws {
        let state = AppState()
        let task = UUID()

        state.startOptimization(taskId: task, totalItems: 3, totalBytes: 600)
        #expect(state.isOptimizing)
        #expect(state.runningTaskId == task)
        #expect(state.isTaskRunning(task))
        #expect(state.taskCompletedResults[task] == [])

        state.updateCurrentItemProgress(assetId: "a", fileName: "a.jpg", phase: .loading, progress: 0)
        state.addCompletedResult(Self.result(200, 50), for: task)
        state.completeCurrentItem(bytesProcessed: 200, success: true)
        state.updateCurrentItemProgress(assetId: "b", fileName: "b.jpg", phase: .loading, progress: 0)
        state.addCompletedResult(Self.result(300, 100), for: task)
        state.completeCurrentItem(bytesProcessed: 300, success: true)
        state.updateCurrentItemProgress(assetId: "c", fileName: "c.jpg", phase: .loading, progress: 0)
        state.addCompletedResult(Self.result(100, 100, success: false), for: task)
        state.completeCurrentItem(bytesProcessed: 100, success: false)

        let overall = state.optimizationProgress.overall
        #expect(overall.completedItems == 2)
        #expect(overall.failedItems == 1)
        #expect(overall.remainingItems == 0)
        #expect(overall.processedBytes == 600)
        #expect(abs(overall.bytesProgress - 1) < 0.0001)
        #expect(abs(overall.progress - 2.0 / 3.0) < 0.0001)
        guard case .running(let progress) = state.taskStatus(for: task) else {
            Issue.record("expected running, got \(state.taskStatus(for: task))")
            return
        }
        #expect(progress.overall.completedItems == 2)

        state.finishOptimization()

        #expect(!state.isOptimizing)
        #expect(state.runningTaskId == nil)
        #expect(state.optimizationProgress.currentItem == nil)
        guard case .completed(let summary) = state.taskStatus(for: task) else {
            Issue.record("expected completed, got \(state.taskStatus(for: task))")
            return
        }
        #expect(summary.totalAssets == 3)
        #expect(summary.successfulOptimizations == 2)
        #expect(summary.failedOptimizations == 1)
        #expect(summary.totalOriginalSize == 600)
        #expect(summary.totalOptimizedSize == 250)
        #expect(summary.totalSavings == 350)
        #expect(abs(summary.savingsPercentage - 350.0 / 6.0) < 0.001)
    }

    @Test("Progress updates within the same phase are throttled; new items and completion are not")
    func progressThrottle() {
        let state = AppState()
        state.startOptimization(taskId: UUID(), totalItems: 1, totalBytes: 10)

        state.updateCurrentItemProgress(assetId: "a", fileName: "a", phase: .encoding, progress: 0.1)
        state.updateCurrentItemProgress(assetId: "a", fileName: "a", phase: .encoding, progress: 0.2)
        #expect(state.optimizationProgress.currentItem?.progress == 0.1, "a same-phase tick inside 100 ms is dropped")

        state.updateCurrentItemProgress(assetId: "a", fileName: "a", phase: .saving, progress: 0.8)
        #expect(state.optimizationProgress.currentItem?.phase == .saving, "a phase change always lands")

        state.updateCurrentItemProgress(assetId: "a", fileName: "a", phase: .saving, progress: 1.0)
        #expect(state.optimizationProgress.currentItem?.progress == 1.0, "completion always lands")

        state.updateCurrentItemProgress(assetId: "b", fileName: "b", phase: .loading, progress: 0)
        #expect(state.optimizationProgress.currentItem?.assetId == "b", "a new item always lands")
        #expect(state.currentOptimizationAsset == "b")
    }

    @Test("Cancel returns the task to idle and clears progress; pause keeps it")
    func cancelAndPause() {
        let state = AppState()
        let task = UUID()
        state.startOptimization(taskId: task, totalItems: 4, totalBytes: 40)
        state.completeCurrentItem(bytesProcessed: 10, success: true)

        state.pauseOptimization()
        guard case .paused(let progress) = state.taskStatus(for: task) else {
            Issue.record("expected paused")
            return
        }
        #expect(progress.overall.completedItems == 1)

        state.cancelOptimization()
        #expect(state.taskStatus(for: task) == .idle)
        #expect(!state.isOptimizing)
        #expect(state.runningTaskId == nil)
        #expect(state.optimizationProgress.overall.totalItems == 0)
        #expect(!state.isPaused)
    }

    @Test("A paused run stays paused through progress ticks, and resumes where it was")
    func pauseSurvivesProgress() async {
        let state = AppState()
        let task = UUID()
        state.startOptimization(taskId: task, totalItems: 4, totalBytes: 40)
        state.updateCurrentItemProgress(assetId: "a", fileName: "a.jpg", phase: .loading, progress: 0)

        state.pauseOptimization()
        #expect(state.isPaused)
        #expect(state.isPausing, "the item in flight is still finishing")

        // The tick that used to flip the status straight back to running.
        state.updateCurrentItemProgress(assetId: "a", fileName: "a.jpg", phase: .encoding, progress: 0.5)
        state.completeCurrentItem(bytesProcessed: 10, success: true)
        guard case .paused(let progress) = state.taskStatus(for: task) else {
            Issue.record("a progress tick must not unpause"); return
        }
        #expect(progress.overall.completedItems == 1)
        #expect(state.isOptimizing, "paused is not cancelled")

        // The executor reaches the item boundary and waits there.
        let waited = Task { await state.waitWhilePaused() }
        try? await Task.sleep(for: .milliseconds(300))
        #expect(!state.isPausing, "waiting at the boundary is paused, not pausing")
        #expect(state.isPaused)

        state.resumeOptimization()
        await waited.value
        #expect(!state.isPaused)
        guard case .running(let resumed) = state.taskStatus(for: task) else {
            Issue.record("expected running after resume"); return
        }
        #expect(resumed.overall.completedItems == 1, "nothing was lost")
    }

    @Test("Cancelling a paused run releases the executor's wait")
    func cancelWhilePaused() async {
        let state = AppState()
        let task = UUID()
        state.startOptimization(taskId: task, totalItems: 2, totalBytes: 2)
        state.pauseOptimization()
        let waited = Task { await state.waitWhilePaused() }
        try? await Task.sleep(for: .milliseconds(300))
        state.cancelOptimization()
        await waited.value
        #expect(!state.isOptimizing)
        #expect(state.taskStatus(for: task) == .idle)
    }

    @Test("Pause does nothing when nothing is running")
    func pauseIdle() {
        let state = AppState()
        state.pauseOptimization()
        #expect(!state.isPaused)
    }

    @Test("Watched-folder triggers are taken first in, first out")
    func triggerQueue() {
        let state = AppState()
        let first = UUID(), second = UUID()
        state.pendingWatchedTaskTriggers = [first, second]
        #expect(state.dequeueWatchedTaskTrigger() == first)
        #expect(state.dequeueWatchedTaskTrigger() == second)
        #expect(state.dequeueWatchedTaskTrigger() == nil)
    }

    @Test("Analysis savings are the difference and its share")
    func analysisResultsMath() {
        let results = AnalysisResults(totalCount: 2, currentSize: 1_000, estimatedSize: 250, byType: [])
        #expect(results.savings == 750)
        #expect(results.savingsPercentage == 75)
        #expect(AnalysisResults(totalCount: 0, currentSize: 0, estimatedSize: 0, byType: []).savingsPercentage == 0)
    }
}

// MARK: - Folder task runs

@MainActor
@Suite("Task executor — folder runs", .serialized)
struct FolderTaskRunTests {

    /// One folder task over one temporary folder, with its bookmark in the
    /// Keychain under a key nobody else uses; all removed in `cleanUp`.
    struct Fixture {
        let folder: URL
        let bookmarkKey: String
        var task: TaskDefinition
        let appState: AppState
        let executor: TaskExecutor
        let store: OptimizedAssetStore

        @MainActor
        init(prefix: String) throws {
            // Resolved: the run records files by the path it walks, which on
            // a Mac is under /private/var rather than the /var symlink.
            folder = MediaFixtures.realPath(try MediaFixtures.directory(prefix))
            bookmarkKey = "com.sami.tests.folder.\(UUID().uuidString)"
            try FolderService.saveBookmark(for: folder, key: bookmarkKey)
            task = TaskDefinition(name: "Test folder", sourceType: .localFolder(bookmark: Data(bookmarkKey.utf8)))
            task.mediaTypeFilter.olderThan = .immediately
            task.mediaTypeFilter.minFileSize = 0
            task.optimizationConfig.imageQuality = 0.5
            task.optimizationConfig.visuallyLosslessImages = false
            task.notifyOnSuccess = false
            task.notifyOnFailure = false
            appState = AppState()
            // The global run gates at their defaults, whatever this Mac's
            // own Sami settings say: with "require power" turned on in the
            // app and the Mac on battery, the charging-rule test was blocked
            // by the global gate before the task's own rule was reached.
            appState.settings.skipOnLowPowerMode = true
            appState.settings.requireExternalPowerToRun = false
            appState.settings.skipOnExpensiveNetwork = true
            appState.settings.skipOnConstrainedNetwork = true
            let schema = Schema([OptimizedAssetRecord.self, TaskRunRecord.self])
            let container = try ModelContainer(
                for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
            executor = TaskExecutor(appState: appState, modelContainer: container)
            executor.conditionsOverride = RunConditions.Snapshot(
                isOnExternalPower: true, isLowPowerMode: false, isNetworkExpensive: false, isNetworkConstrained: false)
            store = OptimizedAssetStore(modelContainer: container)
        }

        @MainActor
        func cleanUp() {
            FolderService.deleteBookmark(for: bookmarkKey)
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// A JPEG over 5 MB, full of detail so a re-encode is clearly smaller.
    @discardableResult
    private static func bigJPEG(_ name: String, in folder: URL, seed: UInt64) throws -> URL {
        try MediaFixtures.writeImage(
            MediaFixtures.noise(width: 1800, height: 1400, seed: seed),
            to: folder.appendingPathComponent(name), type: .jpeg,
            properties: [kCGImageDestinationLossyCompressionQuality: 1.0])
    }

    private static func smallJPEG(_ name: String, in folder: URL, seed: UInt64) throws -> URL {
        try MediaFixtures.writeImage(
            MediaFixtures.noise(width: 500, height: 400, seed: seed),
            to: folder.appendingPathComponent(name), type: .jpeg,
            properties: [kCGImageDestinationLossyCompressionQuality: 1.0])
    }

    private static func size(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    private static func digest(_ url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
    }

    @Test("A folder run optimizes what it finds, records it, and writes the run history")
    func folderRun() async throws {
        let fixture = try Fixture(prefix: "run-folder")
        defer { fixture.cleanUp() }
        let a = try Self.bigJPEG("a.jpg", in: fixture.folder, seed: 1)
        let b = try Self.bigJPEG("b.jpg", in: fixture.folder, seed: 2)
        let originalTotal = Self.size(a) + Self.size(b)
        try #require(Self.size(a) > 5 * 1024 * 1024, "fixture must clear the scan's size floor")

        await fixture.executor.runToCompletion(fixture.task, origin: .user)

        guard case .completed(let summary) = fixture.appState.taskStatus(for: fixture.task.id) else {
            Issue.record("expected completed, got \(fixture.appState.taskStatus(for: fixture.task.id))")
            return
        }
        #expect(summary.totalAssets == 2)
        #expect(summary.successfulOptimizations == 2)
        #expect(summary.failedOptimizations == 0)
        #expect(summary.totalOriginalSize == originalTotal)

        let names = try FileManager.default.contentsOfDirectory(atPath: fixture.folder.path).sorted()
        #expect(names == ["a.heic", "b.heic"])
        let newTotal = Self.size(fixture.folder.appendingPathComponent("a.heic"))
            + Self.size(fixture.folder.appendingPathComponent("b.heic"))
        #expect(summary.totalOptimizedSize == newTotal)
        #expect(newTotal < originalTotal)

        // Recorded, so the next scan skips them.
        #expect(await fixture.store.isOptimized(assetIdentifier: a.path))
        #expect(await fixture.store.isOptimized(assetIdentifier: b.path))

        let history = try await fixture.store.getRunHistory(for: fixture.task.id)
        let record = try #require(history.first)
        #expect(history.count == 1)
        #expect(record.totalAssets == 2)
        #expect(record.successfulOptimizations == 2)
        #expect(record.totalOriginalSize == originalTotal)
        #expect(record.totalOptimizedSize == newTotal)
        let results = try JSONDecoder().decode([CodableOptimizationResult].self, from: try #require(record.resultsData))
        #expect(results.count == 2)
        #expect(fixture.appState.completionToPresent == fixture.task.id, "a run started by hand shows its summary")
        #expect(!fixture.appState.isOptimizing)
    }

    @Test("A run the conditions block starts nothing and changes nothing")
    func blockedRunChangesNothing() async throws {
        let fixture = try Fixture(prefix: "run-blocked")
        defer { fixture.cleanUp() }
        let a = try Self.bigJPEG("a.jpg", in: fixture.folder, seed: 3)
        let before = try Self.digest(a)
        fixture.executor.conditionsOverride = RunConditions.Snapshot(
            isOnExternalPower: true, isLowPowerMode: false, isNetworkExpensive: true, isNetworkConstrained: false)

        await fixture.executor.runToCompletion(fixture.task, origin: .user)

        #expect(fixture.appState.taskStatus(for: fixture.task.id) == .failed(error: "Paused — On a metered network"))
        #expect(try Self.digest(a) == before)
        #expect(!fixture.appState.isOptimizing)
        #expect(try await fixture.store.getAllRunHistory().isEmpty)
    }

    @Test("A scheduled run waits for power when the task asks for it; a run by hand does not")
    func automationRulesApplyOnlyToAutomaticRuns() async throws {
        let fixture = try Fixture(prefix: "run-charging")
        defer { fixture.cleanUp() }
        var task = fixture.task
        var rules = AutomationRules()
        rules.isAutomated = true
        rules.runWhenCharging = true
        rules.runOnWiFi = false
        task.automationRules = rules
        let a = try Self.bigJPEG("a.jpg", in: fixture.folder, seed: 4)
        let before = try Self.digest(a)
        fixture.executor.conditionsOverride = RunConditions.Snapshot(
            isOnExternalPower: false, isLowPowerMode: false, isNetworkExpensive: false, isNetworkConstrained: false)

        await fixture.executor.runToCompletion(task, origin: .automation)
        #expect(fixture.appState.taskStatus(for: task.id) == .failed(error: "Paused — Waiting for power"))
        #expect(try Self.digest(a) == before)

        await fixture.executor.runToCompletion(task, origin: .user)
        guard case .completed(let summary) = fixture.appState.taskStatus(for: task.id) else {
            Issue.record("a run by hand should ignore the charging rule")
            return
        }
        #expect(summary.successfulOptimizations == 1)
        #expect(fixture.appState.completionToPresent == task.id)
    }

    @Test("Cancelling after the first file leaves the rest untouched")
    func cancelStopsTheRun() async throws {
        let fixture = try Fixture(prefix: "run-cancel")
        defer { fixture.cleanUp() }
        let files = try [
            Self.smallJPEG("1.jpg", in: fixture.folder, seed: 5),
            Self.smallJPEG("2.jpg", in: fixture.folder, seed: 6),
            Self.smallJPEG("3.jpg", in: fixture.folder, seed: 7),
        ]
        let digests = try files.map(Self.digest)
        let selection = try files.map { try FileAsset(url: $0) }
        let appState = fixture.appState
        let taskID = fixture.task.id

        // Cancel as soon as the first result is in, the way the Stop button does.
        func cancelAfterFirstResult() {
            withObservationTracking {
                _ = appState.taskCompletedResults[taskID]?.count
            } onChange: {
                Task { @MainActor in
                    if (appState.taskCompletedResults[taskID]?.count ?? 0) >= 1 {
                        appState.cancelOptimization()
                    } else {
                        cancelAfterFirstResult()
                    }
                }
            }
        }
        cancelAfterFirstResult()

        await fixture.executor.runToCompletion(fixture.task, preSelection: .files(selection), origin: .user)

        let changed = zip(files, digests).filter { file, digest in
            guard FileManager.default.fileExists(atPath: file.path) else { return true }
            return (try? Self.digest(file)) != digest
        }
        #expect(changed.count == 1, "exactly the first file was optimized; changed: \(changed.map(\.0.lastPathComponent))")
        #expect(fixture.appState.taskStatus(for: taskID) == .idle)
        #expect(!fixture.appState.isOptimizing)
    }

    @Test("A preview selection is honoured exactly, without rescanning the folder")
    func preSelectionIsExact() async throws {
        let fixture = try Fixture(prefix: "run-selection")
        defer { fixture.cleanUp() }
        let chosen = try Self.smallJPEG("chosen.jpg", in: fixture.folder, seed: 8)
        let other = try Self.bigJPEG("other.jpg", in: fixture.folder, seed: 9)
        let otherDigest = try Self.digest(other)

        await fixture.executor.runToCompletion(
            fixture.task, preSelection: .files([try FileAsset(url: chosen)]), origin: .user)

        #expect(FileManager.default.fileExists(atPath: fixture.folder.appendingPathComponent("chosen.heic").path))
        #expect(try Self.digest(other) == otherDigest, "a file nobody chose is left alone")
    }

    @Test("A task with no folder bookmark fails with a reason")
    func missingBookmarkFails() async throws {
        let fixture = try Fixture(prefix: "run-nobookmark")
        defer { fixture.cleanUp() }
        var task = fixture.task
        task.sourceType = .localFolder(bookmark: Data("com.sami.tests.missing.\(UUID().uuidString)".utf8))

        await fixture.executor.runToCompletion(task, origin: .user)

        guard case .failed(let reason) = fixture.appState.taskStatus(for: task.id) else {
            Issue.record("expected failure, got \(fixture.appState.taskStatus(for: task.id))")
            return
        }
        #expect(reason.contains("re-select"))
    }

    @Test("A folder task that backs up refuses to run when its backup folder is gone")
    func missingBackupFolderRefuses() async throws {
        let fixture = try Fixture(prefix: "run-nobackup")
        defer { fixture.cleanUp() }
        var task = fixture.task
        task.optimizationConfig.createBackup = true
        task.optimizationConfig.backupFolderBookmark = Data("com.sami.tests.nobackup.\(UUID().uuidString)".utf8)
        let a = try Self.bigJPEG("a.jpg", in: fixture.folder, seed: 10)
        let before = try Self.digest(a)

        await fixture.executor.runToCompletion(task, origin: .user)

        guard case .failed = fixture.appState.taskStatus(for: task.id) else {
            Issue.record("expected failure, got \(fixture.appState.taskStatus(for: task.id))")
            return
        }
        #expect(try Self.digest(a) == before)
    }

    @Test("A folder task with a backup folder backs every file up before replacing it")
    func backupDuringRun() async throws {
        let fixture = try Fixture(prefix: "run-backup")
        let backupRoot = try MediaFixtures.directory("run-backup-dest")
        let backupKey = "com.sami.tests.backup.\(UUID().uuidString)"
        try FolderService.saveBookmark(for: backupRoot, key: backupKey)
        defer {
            fixture.cleanUp()
            FolderService.deleteBookmark(for: backupKey)
            try? FileManager.default.removeItem(at: backupRoot)
        }
        var task = fixture.task
        task.optimizationConfig.createBackup = true
        task.optimizationConfig.backupFolderBookmark = Data(backupKey.utf8)
        let a = try Self.bigJPEG("a.jpg", in: fixture.folder, seed: 11)
        let before = try Self.digest(a)

        await fixture.executor.runToCompletion(task, origin: .user)

        guard case .completed(let summary) = fixture.appState.taskStatus(for: task.id) else {
            Issue.record("expected completed, got \(fixture.appState.taskStatus(for: task.id))")
            return
        }
        #expect(summary.successfulOptimizations == 1)
        let backups = (FileManager.default.enumerator(at: backupRoot, includingPropertiesForKeys: nil)?
            .allObjects as? [URL] ?? []).filter { $0.pathExtension == "jpg" }
        #expect(backups.count == 1)
        #expect(try backups.map(Self.digest) == [before])
        let record = try #require(await fixture.store.getRecord(for: a.path))
        // The store points at that backup.
        let recorded = try #require(record.backupPath)
        #expect(try Self.digest(URL(fileURLWithPath: recorded)) == before)
    }

    @Test("A folder task's own size filter decides what is too small")
    func folderTaskOwnSizeFilter() async throws {
        let fixture = try Fixture(prefix: "run-small")
        defer { fixture.cleanUp() }
        // Under the 5 MB the scan applies from the global defaults, but the
        // task says "no minimum" (as the Shortcuts one-off job does).
        let small = try Self.smallJPEG("small.jpg", in: fixture.folder, seed: 12)
        try #require(Self.size(small) < 5 * 1024 * 1024)

        await fixture.executor.runToCompletion(fixture.task, origin: .user)

        // The scan used to take OptimizationSettings' 5 MB image / 50 MB video
        // floors, which the task editor never shows, and skip the file.
        #expect(FileManager.default.fileExists(atPath: fixture.folder.appendingPathComponent("small.heic").path))
    }

    @Test("A folder task's minimum still leaves out what is under it")
    func folderTaskMinimumStillApplies() async throws {
        var fixture = try Fixture(prefix: "run-floor")
        defer { fixture.cleanUp() }
        let small = try Self.smallJPEG("small.jpg", in: fixture.folder, seed: 13)
        let floor = Self.size(small) + 1
        fixture.task.mediaTypeFilter.minFileSize = floor

        await fixture.executor.runToCompletion(fixture.task, origin: .user)

        #expect(FileManager.default.fileExists(atPath: small.path), "under the task's minimum, so untouched")
        #expect(!FileManager.default.fileExists(atPath: fixture.folder.appendingPathComponent("small.heic").path))
    }

    @Test("A folder scan takes the task's minimum for images and videos alike")
    func folderScanSettingsUseTheTaskMinimum() {
        var task = TaskDefinition(name: "Folder", sourceType: .localFolder(bookmark: nil))
        task.mediaTypeFilter.minFileSize = 1024 * 1024
        let settings = task.folderScanSettings
        #expect(settings.minImageSizeBytes == 1024 * 1024)
        #expect(settings.minVideoSizeBytes == 1024 * 1024)
        #expect(settings.imageQuality == task.optimizationConfig.imageQuality)
    }
}

// MARK: - Cancel, then run again

@MainActor
@Suite("A cancelled run and its replacement")
struct RunGenerationTests {

    /// Cancelling leaves the item in flight to finish. Its ticks used to land
    /// on the task's card beside the new run's "Scanning", so the card
    /// flashed between the two.
    @Test("a cancelled run's progress and status no longer reach the card")
    func cancelledRunIsIgnored() {
        let state = AppState()
        let taskID = UUID()

        let first = state.beginRun()
        RunScope.$generation.withValue(first) {
            state.setTaskStatus(.scanning(found: 0), for: taskID)
            state.isOptimizing = true
            state.runningTaskId = taskID
        }
        state.cancelOptimization()

        let second = state.beginRun()
        RunScope.$generation.withValue(second) {
            state.setTaskStatus(.scanning(found: 0), for: taskID)
            state.isOptimizing = true
            state.runningTaskId = taskID
        }

        // The first run, still finishing its item.
        RunScope.$generation.withValue(first) {
            #expect(!state.isRunActive)
            state.updateCurrentItemProgress(
                assetId: "old", fileName: "old.jpg", phase: .encoding, progress: 0.4)
            state.setTaskStatus(.failed(error: "stale"), for: taskID)
            state.finishOptimization()
        }

        #expect(state.optimizationProgress.currentItem == nil)
        #expect(state.isOptimizing)
        if case .scanning = state.taskStatuses[taskID] {} else {
            Issue.record("the new run's status was overwritten: \(String(describing: state.taskStatuses[taskID]))")
        }

        RunScope.$generation.withValue(second) {
            #expect(state.isRunActive)
        }
    }
}
