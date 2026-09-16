//
//  ContinuedProcessingService.swift
//  Sami
//
//  iOS 26 continued-processing support for the Optimize Media intent's
//  long-video safety valve (`SamiIntentServices.longConversionThreshold`).
//
//  Build 34 staged long conversions into a silent queued job ("check Job
//  Status") that only ran the next time the app opened. This service runs
//  the encode *immediately* in a `BGContinuedProcessingTask` instead: the
//  system shows its progress pill while the encode continues with the app
//  backgrounded, the shortcut returns right away, and a local notification
//  fires on completion. If the system rejects the submission (`.fail`
//  strategy) the build-34 queued-job path is used unchanged.
//
//  Everything here is testable without BGTaskScheduler:
//  - `LongEncodePolicy` is a pure decision function.
//  - `ContinuedProcessingScheduling` / `ContinuedProcessingTaskHandle`
//    abstract the scheduler + task; production wraps BGTaskScheduler
//    (iOS only — `BGContinuedProcessingTask` is API_UNAVAILABLE on macOS).
//  - `ShortcutJobActivityBoard` persists ad-hoc job states in an
//    injectable UserDefaults so Get Job Status and the in-app job list can
//    show queued/running/done/failed (+ progress) for shortcut jobs.
//  - `ContinuedOptimizationRunner` orchestrates with injected seams.
//

import Foundation
import os

#if os(iOS)
import BackgroundTasks
#endif

/// Runtime trace for the Optimize Media long-conversion pipeline. Every
/// decision point logs here (QA round 2, bug 1: the chime-and-die failure
/// was invisible) — watch with:
/// `log stream --predicate 'subsystem == "com.blainemiller.Sami"'`
let shortcutJobLog = Logger(subsystem: "com.blainemiller.Sami", category: "ShortcutJobs")

// MARK: - Policy (pure, hermetic)

/// Decides what to do with an Optimize Media request whose conversion time
/// has been predicted. Mirrors the AppIntents execution-mode semantics
/// without importing AppIntents (same pattern as Pano Owl's
/// IntentForegroundGate) so the policy is testable on any host.
// Pure decision logic with no main-actor state — keep nonisolated so the
// Decision's synthesized Equatable conformance is usable from nonisolated
// contexts (tests), despite the module's default MainActor isolation.
nonisolated enum LongEncodePolicy {
    enum Decision: Equatable, Sendable {
        /// Fast enough — convert inline and return the files.
        case inline
        /// Run in a BGContinuedProcessingTask (system progress pill). When
        /// `needsForegroundHop` is true the intent must first bring the app
        /// to the foreground (`continueInForeground`) — continued-processing
        /// requests are submitted on behalf of the foregrounded app.
        case continuedProcessing(needsForegroundHop: Bool)
        /// Build-34 fallback: stage the files into a one-off queued job.
        case queuedJob
    }

    static func decision(
        predictedSeconds: TimeInterval?,
        threshold: TimeInterval,
        continuedProcessingSupported: Bool,
        isForeground: Bool,
        canContinueInForeground: Bool
    ) -> Decision {
        guard let predictedSeconds, predictedSeconds > threshold else { return .inline }
        guard continuedProcessingSupported else { return .queuedJob }
        if isForeground { return .continuedProcessing(needsForegroundHop: false) }
        return canContinueInForeground
            ? .continuedProcessing(needsForegroundHop: true)
            : .queuedJob
    }
}

// MARK: - Resumable-encode policy (pure, hermetic)

/// Decisions for keeping a long encode alive in a `BGContinuedProcessingTask`
/// and resuming it across an expiration — the Sami sibling of Pano Owl's
/// `ContinuedStitchPolicy`. Free of BackgroundTasks/AppIntents imports so the
/// rules are testable on any host.
///
/// Why this exists — device QA round 3 (build 36): the continued task ran,
/// but the moment the user backgrounded the app mid-encode it died with
/// AVFoundation's "operation interrupted" (-11847). Two Pano-Owl lessons fix
/// it:
///
///   (a) **Keepalive.** `dasd` force-expires a continued task that doesn't
///       move its `progress` for ~30 s (Apple forums 805554), and a long
///       single-file encode legitimately goes quiet between percent ticks. A
///       tiny periodic bump keeps the task visibly alive so the system never
///       reclaims it (which is what surfaced as "operation interrupted").
///
///   (b) **Resumable checkpoint.** Locking the device / a long encode that
///       genuinely outlives one continued-processing window WILL expire the
///       task — nothing in the API prevents it. So the job is made resumable:
///       its staged inputs already live in Application Support and each
///       original is deleted only after its optimized output is written, so
///       the staging folder is itself the checkpoint. On expiration the job
///       is marked *paused/resumable* (not silently dropped), and the next
///       time Sami foregrounds it resumes from the remaining files instead of
///       failing.
enum ResumableEncodePolicy {

    /// `dasd` marks a continued task stalled after ~30 s without progress
    /// movement; bump well inside that so a quiet encode never looks dead.
    static let keepaliveInterval: TimeInterval = 20

    /// Total progress units per file. 100 (not 1) gives the keepalive room to
    /// nudge the bar forward by a single unit without ever overtaking the real
    /// encoder fraction — fine-grained units read as steady forward motion.
    static let progressUnitsPerFile: Int64 = 100

    /// The largest a keepalive nudge may push `completed` toward `total` so it
    /// never reports a file as finished before the encoder actually does
    /// (which would let the pill hit 100% early). One unit shy of the next
    /// file boundary.
    static func keepaliveCeiling(forFileIndex index: Int, fileCount: Int) -> Int64 {
        let total = progressUnitsPerFile * Int64(max(fileCount, 1))
        // Stop one unit before the very end so success is the only thing that
        // reports completion.
        return max(0, total - 1)
    }

    /// One keepalive tick: nudge `current` forward by a unit, clamped so it
    /// never passes `ceiling` and never rewinds. Returns the new value (==
    /// current when already at/over the ceiling). Pure so the cadence logic is
    /// testable without a timer.
    static func keepaliveNudge(current: Int64, ceiling: Int64) -> Int64 {
        guard current < ceiling else { return current }
        return current + 1
    }

    /// When a continued task expires (system/user/lock), should the remaining
    /// work be made resumable? Yes whenever any file is still unencoded —
    /// the staging folder holds them, so a resume finishes the job. (If every
    /// file finished there is nothing to resume and the run already
    /// completed.)
    static func shouldResume(filesRemaining: Int) -> Bool {
        filesRemaining > 0
    }

    /// Bug 2 (QA round 3): whether a task row should show a LIVE in-app
    /// progress row for a shortcut-initiated job the instant the app
    /// foregrounds — so the user sees the encode processing immediately,
    /// without tapping Run. True when the in-app pipeline is idle for this
    /// task (so the two progress UIs never stack) and the shortcut job is
    /// actively working (running) or about to resume (resumable). A
    /// `.completed` activity is covered by the normal "Last:" row; `.queued`
    /// and `.failed` get their own (non-progress) lines. Pure so the
    /// foreground-immediacy contract is testable without SwiftUI.
    static func showsLiveProgressRow(
        inAppPipelineIdle: Bool,
        activityState: ShortcutJobActivity.State?
    ) -> Bool {
        guard inAppPipelineIdle else { return false }
        switch activityState {
        case .running, .resumable: return true
        case .queued, .failed, .completed, .none: return false
        }
    }
}

// MARK: - Ad-hoc job activity board

/// One ad-hoc (shortcut-initiated) job's last known state. Persisted so the
/// Get Job Status intent and the in-app job list can report jobs that were
/// never started from the UI.
struct ShortcutJobActivity: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        case queued, running, completed, failed
        /// The continued task expired mid-encode (the system reclaimed it —
        /// backgrounding/locking the device does this). The staged inputs
        /// survive, so the job RESUMES (a fresh continued-processing
        /// submission) the next time Sami foregrounds — Pano-Owl-style.
        case resumable
    }

    var jobID: UUID
    var name: String
    var state: State
    /// 0...1 across the whole batch; meaningful while `.running`.
    var progressFraction: Double
    var fileCount: Int
    /// Human-readable context: current filename, failure reason, summary.
    var detail: String?
    var updatedAt: Date
    /// Output delivery (QA round 2, bug 3): how many optimized files landed
    /// in Photos / the visible Documents/Optimized folder. Optional so
    /// records persisted by older builds keep decoding.
    var deliveredToPhotos: Int? = nil
    var deliveredToFiles: Int? = nil
}

extension Notification.Name {
    /// Posted (in-process) whenever the activity board changes, so AppState
    /// can refresh the job list / statuses while a continued task runs.
    static let shortcutJobActivityChanged = Notification.Name("ShortcutJobActivityChanged")
}

/// UserDefaults-backed store of ad-hoc job activity. `UserDefaults` is
/// injected so tests use a private suite.
@MainActor
final class ShortcutJobActivityBoard {
    static let shared = ShortcutJobActivityBoard()

    private let defaults: UserDefaults
    private let key = "com.sami.shortcutJobActivity"
    /// Bounded like ShortcutTaskQueue — drop the oldest beyond this.
    private let maxRecords = 50

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func update(
        jobID: UUID,
        name: String,
        state: ShortcutJobActivity.State,
        progressFraction: Double = 0,
        fileCount: Int = 0,
        detail: String? = nil,
        deliveredToPhotos: Int? = nil,
        deliveredToFiles: Int? = nil
    ) {
        var records = all()
        records.removeAll { $0.jobID == jobID }
        records.insert(
            ShortcutJobActivity(
                jobID: jobID,
                name: name,
                state: state,
                progressFraction: min(max(progressFraction, 0), 1),
                fileCount: fileCount,
                detail: detail,
                updatedAt: Date(),
                deliveredToPhotos: deliveredToPhotos,
                deliveredToFiles: deliveredToFiles
            ),
            at: 0
        )
        save(Array(records.prefix(maxRecords)))
        NotificationCenter.default.post(name: .shortcutJobActivityChanged, object: jobID)
    }

    func activity(for jobID: UUID) -> ShortcutJobActivity? {
        all().first { $0.jobID == jobID }
    }

    /// Newest first.
    func all() -> [ShortcutJobActivity] {
        guard let data = defaults.data(forKey: key),
              let records = try? JSONDecoder().decode([ShortcutJobActivity].self, from: data) else {
            return []
        }
        return records
    }

    func remove(jobID: UUID) {
        save(all().filter { $0.jobID != jobID })
        NotificationCenter.default.post(name: .shortcutJobActivityChanged, object: jobID)
    }

    private func save(_ records: [ShortcutJobActivity]) {
        if let data = try? JSONEncoder().encode(records) {
            defaults.set(data, forKey: key)
        }
    }
}

// MARK: - Scheduler seams

/// What the runner needs from a live continued-processing task. Production
/// wraps `BGContinuedProcessingTask`; tests use an in-memory handle.
@MainActor
protocol ContinuedProcessingTaskHandle: AnyObject {
    /// Drives the system progress pill (NSProgressReporting).
    var progress: Progress { get }
    var expirationHandler: (() -> Void)? { get set }
    func updateTitle(_ title: String, subtitle: String)
    func setTaskCompleted(success: Bool)
}

enum ContinuedProcessingError: Error {
    /// Registration refused (identifier not covered by the Info.plist
    /// wildcard) — programming error, but degrade to the queued job.
    case registrationFailed
    /// Platform/OS has no continued processing (macOS).
    case unsupported
}

/// Registers + submits a continued-processing request. Throws when the
/// system can't run the task now (`.fail` strategy → the caller falls back
/// to the queued-job path).
@MainActor
protocol ContinuedProcessingScheduling {
    func start(
        identifier: String,
        title: String,
        subtitle: String,
        launchHandler: @escaping @MainActor (any ContinuedProcessingTaskHandle) -> Void
    ) throws
}

#if os(iOS)

/// Production handle — thin pass-through over BGContinuedProcessingTask.
@MainActor
final class BGContinuedProcessingHandle: ContinuedProcessingTaskHandle {
    private let task: BGContinuedProcessingTask

    init(task: BGContinuedProcessingTask) {
        self.task = task
    }

    var progress: Progress { task.progress }

    var expirationHandler: (() -> Void)? {
        didSet {
            let handler = expirationHandler
            // BGTask may fire expiration on any queue; hop to main where
            // the runner's state lives.
            task.expirationHandler = handler.map { h in
                { DispatchQueue.main.async { h() } }
            }
        }
    }

    func updateTitle(_ title: String, subtitle: String) {
        task.updateTitle(title, subtitle: subtitle)
    }

    func setTaskCompleted(success: Bool) {
        task.setTaskCompleted(success: success)
    }
}

/// Production scheduler. Identifiers are one-shot UUID-suffixed instances of
/// the Info.plist wildcard (`com.blainemiller.Sami.continued.*`) — continued
/// tasks are exempt from the register-before-launch-finishes rule, and each
/// identifier is registered exactly once (the system kills the app on double
/// registration of the *same* identifier, hence the UUID suffix).
@MainActor
struct BGContinuedProcessingScheduler: ContinuedProcessingScheduling {
    func start(
        identifier: String,
        title: String,
        subtitle: String,
        launchHandler: @escaping @MainActor (any ContinuedProcessingTaskHandle) -> Void
    ) throws {
        let registered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: identifier,
            using: .main
        ) { task in
            guard let continued = task as? BGContinuedProcessingTask else {
                shortcutJobLog.error("Continued task launched with unexpected type for \(identifier, privacy: .public)")
                task.setTaskCompleted(success: false)
                return
            }
            shortcutJobLog.info("Continued task launch handler fired for \(identifier, privacy: .public)")
            // Registered with the main queue, so we're on the main actor.
            MainActor.assumeIsolated {
                launchHandler(BGContinuedProcessingHandle(task: continued))
            }
        }
        guard registered else {
            shortcutJobLog.error("BGTaskScheduler.register REFUSED identifier \(identifier, privacy: .public) — not covered by the Info.plist wildcard?")
            throw ContinuedProcessingError.registrationFailed
        }
        shortcutJobLog.info("Registered continued-processing identifier \(identifier, privacy: .public)")

        let request = BGContinuedProcessingTaskRequest(
            identifier: identifier,
            title: title,
            subtitle: subtitle
        )
        // .fail (not .queue): if the system can't run the encode right now we
        // want to know synchronously so the intent can fall back to the
        // build-34 queued job — never a silent pill that dies in the switcher.
        request.strategy = .fail
        // CPU-only (SVT-AV1 / AVAssetWriter) — the GPU resource (and its
        // entitlement) is deliberately NOT requested.
        do {
            try BGTaskScheduler.shared.submit(request)
            shortcutJobLog.info("Submitted continued-processing request \(identifier, privacy: .public)")
        } catch {
            shortcutJobLog.error("BGTaskScheduler.submit REJECTED \(identifier, privacy: .public): \(error, privacy: .public) — falling back to the queued path")
            throw error
        }
    }
}

#endif

// MARK: - Completion notifications seam

@MainActor
protocol ShortcutOptimizationNotifying {
    /// `destination` is the user-facing "where did my files go" summary
    /// ("2 saved to Photos", "1 in Files ▸ Sami ▸ Optimized", …).
    func notifyCompleted(jobName: String, fileCount: Int, primaryFilename: String?, destination: String?) async
    func notifyFailed(jobName: String, reason: String) async
    /// The continued-processing submission was refused and the work was
    /// queued for later instead — tell the user so the failure is never
    /// silent (QA round 2, bug 1).
    func notifyQueuedFallback(jobName: String, reason: String) async
}

// MARK: - Runner

/// Runs a staged one-off shortcut job inside a continued-processing task:
/// submits the request, pipes encoder progress into the task's `progress`
/// (the system pill), keeps the activity board current, replaces each staged
/// original with its optimized output atomically, posts a completion
/// notification, and on expiration cancels cleanly and re-queues the job on
/// the build-34 path so the work is never lost.
@MainActor
final class ContinuedOptimizationRunner {
    /// Instance identifiers: `com.blainemiller.Sami.continued.<job UUID>`.
    /// The wildcard form must be listed in BGTaskSchedulerPermittedIdentifiers.
    static let identifierPrefix = "com.blainemiller.Sami.continued."
    static let wildcardIdentifier = identifierPrefix + "*"

    /// Same per-file progress granularity as the inline intent path.
    static let progressUnitsPerFile: Int64 = 100

    private let scheduler: any ContinuedProcessingScheduling
    private let makeOptimizer: () -> any OnTheFlyOptimizing
    private let board: ShortcutJobActivityBoard
    private let notifier: any ShortcutOptimizationNotifying
    private let jobStore: () -> any JobStoring
    /// Expiration fallback: hand the job to the queued path (ShortcutTaskQueue
    /// + BGProcessing reschedule in production). Used only when the job is NOT
    /// resumable (defensive — every expiration with work remaining now
    /// checkpoints as `.resumable` instead).
    private let requeue: @MainActor (TaskDefinition, Int) -> Void
    /// Resumable checkpoint (Pano-Owl pattern): records that an expired job's
    /// staging folder still holds `filesRemaining` un-encoded files so the
    /// foreground can resume it. Production marks the activity board
    /// `.resumable`; tests record. Distinct from `requeue` so the resume path
    /// is observable.
    private let checkpointResumable: @MainActor (TaskDefinition, _ folder: URL, _ files: [String], _ remaining: Int) -> Void
    /// Output delivery (QA round 2, bug 3): moves the optimized files out of
    /// the hidden staging folder to Photos / Documents/Optimized once the
    /// whole batch succeeds. Production uses OutputDeliveryService.
    private let deliver: @MainActor (URL) async -> DeliveryReport

    /// Live work, keyed by job ID. Exposed so tests can await completion
    /// deterministically (production fire-and-forgets).
    private(set) var activeWork: [UUID: Task<Void, Never>] = [:]

    init(
        scheduler: any ContinuedProcessingScheduling,
        makeOptimizer: @escaping () -> any OnTheFlyOptimizing,
        board: ShortcutJobActivityBoard,
        notifier: any ShortcutOptimizationNotifying,
        jobStore: @escaping () -> any JobStoring,
        requeue: @escaping @MainActor (TaskDefinition, Int) -> Void,
        checkpointResumable: @escaping @MainActor (TaskDefinition, URL, [String], Int) -> Void = { job, folder, files, remaining in
            ShortcutJobActivityBoard.shared.update(
                jobID: job.id, name: job.name, state: .resumable,
                progressFraction: 0, fileCount: remaining,
                detail: String(localized: "Paused by the system — resumes when you open Sami")
            )
        },
        deliver: @escaping @MainActor (URL) async -> DeliveryReport = { folder in
            await OutputDeliveryService().deliverOutputs(
                from: folder,
                manifest: StagedJobManifest.load(from: folder)
            )
        }
    ) {
        self.scheduler = scheduler
        self.makeOptimizer = makeOptimizer
        self.board = board
        self.notifier = notifier
        self.jobStore = jobStore
        self.requeue = requeue
        self.checkpointResumable = checkpointResumable
        self.deliver = deliver
    }

    /// Submits the continued-processing task for a staged job. Throws if the
    /// system refuses (caller falls back to the queued path). On success the
    /// encode runs in the task's launch handler.
    func start(job: TaskDefinition, folder: URL, files: [String], settings: OptimizationSettings) throws {
        let title = files.count == 1
            ? String(localized: "Optimizing \(files[0])")
            : String(localized: "Optimizing \(files.count) files")

        try scheduler.start(
            identifier: Self.identifierPrefix + job.id.uuidString,
            title: title,
            subtitle: "Sami"
        ) { [weak self] handle in
            self?.run(job: job, folder: folder, files: files, settings: settings, handle: handle)
        }

        board.update(
            jobID: job.id, name: job.name, state: .running,
            progressFraction: 0, fileCount: files.count,
            detail: String(localized: "Waiting to start")
        )
    }

    /// Index of the file currently being encoded — shared between the encode
    /// task and the keepalive so the keepalive never nudges the pill past the
    /// current file's boundary. `Progress` is thread-safe; this Int is only
    /// read/written on the main actor (the runner is `@MainActor`), but the
    /// keepalive timer hops the main actor each tick.
    @MainActor
    private final class FileCursor {
        var index = 0
    }

    private func run(
        job: TaskDefinition,
        folder: URL,
        files: [String],
        settings: OptimizationSettings,
        handle: any ContinuedProcessingTaskHandle
    ) {
        handle.progress.totalUnitCount = ResumableEncodePolicy.progressUnitsPerFile * Int64(files.count)
        handle.progress.completedUnitCount = 0

        let cursor = FileCursor()
        let progressBox = UncheckedProgressBox(progress: handle.progress)

        // Keepalive (Pano-Owl lesson a): dasd force-expires a continued task
        // that doesn't move its progress for ~30 s, and a long single-file
        // encode legitimately goes quiet between percent ticks — that silent
        // expiration is exactly what surfaced on-device as AVFoundation's
        // "operation interrupted". Nudge one unit every 20 s, clamped below the
        // current file's boundary so it can never overtake the real encoder
        // fraction or report completion early. Real updates always move it
        // further forward; this only ever fills quiet gaps.
        let keepalive = Task { @MainActor [weak self] in
            guard self != nil else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(ResumableEncodePolicy.keepaliveInterval))
                if Task.isCancelled { break }
                let ceiling = ResumableEncodePolicy.keepaliveCeiling(
                    forFileIndex: cursor.index, fileCount: files.count
                )
                let next = ResumableEncodePolicy.keepaliveNudge(
                    current: progressBox.progress.completedUnitCount, ceiling: ceiling
                )
                progressBox.progress.completedUnitCount = next
            }
        }

        let work = Task { [weak self] in
            defer { keepalive.cancel() }
            guard let self else { return }
            await self.optimizeAll(
                job: job, folder: folder, files: files, settings: settings,
                handle: handle, cursor: cursor
            )
        }
        activeWork[job.id] = work

        handle.expirationHandler = { [weak self] in
            // Expiration: the SYSTEM (or the user / a device lock) reclaimed
            // the task. Stop the encode now — outputs are written atomically
            // and originals deleted only after a file fully succeeds, so
            // cancellation never leaves a corrupt file; at worst the current
            // file's partial work is discarded. The staging folder keeps the
            // remaining inputs, so `optimizeAll` checkpoints the job as
            // RESUMABLE (Pano-Owl lesson b) — the next foreground resumes it
            // instead of failing with "operation interrupted".
            keepalive.cancel()
            _ = self
            work.cancel()
        }
    }

    private func optimizeAll(
        job: TaskDefinition,
        folder: URL,
        files: [String],
        settings: OptimizationSettings,
        handle: any ContinuedProcessingTaskHandle,
        cursor: FileCursor
    ) async {
        defer { activeWork[job.id] = nil }

        let optimizer = makeOptimizer()
        let startedAt = Date()
        var originalBytes: Int64 = 0
        var optimizedBytes: Int64 = 0
        var completedFiles = 0

        for (index, filename) in files.enumerated() {
            if Task.isCancelled { break }
            cursor.index = index

            let base = Int64(index) * ResumableEncodePolicy.progressUnitsPerFile
            handle.updateTitle(String(localized: "Optimizing \(filename)"), subtitle: files.count == 1 ? "Sami" : String(localized: "File \(index + 1) of \(files.count) — Sami"))
            board.update(
                jobID: job.id, name: job.name, state: .running,
                progressFraction: Double(base) / Double(handle.progress.totalUnitCount),
                fileCount: files.count, detail: filename
            )

            let inputURL = folder.appendingPathComponent(filename)
            do {
                let data = try Data(contentsOf: inputURL)
                let progressBox = UncheckedProgressBox(progress: handle.progress)
                // Capture the constant locally so the @Sendable progress closure
                // doesn't reference the main-actor-isolated static property.
                let unitsPerFile = Self.progressUnitsPerFile
                let result = try await optimizer.optimize(
                    data: data,
                    filename: filename,
                    settings: settings,
                    onProgress: { fraction in
                        let clamped = min(max(fraction, 0), 1)
                        let units = base + Int64(clamped * Double(unitsPerFile))
                        // Monotonic + at most one update per whole unit — the
                        // pill (like Shortcuts) only needs steady movement.
                        if units > progressBox.progress.completedUnitCount {
                            progressBox.progress.completedUnitCount = units
                        }
                    }
                )
                if Task.isCancelled { break }

                // Atomic write of the optimized output, then delete the
                // original. A kill mid-write leaves only the intact original.
                let outputURL = folder.appendingPathComponent(result.filename)
                try result.data.write(to: outputURL, options: .atomic)
                if outputURL != inputURL {
                    try? FileManager.default.removeItem(at: inputURL)
                }

                originalBytes += Int64(data.count)
                optimizedBytes += Int64(result.data.count)
                completedFiles += 1
                await CloudStatsService.record(
                    original: data.count, optimized: result.data.count, filename: filename)
                handle.progress.completedUnitCount = base + ResumableEncodePolicy.progressUnitsPerFile
                board.update(
                    jobID: job.id, name: job.name, state: .running,
                    progressFraction: Double(handle.progress.completedUnitCount) / Double(handle.progress.totalUnitCount),
                    fileCount: files.count, detail: filename
                )
            } catch is CancellationError {
                break
            } catch {
                if Task.isCancelled { break }
                board.update(
                    jobID: job.id, name: job.name, state: .failed,
                    progressFraction: 0, fileCount: files.count,
                    detail: String(localized: "Couldn't optimize \(filename)")
                )
                await notifier.notifyFailed(jobName: job.name, reason: String(localized: "Couldn't optimize \(filename)."))
                handle.setTaskCompleted(success: false)
                return
            }
        }

        if Task.isCancelled {
            // Expired (Pano-Owl lesson b): the system reclaimed the task —
            // backgrounding or locking the device does this, and on-device it
            // used to surface as AVFoundation's "operation interrupted". The
            // staged inputs survive (each original is deleted only after its
            // optimized output is written), so the remaining files are a
            // CHECKPOINT: mark the job RESUMABLE and the next foreground
            // re-submits a fresh continued task that finishes the rest —
            // never a lost or "interrupted" job. `requeue` stays as a
            // defensive last resort only when nothing remains to resume.
            let remaining = files.count - completedFiles
            let remainingFiles = Array(files.suffix(remaining))
            if ResumableEncodePolicy.shouldResume(filesRemaining: remaining) {
                checkpointResumable(job, folder, remainingFiles, remaining)
            } else {
                requeue(job, remaining)
            }
            handle.setTaskCompleted(success: false)
            return
        }

        // Success: stamp the job's run on the store so Get Job Status /
        // the job list show a real last-run state.
        let summary = OptimizationSummary(
            totalAssets: files.count,
            successfulOptimizations: completedFiles,
            failedOptimizations: files.count - completedFiles,
            totalOriginalSize: originalBytes,
            totalOptimizedSize: optimizedBytes,
            duration: Date().timeIntervalSince(startedAt)
        )
        let store = jobStore()
        var stored = store.loadAll()
        if let index = stored.firstIndex(where: { $0.id == job.id }) {
            stored[index].lastRunDate = Date()
            stored[index].lastRunSummary = summary
            store.saveAll(stored)
        }

        // Deliver the outputs somewhere the user can see them (QA round 2,
        // bug 3) — before this, the optimized files died invisibly in the
        // staging folder.
        let report = await deliver(folder)
        shortcutJobLog.info("Job \(job.id, privacy: .public) delivered: \(report.locationSummary, privacy: .public)")

        board.update(
            jobID: job.id, name: job.name, state: .completed,
            progressFraction: 1, fileCount: files.count,
            detail: summary.formattedSavings + " saved — " + report.locationSummary,
            deliveredToPhotos: report.photosCount,
            deliveredToFiles: report.filesCount
        )
        await notifier.notifyCompleted(
            jobName: job.name,
            fileCount: files.count,
            primaryFilename: files.count == 1 ? files[0] : nil,
            destination: report.locationSummary
        )
        handle.setTaskCompleted(success: true)
    }
}

/// Foundation.Progress is documented thread-safe but isn't Sendable-annotated;
/// encoders deliver progress from worker threads.
private struct UncheckedProgressBox: @unchecked Sendable {
    let progress: Progress
}

#if os(iOS)

extension ContinuedOptimizationRunner {
    /// Production wiring. Held in a static so the runner (and its active
    /// work bookkeeping) outlives the intent's `perform()`.
    static let shared = ContinuedOptimizationRunner(
        scheduler: BGContinuedProcessingScheduler(),
        makeOptimizer: { SamiOnTheFlyOptimizer() },
        board: .shared,
        notifier: NotificationService.shared,
        jobStore: { SamiIntentServices.jobStore },
        requeue: { job, remaining in
            ShortcutTaskQueue.shared.enqueueTask(
                taskId: job.id,
                taskName: job.name,
                estimatedItemCount: remaining
            )
            BackgroundTaskService.scheduleBackgroundOptimization(requiresExternalPower: false)
        },
        checkpointResumable: { job, folder, files, remaining in
            // Persist the resume checkpoint: the remaining filenames live in
            // the staging folder, recorded in a manifest so a cold foreground
            // can resume even after the in-memory activity board is gone.
            ResumeCheckpoint(jobID: job.id, jobName: job.name, files: files).save(to: folder)
            ShortcutJobActivityBoard.shared.update(
                jobID: job.id, name: job.name, state: .resumable,
                progressFraction: 0, fileCount: remaining,
                detail: String(localized: "Paused by the system — resumes when you open Sami")
            )
            // The build-34 queued path is ALSO scheduled as a belt-and-braces
            // fallback (BGProcessing) in case the user never reopens Sami —
            // but the foreground resume below is the primary, visible path.
            ShortcutTaskQueue.shared.enqueueTask(
                taskId: job.id, taskName: job.name, estimatedItemCount: remaining
            )
            BackgroundTaskService.scheduleBackgroundOptimization(requiresExternalPower: false)
        }
    )

    /// Foreground resume (Pano-Owl pattern): the app just came forward, so a
    /// fresh continued-processing submission is legal. Scan the staging root
    /// for any `.resumable` checkpoint and re-submit it. Called on scene-phase
    /// `.active`. Best-effort: a refused submission stays `.resumable` and the
    /// queued BGProcessing fallback still covers the work, so nothing is lost.
    static func resumePausedJobs() {
        let board = ShortcutJobActivityBoard.shared
        let paused = board.all().filter { $0.state == .resumable }
        guard !paused.isEmpty else { return }
        for activity in paused {
            guard let folder = OneOffShortcutJobFactory.stagingFolder(for: activity.jobID),
                  let checkpoint = ResumeCheckpoint.load(from: folder) else { continue }
            // Only resume files still present on disk (a delivered file is gone).
            let remaining = checkpoint.files.filter {
                FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
            }
            guard !remaining.isEmpty else {
                board.remove(jobID: activity.jobID)
                continue
            }
            let store = SamiIntentServices.jobStore
            guard let job = store.loadAll().first(where: { $0.id == activity.jobID }) else { continue }
            let settings = job.optimizationConfig.toOptimizationSettings()
            do {
                ResumeCheckpoint.remove(from: folder)
                try shared.start(job: job, folder: folder, files: remaining, settings: settings)
                shortcutJobLog.info("Resumed paused continued job \(activity.jobID, privacy: .public) — \(remaining.count) file(s) left")
            } catch {
                // Submission refused (e.g. still in the sim) — restore the
                // checkpoint so a later foreground (or BGProcessing) retries.
                ResumeCheckpoint(jobID: job.id, jobName: job.name, files: remaining).save(to: folder)
                shortcutJobLog.error("Resume submission refused for \(activity.jobID, privacy: .public): \(error, privacy: .public) — staying resumable; queued fallback covers it")
            }
        }
    }
}

/// On-disk resume manifest (Pano-Owl's `job.json` analogue). Written into the
/// staging folder when a continued task expires mid-encode so the job's
/// remaining files survive process death and a cold foreground can resume.
struct ResumeCheckpoint: Codable, Sendable {
    let jobID: UUID
    let jobName: String
    /// Filenames (within the staging folder) still needing encode, in order.
    let files: [String]

    static let filename = ".sami-resume.json"

    func save(to folder: URL) {
        let url = folder.appendingPathComponent(Self.filename)
        if let data = try? JSONEncoder().encode(self) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func load(from folder: URL) -> ResumeCheckpoint? {
        let url = folder.appendingPathComponent(filename)
        guard let data = try? Data(contentsOf: url),
              let checkpoint = try? JSONDecoder().decode(ResumeCheckpoint.self, from: data)
        else { return nil }
        return checkpoint
    }

    static func remove(from folder: URL) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(filename))
    }
}

// `Equatable` is declared on a `nonisolated extension` so the synthesized `==`
// stays nonisolated under this target's `SWIFT_DEFAULT_ACTOR_ISOLATION =
// MainActor`. Without it the conformance would be main-actor-isolated and the
// (nonisolated) test target couldn't compare two checkpoints — a Swift 6 error.
nonisolated extension ResumeCheckpoint: Equatable {}

#endif
