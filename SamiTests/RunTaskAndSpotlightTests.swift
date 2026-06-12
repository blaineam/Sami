//
//  RunTaskAndSpotlightTests.swift
//  SamiTests
//
//  Closes the two QA test gaps from the 2026-06 wave:
//  1. Run Sami Task intent — enqueues the job for background processing
//     and the processor (TaskListView.checkForQueuedTasks) can dequeue and
//     resolve it from the job store.
//  2. Spotlight donation — jobs + preference profiles are donated through
//     SamiIndexer against a mocked Core Spotlight index, both directly and
//     via the Create Optimization Job intent (the "on job changes" path).
//
//  The real ShortcutTaskQueue (UserDefaults-backed, app's own key) is used
//  for the queue tests — cleared before/after, so the tests stay
//  deterministic. Everything else is mocked through SamiIntentServices.
//

import Foundation
import Testing
import AppIntents
@testable import Sami

// MARK: - Mock Spotlight index

/// Records donations instead of touching the on-device Spotlight index.
/// Called from a detached background task, hence the lock.
final class MockSpotlightIndex: AppEntityIndexing, @unchecked Sendable {
    private let lock = NSLock()
    private var _deletedTypes: [String] = []
    private var _indexedTaskNames: [[String]] = []
    private var _indexedProfileIDs: [[String]] = []

    var deletedTypes: [String] { lock.withLock { _deletedTypes } }
    var indexedTaskNames: [[String]] { lock.withLock { _indexedTaskNames } }
    var indexedProfileIDs: [[String]] { lock.withLock { _indexedProfileIDs } }

    func deleteAppEntities<Entity: IndexedEntity>(ofType type: Entity.Type) async throws {
        lock.withLock { _deletedTypes.append(String(describing: type)) }
    }

    func indexAppEntities<Entity: IndexedEntity>(_ entities: [Entity]) async throws {
        lock.withLock {
            if let tasks = entities as? [TaskEntity] {
                _indexedTaskNames.append(tasks.map(\.name))
            } else if let profiles = entities as? [PreferenceProfileEntity] {
                _indexedProfileIDs.append(profiles.map(\.id))
            }
        }
    }

    /// Waits (bounded) for the detached donation task fired by an intent —
    /// used when the caller can't await the reindex Task directly.
    func waitForProfileDonation(containing id: String, timeout: TimeInterval = 10) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if indexedProfileIDs.contains(where: { $0.contains(id) }) { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return false
    }
}

// MARK: - Run Sami Task intent

@MainActor
@Suite("Run Sami Task intent", .serialized)
struct RunTaskIntentTests {

    private func entity(for job: TaskDefinition) -> TaskEntity {
        TaskEntity(id: job.id.uuidString, name: job.name, taskDefinition: job)
    }

    @Test func runTaskQueuesPhotosJobForBackgroundProcessing() async throws {
        let harness = IntentTestHarness()
        ShortcutTaskQueue.shared.clearQueue()
        defer {
            ShortcutTaskQueue.shared.clearQueue()
            harness.restore()
        }

        let job = TaskDefinition(name: "Shrink Library", sourceType: .photosLibrary)
        harness.store.jobs = [job]

        let intent = RunTaskIntent()
        intent.task = entity(for: job)
        let result = try await intent.perform()

        let queue = ShortcutTaskQueue.shared.getQueue()
        #expect(queue.count == 1)
        #expect(queue.first?.taskId == job.id)
        #expect(queue.first?.taskName == "Shrink Library")
        #expect(result.value?.contains("Queued 'Shrink Library'") == true)
    }

    @Test func runTaskWithoutSelectionAsksForTask() async throws {
        let harness = IntentTestHarness()
        ShortcutTaskQueue.shared.clearQueue()
        defer {
            ShortcutTaskQueue.shared.clearQueue()
            harness.restore()
        }

        let intent = RunTaskIntent()
        intent.task = nil
        let result = try await intent.perform()

        #expect(result.value == "No task selected")
        #expect(ShortcutTaskQueue.shared.hasQueuedTasks() == false)
    }

    @Test func runTaskRejectsFolderJobs() async throws {
        let harness = IntentTestHarness()
        ShortcutTaskQueue.shared.clearQueue()
        defer {
            ShortcutTaskQueue.shared.clearQueue()
            harness.restore()
        }

        let job = TaskDefinition(name: "Folder Job", sourceType: .localFolder(bookmark: nil))
        harness.store.jobs = [job]

        let intent = RunTaskIntent()
        intent.task = entity(for: job)
        let result = try await intent.perform()

        #expect(result.value == "Task type not supported in Shortcuts")
        #expect(ShortcutTaskQueue.shared.hasQueuedTasks() == false)
    }

    @Test func duplicateRunsAreQueuedOnce() async throws {
        let harness = IntentTestHarness()
        ShortcutTaskQueue.shared.clearQueue()
        defer {
            ShortcutTaskQueue.shared.clearQueue()
            harness.restore()
        }

        let job = TaskDefinition(name: "Once Only", sourceType: .photosLibrary)
        harness.store.jobs = [job]

        let first = RunTaskIntent()
        first.task = entity(for: job)
        _ = try await first.perform()
        let second = RunTaskIntent()
        second.task = entity(for: job)
        _ = try await second.perform()

        #expect(ShortcutTaskQueue.shared.getQueue().count == 1)
    }

    @Test func queuedJobIsVisibleToStatusIntentThenProcessorExecutes() async throws {
        let harness = IntentTestHarness()
        ShortcutTaskQueue.shared.clearQueue()
        defer {
            ShortcutTaskQueue.shared.clearQueue()
            harness.restore()
        }

        let first = TaskDefinition(name: "First", sourceType: .photosLibrary)
        let second = TaskDefinition(name: "Second", sourceType: .photosLibrary)
        harness.store.jobs = [first, second]

        for job in [first, second] {
            let intent = RunTaskIntent()
            intent.task = entity(for: job)
            _ = try await intent.perform()
        }

        // The status intent reads the queue through the production wiring.
        harness.queuedIDs = Set(ShortcutTaskQueue.shared.getQueue().map(\.taskId))
        let status = GetJobStatusIntent()
        status.job = entity(for: first)
        #expect(try await status.perform().value == "Queued")

        // Processor side (mirrors TaskListView.checkForQueuedTasks): dequeue
        // FIFO and resolve each queued id against the job store to run it.
        let dequeuedFirst = try #require(ShortcutTaskQueue.shared.dequeueNextTask())
        #expect(dequeuedFirst.taskId == first.id)
        let resolved = harness.store.jobs.first { $0.id == dequeuedFirst.taskId }
        #expect(resolved?.name == "First")

        let dequeuedSecond = try #require(ShortcutTaskQueue.shared.dequeueNextTask())
        #expect(dequeuedSecond.taskId == second.id)
        #expect(ShortcutTaskQueue.shared.hasQueuedTasks() == false)
        #expect(ShortcutTaskQueue.shared.dequeueNextTask() == nil)
    }
}

// MARK: - Spotlight donation

@MainActor
@Suite("Spotlight donation", .serialized)
struct SpotlightDonationTests {

    @Test func reindexDonatesJobsAndProfiles() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }
        // The mock is passed per-call (not installed in the global seam), so
        // concurrently running suites can never donate into it.
        let mock = MockSpotlightIndex()

        let a = TaskDefinition(name: "Photo Cleanup", sourceType: .photosLibrary)
        let b = TaskDefinition(name: "Video Shrink", sourceType: .photosLibrary)
        harness.store.jobs = [a, b]

        await SamiIndexer.reindex(into: mock).value

        // Stale entries for both entity types are purged first.
        #expect(mock.deletedTypes == ["TaskEntity", "PreferenceProfileEntity"])
        // Jobs are donated by name…
        #expect(mock.indexedTaskNames == [["Photo Cleanup", "Video Shrink"]])
        // …and profiles cover Global Settings plus one per job.
        #expect(mock.indexedProfileIDs == [[PreferenceProfileEntity.globalID, a.id.uuidString, b.id.uuidString]])
    }

    @Test func reindexWithNoJobsStillDonatesGlobalProfile() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }
        let mock = MockSpotlightIndex()

        await SamiIndexer.reindex(into: mock).value

        #expect(mock.deletedTypes == ["TaskEntity", "PreferenceProfileEntity"])
        #expect(mock.indexedTaskNames.isEmpty)
        #expect(mock.indexedProfileIDs == [[PreferenceProfileEntity.globalID]])
    }

    @Test func createJobIntentRefreshesSpotlight() async throws {
        let harness = IntentTestHarness()
        let mock = MockSpotlightIndex()
        SamiIndexer.makeIndex = { mock }
        defer {
            SamiIndexer.makeIndex = { CoreSpotlightAppEntityIndex() }
            harness.restore()
        }

        let intent = CreateOptimizationJobIntent()
        intent.name = "Fresh Job"
        intent.includePhotos = true
        intent.includeVideos = true
        intent.includePDFs = true
        intent.olderThan = .oneMonth
        intent.minFileSizeMB = 5
        intent.imageQualityPercent = 85
        intent.videoCodec = .hevc
        intent.maxVideoResolution = .fhd1080
        intent.maxFrameRate = .unlimited
        intent.requirePreview = true
        intent.enabled = true
        _ = try await intent.perform()

        // The intent fires reindex without awaiting it — wait bounded.
        // Containment (not exact-equality) assertions: concurrently running
        // suites can fire their own donations through the global seam.
        let jobID = try #require(harness.store.jobs.first?.id.uuidString)
        #expect(await mock.waitForProfileDonation(containing: jobID))
        #expect(mock.indexedTaskNames.contains { $0.contains("Fresh Job") })
        #expect(mock.indexedProfileIDs.contains { $0.contains(PreferenceProfileEntity.globalID) && $0.contains(jobID) })
    }
}
