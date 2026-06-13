//
//  ContinuedProcessingTests.swift
//  SamiTests
//
//  Hermetic tests for the iOS 26 continued-processing path of the Optimize
//  Media intent: the LongEncodePolicy decision matrix, the shortcut job
//  activity board, the intent's long-conversion dispatch (continued task vs
//  build-34 queued job), the ContinuedOptimizationRunner (progress, board
//  updates, store stamping, notifications, expiration requeue), and the Get
//  Job Status reporting of background activity. No BGTaskScheduler, no
//  encoders, no UserDefaults.standard.
//

import Foundation
import Testing
import AppIntents
@testable import Sami

// MARK: - Fakes

/// In-memory continued-processing task handle: a real Progress for unit
/// accounting, recorded titles and completion, manual expiration trigger.
@MainActor
final class FakeContinuedTaskHandle: ContinuedProcessingTaskHandle {
    let progress = Progress()
    var expirationHandler: (() -> Void)?
    private(set) var titles: [(title: String, subtitle: String)] = []
    private(set) var completions: [Bool] = []

    func updateTitle(_ title: String, subtitle: String) {
        titles.append((title, subtitle))
    }

    func setTaskCompleted(success: Bool) {
        completions.append(success)
    }

    func expire() {
        expirationHandler?()
    }
}

/// Scheduler fake: records the request and either throws (system refused)
/// or synchronously launches the handler with a FakeContinuedTaskHandle.
@MainActor
final class FakeContinuedScheduler: ContinuedProcessingScheduling {
    var error: Error?
    private(set) var requests: [(identifier: String, title: String, subtitle: String)] = []
    private(set) var handles: [FakeContinuedTaskHandle] = []

    func start(
        identifier: String,
        title: String,
        subtitle: String,
        launchHandler: @escaping @MainActor (any ContinuedProcessingTaskHandle) -> Void
    ) throws {
        requests.append((identifier, title, subtitle))
        if let error { throw error }
        let handle = FakeContinuedTaskHandle()
        handles.append(handle)
        launchHandler(handle)
    }
}

@MainActor
final class MockShortcutNotifier: ShortcutOptimizationNotifying {
    private(set) var completed: [(jobName: String, fileCount: Int, primaryFilename: String?, destination: String?)] = []
    private(set) var failed: [(jobName: String, reason: String)] = []
    private(set) var queuedFallbacks: [(jobName: String, reason: String)] = []

    func notifyCompleted(jobName: String, fileCount: Int, primaryFilename: String?, destination: String?) async {
        completed.append((jobName, fileCount, primaryFilename, destination))
    }

    func notifyFailed(jobName: String, reason: String) async {
        failed.append((jobName, reason))
    }

    func notifyQueuedFallback(jobName: String, reason: String) async {
        queuedFallbacks.append((jobName, reason))
    }
}

private struct StubError: Error {}

// MARK: - Policy

@Suite("Long encode policy")
struct LongEncodePolicyTests {

    private func decide(
        predicted: TimeInterval? = 200,
        supported: Bool = true,
        foreground: Bool = false,
        canHop: Bool = true
    ) -> LongEncodePolicy.Decision {
        LongEncodePolicy.decision(
            predictedSeconds: predicted,
            threshold: 150,
            continuedProcessingSupported: supported,
            isForeground: foreground,
            canContinueInForeground: canHop
        )
    }

    @Test func fastOrUnpredictedConversionsStayInline() {
        #expect(decide(predicted: nil) == .inline)
        #expect(decide(predicted: 149) == .inline)
        #expect(decide(predicted: 150) == .inline) // threshold itself is inline
    }

    @Test func longConversionUsesContinuedProcessingWhenForeground() {
        #expect(decide(foreground: true) == .continuedProcessing(needsForegroundHop: false))
    }

    @Test func backgroundedIntentHopsToForegroundWhenAllowed() {
        #expect(decide(foreground: false, canHop: true) == .continuedProcessing(needsForegroundHop: true))
    }

    @Test func fallsBackToQueuedJobWithoutSupportOrHop() {
        #expect(decide(supported: false) == .queuedJob)
        #expect(decide(foreground: false, canHop: false) == .queuedJob)
    }
}

// MARK: - Activity board

@MainActor
@Suite("Shortcut job activity board", .serialized)
struct ShortcutJobActivityBoardTests {

    private func makeBoard() -> (ShortcutJobActivityBoard, UserDefaults) {
        let suiteName = "ContinuedProcessingTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (ShortcutJobActivityBoard(defaults: defaults), defaults)
    }

    @Test func updateInsertsNewestFirstAndReplacesExisting() {
        let (board, _) = makeBoard()
        let a = UUID(), b = UUID()

        board.update(jobID: a, name: "A", state: .queued, fileCount: 2)
        board.update(jobID: b, name: "B", state: .running, progressFraction: 0.5, fileCount: 1)
        #expect(board.all().map(\.jobID) == [b, a])

        board.update(jobID: a, name: "A", state: .running, progressFraction: 0.25, fileCount: 2, detail: "x.mp4")
        let records = board.all()
        #expect(records.map(\.jobID) == [a, b]) // re-update moves to front, no duplicate
        #expect(records[0].state == .running)
        #expect(records[0].progressFraction == 0.25)
        #expect(records[0].detail == "x.mp4")
        #expect(board.activity(for: a)?.name == "A")
    }

    @Test func progressFractionIsClampedToUnitRange() {
        let (board, _) = makeBoard()
        let id = UUID()
        board.update(jobID: id, name: "J", state: .running, progressFraction: 1.7)
        #expect(board.activity(for: id)?.progressFraction == 1)
        board.update(jobID: id, name: "J", state: .running, progressFraction: -0.3)
        #expect(board.activity(for: id)?.progressFraction == 0)
    }

    @Test func removeDeletesTheRecord() {
        let (board, _) = makeBoard()
        let id = UUID()
        board.update(jobID: id, name: "J", state: .queued)
        board.remove(jobID: id)
        #expect(board.activity(for: id) == nil)
        #expect(board.all().isEmpty)
    }

    @Test func recordCountIsBounded() {
        let (board, _) = makeBoard()
        for i in 0..<60 {
            board.update(jobID: UUID(), name: "Job \(i)", state: .completed)
        }
        #expect(board.all().count == 50)
        #expect(board.all().first?.name == "Job 59") // newest kept, oldest dropped
    }

    @Test func updatesPostChangeNotification() {
        let (board, _) = makeBoard()
        var posts = 0
        let observer = NotificationCenter.default.addObserver(
            forName: .shortcutJobActivityChanged, object: nil, queue: nil
        ) { _ in posts += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }

        let id = UUID()
        board.update(jobID: id, name: "J", state: .queued)
        board.remove(jobID: id)
        #expect(posts == 2)
    }
}

// MARK: - Long-conversion dispatch

@MainActor
@Suite("Optimize media long-conversion dispatch", .serialized)
struct LongConversionDispatchTests {

    private let files: [(data: Data, filename: String, sourceURL: URL?)] = [(Data([0x01]), "movie.mp4", nil)]

    private func dispatch(
        harness: IntentTestHarness,
        isForeground: Bool,
        canContinueInForeground: Bool,
        hop: @escaping () async throws -> Void = {}
    ) async throws -> IntentDialog {
        try await OptimizeMediaOnTheFlyIntent.handleLongConversion(
            files: files,
            settings: OptimizationSettings(),
            predictedSeconds: SamiIntentServices.longConversionThreshold + 1,
            isForeground: isForeground,
            canContinueInForeground: canContinueInForeground,
            requestForegroundHop: hop
        )
    }

    @Test func foregroundIntentStartsContinuedTaskWithoutHop() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }
        harness.continuedProcessingAvailable = true

        var hops = 0
        _ = try await dispatch(harness: harness, isForeground: true, canContinueInForeground: false) {
            hops += 1
        }

        #expect(hops == 0)
        #expect(harness.startedContinuedJobs.count == 1)
        #expect(harness.startedContinuedJobs.first?.filenames == ["movie.mp4"])
        #expect(harness.enqueuedLongJobs.isEmpty)
    }

    @Test func backgroundedIntentHopsThenStartsContinuedTask() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }
        harness.continuedProcessingAvailable = true

        var hops = 0
        _ = try await dispatch(harness: harness, isForeground: false, canContinueInForeground: true) {
            hops += 1
        }

        #expect(hops == 1)
        #expect(harness.startedContinuedJobs.count == 1)
        #expect(harness.enqueuedLongJobs.isEmpty)
    }

    @Test func declinedForegroundHopFallsBackToQueuedJobWithReason() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }
        harness.continuedProcessingAvailable = true

        _ = try await dispatch(harness: harness, isForeground: false, canContinueInForeground: true) {
            throw StubError()
        }

        #expect(harness.startedContinuedJobs.isEmpty)
        #expect(harness.enqueuedLongJobs.count == 1)
        // The hop failure is a fallback, not policy — it must carry a reason.
        #expect(harness.enqueuedLongJobs.first?.fallbackReason != nil)
    }

    @Test func rejectedSubmissionFallsBackToQueuedJobWithReason() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }
        harness.continuedProcessingAvailable = true
        harness.startContinuedError = StubError() // BGTaskScheduler.submit refused

        let dialog = try await dispatch(harness: harness, isForeground: true, canContinueInForeground: false)

        #expect(harness.enqueuedLongJobs.count == 1)
        #expect(harness.enqueuedLongJobs.first?.filenames == ["movie.mp4"])
        // QA round 2, bug 1: a refused submission must NEVER be silent — the
        // queueing records why, and the dialog says the background start failed.
        let reason = try #require(harness.enqueuedLongJobs.first?.fallbackReason)
        #expect(!reason.isEmpty)
        // (String(describing:) escapes apostrophes, so match around them.)
        #expect(String(describing: dialog).contains("start this in the background"))
    }

    @Test func unsupportedPlatformGoesStraightToQueuedJobWithoutFallbackReason() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }
        harness.continuedProcessingAvailable = false

        var hops = 0
        _ = try await dispatch(harness: harness, isForeground: true, canContinueInForeground: true) {
            hops += 1
        }

        #expect(hops == 0)
        #expect(harness.startedContinuedJobs.isEmpty)
        #expect(harness.enqueuedLongJobs.count == 1)
        // Queued by policy (no continued processing on this platform), not a
        // failure — no scary fallback messaging.
        #expect(harness.enqueuedLongJobs.first?.fallbackReason == nil)
    }

    @Test func fallbackReasonsAreShortAndUserFacing() {
        #expect(OptimizeMediaOnTheFlyIntent.fallbackReason(for: ContinuedProcessingError.registrationFailed) == "task registration was refused")
        #expect(OptimizeMediaOnTheFlyIntent.fallbackReason(for: ContinuedProcessingError.unsupported) == "not supported on this device")
        let nsError = NSError(domain: "BGTaskSchedulerErrorDomain", code: 1)
        #expect(OptimizeMediaOnTheFlyIntent.fallbackReason(for: nsError) == "BGTaskSchedulerErrorDomain 1")
    }
}

// MARK: - Runner

@MainActor
@Suite("Continued optimization runner", .serialized)
struct ContinuedOptimizationRunnerTests {

    /// Records the runner's expiration-fallback requeues.
    @MainActor
    final class RequeueRecorder {
        var calls: [(job: TaskDefinition, remaining: Int)] = []
    }

    /// One runner + its collaborators over a real temp staging folder.
    @MainActor
    final class RunnerHarness {
        let scheduler = FakeContinuedScheduler()
        let optimizer = MockOptimizer()
        let board: ShortcutJobActivityBoard
        let notifier = MockShortcutNotifier()
        let store = MockJobStore()
        let folder: URL
        var job: TaskDefinition
        let runner: ContinuedOptimizationRunner
        private let requeueRecorder = RequeueRecorder()
        var requeued: [(job: TaskDefinition, remaining: Int)] { requeueRecorder.calls }

        /// Records the runner's resumable checkpoints (Pano-Owl-style
        /// expiration survival).
        @MainActor
        final class CheckpointRecorder {
            var calls: [(job: TaskDefinition, folder: URL, files: [String], remaining: Int)] = []
        }
        private let checkpointRecorder = CheckpointRecorder()
        var checkpoints: [(job: TaskDefinition, folder: URL, files: [String], remaining: Int)] { checkpointRecorder.calls }

        /// Output-delivery recordings (bug 3): folders handed to the deliver
        /// seam after a successful batch.
        @MainActor
        final class DeliveryRecorder {
            var folders: [URL] = []
            var report = DeliveryReport(photosCount: 0, filesCount: 1)
        }
        let delivery = DeliveryRecorder()

        init() throws {
            let suiteName = "RunnerTests-\(UUID().uuidString)"
            board = ShortcutJobActivityBoard(defaults: UserDefaults(suiteName: suiteName)!)
            folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("RunnerTests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            job = TaskDefinition(name: "Shortcuts Optimize Test")
            store.jobs = [job]

            let recorder = requeueRecorder
            let checkpointRec = checkpointRecorder
            let delivery = delivery
            runner = ContinuedOptimizationRunner(
                scheduler: scheduler,
                makeOptimizer: { [optimizer] in optimizer },
                board: board,
                notifier: notifier,
                jobStore: { [store] in store },
                requeue: { j, n in recorder.calls.append((j, n)) },
                checkpointResumable: { j, folder, files, remaining in
                    checkpointRec.calls.append((j, folder, files, remaining))
                },
                deliver: { folder in
                    delivery.folders.append(folder)
                    return delivery.report
                }
            )
        }

        func stage(_ filenames: [String]) throws -> [String] {
            for name in filenames {
                try Data([0x01, 0x02, 0x03]).write(to: folder.appendingPathComponent(name))
            }
            return filenames
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: folder)
        }

        /// Starts the job and awaits the encode task to finish.
        func startAndAwait(files: [String]) async throws {
            try runner.start(job: job, folder: folder, files: files, settings: OptimizationSettings())
            await runner.activeWork[job.id]?.value
        }
    }

    @Test func successfulRunReplacesFilesStampsStoreAndNotifies() async throws {
        let harness = try RunnerHarness()
        defer { harness.cleanUp() }
        let files = try harness.stage(["a.mp4"])

        var midRunUnits: [Int64] = []
        let handleUnits = { harness.scheduler.handles.first?.progress.completedUnitCount ?? -1 }
        harness.optimizer.progressScript = { report in
            report(0.42); midRunUnits.append(handleUnits())
            report(0.90); midRunUnits.append(handleUnits())
            report(0.50); midRunUnits.append(handleUnits()) // monotonic hold
        }

        try await harness.startAndAwait(files: files)

        // Request used the per-job wildcard-instance identifier.
        let request = try #require(harness.scheduler.requests.first)
        #expect(request.identifier == ContinuedOptimizationRunner.identifierPrefix + harness.job.id.uuidString)
        #expect(request.title == "Optimizing a.mp4")

        // Real encoder progress drove the system pill, monotonic.
        #expect(midRunUnits == [42, 90, 90])
        let handle = try #require(harness.scheduler.handles.first)
        #expect(handle.progress.totalUnitCount == 100)
        #expect(handle.progress.completedUnitCount == 100)
        #expect(handle.completions == [true])

        // Output replaced the original atomically.
        let staged = try FileManager.default.contentsOfDirectory(atPath: harness.folder.path)
        #expect(staged == ["a (optimized).jpg"])

        // Store stamped with a real run summary.
        let stamped = try #require(harness.store.jobs.first)
        #expect(stamped.lastRunDate != nil)
        #expect(stamped.lastRunSummary?.totalAssets == 1)
        #expect(stamped.lastRunSummary?.successfulOptimizations == 1)

        // Outputs delivered out of the hidden staging folder (bug 3) and the
        // destination recorded on the board + in the notification.
        #expect(harness.delivery.folders == [harness.folder])
        let activity = try #require(harness.board.activity(for: harness.job.id))
        #expect(activity.state == .completed)
        #expect(activity.detail?.contains(DeliveryReport.filesLocationDescription) == true)
        #expect(activity.deliveredToFiles == 1)
        #expect(harness.notifier.completed.count == 1)
        #expect(harness.notifier.completed.first?.primaryFilename == "a.mp4")
        #expect(harness.notifier.completed.first?.destination?.contains(DeliveryReport.filesLocationDescription) == true)
        #expect(harness.notifier.failed.isEmpty)
        #expect(harness.requeued.isEmpty)
    }

    @Test func multiFileRunReportsPerFileTitlesAndCount() async throws {
        let harness = try RunnerHarness()
        defer { harness.cleanUp() }
        let files = try harness.stage(["a.mp4", "b.mov"])

        try await harness.startAndAwait(files: files)

        #expect(harness.scheduler.requests.first?.title == "Optimizing 2 files")
        let handle = try #require(harness.scheduler.handles.first)
        #expect(handle.progress.totalUnitCount == 200)
        #expect(handle.progress.completedUnitCount == 200)
        #expect(handle.titles.map(\.title) == ["Optimizing a.mp4", "Optimizing b.mov"])
        #expect(handle.titles.last?.subtitle == "File 2 of 2 — Sami")
        #expect(harness.notifier.completed.first?.fileCount == 2)
        #expect(harness.notifier.completed.first?.primaryFilename == nil)
    }

    @Test func encoderFailureMarksBoardFailedAndNotifies() async throws {
        let harness = try RunnerHarness()
        defer { harness.cleanUp() }
        let files = try harness.stage(["a.mp4"])
        harness.optimizer.error = StubError()

        try await harness.startAndAwait(files: files)

        let activity = try #require(harness.board.activity(for: harness.job.id))
        #expect(activity.state == .failed)
        #expect(activity.detail == "Couldn't optimize a.mp4")
        #expect(harness.notifier.failed.count == 1)
        #expect(harness.scheduler.handles.first?.completions == [false])
        #expect(harness.requeued.isEmpty)
        // Original input is untouched.
        #expect(FileManager.default.fileExists(atPath: harness.folder.appendingPathComponent("a.mp4").path))
    }

    /// QA round 3, bug 1: backgrounding mid-encode used to die with
    /// "operation interrupted". The system expiring the task now CHECKPOINTS
    /// the job as resumable (Pano-Owl pattern) over its surviving staged
    /// inputs — it does NOT fall back to the silent queued path, and it never
    /// reports failure.
    @Test func expirationCheckpointsRemainingWorkAsResumable() async throws {
        let harness = try RunnerHarness()
        defer { harness.cleanUp() }
        let files = try harness.stage(["a.mp4", "b.mov"])

        try harness.runner.start(job: harness.job, folder: harness.folder, files: files, settings: OptimizationSettings())
        // Expire before the encode task gets scheduled: deterministic cancel
        // with zero files completed.
        harness.scheduler.handles.first?.expire()
        await harness.runner.activeWork[harness.job.id]?.value

        // Resumable checkpoint, NOT a silent requeue, NOT a failure. (The
        // board flip to .resumable is the production default's job; this
        // harness injects a recorder, so we assert the checkpoint seam fired.)
        #expect(harness.checkpoints.count == 1)
        #expect(harness.checkpoints.first?.job.id == harness.job.id)
        #expect(harness.checkpoints.first?.remaining == 2) // nothing finished
        #expect(harness.checkpoints.first?.files == ["a.mp4", "b.mov"]) // both survive
        #expect(harness.requeued.isEmpty) // resumable path took over
        #expect(harness.scheduler.handles.first?.completions == [false])
        #expect(harness.notifier.completed.isEmpty)
        #expect(harness.notifier.failed.isEmpty) // NOT "interrupted"/"failed"
        // Inputs still staged for the resume.
        #expect(FileManager.default.fileExists(atPath: harness.folder.appendingPathComponent("a.mp4").path))
        #expect(FileManager.default.fileExists(atPath: harness.folder.appendingPathComponent("b.mov").path))
    }

    /// Only the UNFINISHED files are checkpointed: a partial batch resumes
    /// from where it left off, not from the start.
    @Test func partialBatchCheckpointsOnlyRemainingFiles() async throws {
        let harness = try RunnerHarness()
        defer { harness.cleanUp() }
        let files = try harness.stage(["a.mp4", "b.mov", "c.mov"])

        // Let the first file finish, then expire mid-batch.
        var encoded = 0
        harness.optimizer.progressScript = { _ in
            encoded += 1
            if encoded == 2 { harness.scheduler.handles.first?.expire() }
        }
        try await harness.startAndAwait(files: files)

        let checkpoint = try #require(harness.checkpoints.first)
        #expect(checkpoint.remaining == 2)             // a.mp4 finished
        #expect(checkpoint.files == ["b.mov", "c.mov"]) // resume from b
        #expect(harness.notifier.failed.isEmpty)
    }

    @Test func rejectedSubmissionThrowsAndLeavesNoActivity() async throws {
        let harness = try RunnerHarness()
        defer { harness.cleanUp() }
        let files = try harness.stage(["a.mp4"])
        harness.scheduler.error = StubError()

        #expect(throws: StubError.self) {
            try harness.runner.start(job: harness.job, folder: harness.folder, files: files, settings: OptimizationSettings())
        }
        #expect(harness.board.activity(for: harness.job.id) == nil)
        #expect(harness.runner.activeWork.isEmpty)
    }
}

// MARK: - Resumable-encode policy (QA round 3, bug 1)

@Suite("Resumable encode policy")
struct ResumableEncodePolicyTests {

    @Test func keepaliveNudgesOneUnitButNeverPastCeiling() {
        // Below the ceiling: advances by one (fills a quiet encoder gap).
        #expect(ResumableEncodePolicy.keepaliveNudge(current: 10, ceiling: 99) == 11)
        // At the ceiling: holds — never reports a file finished early.
        #expect(ResumableEncodePolicy.keepaliveNudge(current: 99, ceiling: 99) == 99)
        // Already past (real encoder overtook it): never rewinds.
        #expect(ResumableEncodePolicy.keepaliveNudge(current: 120, ceiling: 99) == 120)
    }

    @Test func keepaliveCeilingStaysOneUnitShyOfDone() {
        // Single file: ceiling is 99 of 100 — success is the only thing that
        // reports 100.
        #expect(ResumableEncodePolicy.keepaliveCeiling(forFileIndex: 0, fileCount: 1) == 99)
        // Three files: ceiling is 299 of 300, regardless of current file.
        #expect(ResumableEncodePolicy.keepaliveCeiling(forFileIndex: 0, fileCount: 3) == 299)
        #expect(ResumableEncodePolicy.keepaliveCeiling(forFileIndex: 2, fileCount: 3) == 299)
    }

    @Test func keepaliveIntervalIsWellInsideTheStallWindow() {
        // dasd marks a task stalled at ~30 s; the keepalive must fire sooner.
        #expect(ResumableEncodePolicy.keepaliveInterval < 30)
    }

    @Test func resumesOnlyWhenWorkRemains() {
        #expect(ResumableEncodePolicy.shouldResume(filesRemaining: 2))
        #expect(ResumableEncodePolicy.shouldResume(filesRemaining: 1))
        #expect(!ResumableEncodePolicy.shouldResume(filesRemaining: 0))
    }

    // QA round 3, bug 2: the in-app live progress row must appear the instant
    // the intent foregrounds the app for an actively-working job — not only
    // after the user taps Run.
    @Test func liveProgressRowShowsForRunningOrResumingJobWhilePipelineIdle() {
        // Running encode (the foreground-from-intent case): show it now.
        #expect(ResumableEncodePolicy.showsLiveProgressRow(inAppPipelineIdle: true, activityState: .running))
        // Resuming after expiration: also show it.
        #expect(ResumableEncodePolicy.showsLiveProgressRow(inAppPipelineIdle: true, activityState: .resumable))
    }

    @Test func liveProgressRowHiddenWhenPipelineBusyOrJobNotWorking() {
        // In-app run already drives its own progress UI — never stack them.
        #expect(!ResumableEncodePolicy.showsLiveProgressRow(inAppPipelineIdle: false, activityState: .running))
        // Non-working states don't get a progress bar.
        #expect(!ResumableEncodePolicy.showsLiveProgressRow(inAppPipelineIdle: true, activityState: .queued))
        #expect(!ResumableEncodePolicy.showsLiveProgressRow(inAppPipelineIdle: true, activityState: .failed))
        #expect(!ResumableEncodePolicy.showsLiveProgressRow(inAppPipelineIdle: true, activityState: .completed))
        #expect(!ResumableEncodePolicy.showsLiveProgressRow(inAppPipelineIdle: true, activityState: nil))
    }
}

#if os(iOS)
@Suite("Resume checkpoint persistence")
struct ResumeCheckpointTests {

    @Test func roundTripsThroughTheStagingFolder() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ResumeCheckpointTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let id = UUID()
        let checkpoint = ResumeCheckpoint(jobID: id, jobName: "Shortcuts Optimize", files: ["b.mov", "c.mov"])
        checkpoint.save(to: folder)

        let loaded = try #require(ResumeCheckpoint.load(from: folder))
        #expect(loaded == checkpoint)
        #expect(loaded.files == ["b.mov", "c.mov"])

        ResumeCheckpoint.remove(from: folder)
        #expect(ResumeCheckpoint.load(from: folder) == nil)
    }
}
#endif

// MARK: - Get Job Status with background activity

@MainActor
@Suite("Job status with background activity", .serialized)
struct JobStatusActivityTests {

    private func status(of job: TaskDefinition) async throws -> String? {
        let intent = GetJobStatusIntent()
        intent.job = TaskEntity(id: job.id.uuidString, name: job.name, taskDefinition: job)
        return try await intent.perform().value
    }

    @Test func runningContinuedJobReportsLiveProgress() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }

        let job = TaskDefinition(name: "Shortcuts Optimize")
        harness.store.jobs = [job]
        harness.activities[job.id] = ShortcutJobActivity(
            jobID: job.id, name: job.name, state: .running,
            progressFraction: 0.37, fileCount: 1, detail: "movie.mp4", updatedAt: Date()
        )

        #expect(try await status(of: job) == "Optimizing — 37% (movie.mp4)")
    }

    @Test func failedContinuedJobReportsFailureUntilNextRun() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }

        var job = TaskDefinition(name: "Shortcuts Optimize")
        harness.store.jobs = [job]
        harness.activities[job.id] = ShortcutJobActivity(
            jobID: job.id, name: job.name, state: .failed,
            progressFraction: 0, fileCount: 1,
            detail: "Couldn't optimize movie.mp4", updatedAt: Date()
        )

        #expect(try await status(of: job) == "Failed — Couldn't optimize movie.mp4")

        // A successful run after the failure supersedes the stale record.
        job.lastRunDate = Date().addingTimeInterval(60)
        harness.store.jobs = [job]
        #expect(try await status(of: job)?.hasPrefix("Idle — last ran") == true)
    }

    @Test func queuedStagedJobStillReportsQueued() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }

        let job = TaskDefinition(name: "Shortcuts Optimize")
        harness.store.jobs = [job]
        harness.queuedIDs = [job.id]
        harness.activities[job.id] = ShortcutJobActivity(
            jobID: job.id, name: job.name, state: .queued,
            progressFraction: 0, fileCount: 2,
            detail: "Runs the next time Sami opens", updatedAt: Date()
        )

        #expect(try await status(of: job) == "Queued")
    }
}
