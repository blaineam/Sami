import Foundation
import os

/// Manages tasks queued from Shortcuts to be processed by the app
@MainActor
final class ShortcutTaskQueue {
    static let shared = ShortcutTaskQueue(defaults: SamiAppDefaults.store)

    private let queueKey = "com.sami.shortcutTaskQueue"

    struct QueuedTask: Codable {
        let taskId: UUID
        let taskName: String
        let queuedAt: Date
        let estimatedItemCount: Int
    }

    /// Maximum number of tasks that can be queued to prevent DoS via Shortcuts
    private let maxQueueSize = 50

    private let defaults: UserDefaults

    /// `defaults` exists so tests can use their own suite; `shared` uses
    /// `.standard`.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // MARK: - Queue Management

    func enqueueTask(taskId: UUID, taskName: String, estimatedItemCount: Int) {
        var queue = getQueue()

        // Prevent queue overflow from rapid Shortcut invocations
        guard queue.count < maxQueueSize else {
            #if DEBUG
            print("⚠️ ShortcutTaskQueue: Queue full (\(maxQueueSize) tasks), rejecting new task")
            #endif
            return
        }

        // Prevent duplicate task IDs
        guard !queue.contains(where: { $0.taskId == taskId }) else {
            #if DEBUG
            print("⚠️ ShortcutTaskQueue: Task \(taskId) already queued, skipping")
            #endif
            return
        }

        let queuedTask = QueuedTask(
            taskId: taskId,
            taskName: taskName,
            queuedAt: Date(),
            estimatedItemCount: estimatedItemCount
        )

        queue.append(queuedTask)
        saveQueue(queue)

        #if DEBUG
        print("📋 Queued task '\(taskName)' from Shortcut (\(estimatedItemCount) items)")
        #endif

        // Post notification so app can pick it up
        NotificationCenter.default.post(name: .shortcutTaskQueued, object: queuedTask)
    }

    func dequeueNextTask() -> QueuedTask? {
        var queue = getQueue()
        guard !queue.isEmpty else { return nil }

        let task = queue.removeFirst()
        saveQueue(queue)
        return task
    }

    func getQueue() -> [QueuedTask] {
        guard let data = defaults.data(forKey: queueKey),
              let queue = try? JSONDecoder().decode([QueuedTask].self, from: data) else {
            return []
        }
        return queue
    }

    func clearQueue() {
        defaults.removeObject(forKey: queueKey)
    }

    func hasQueuedTasks() -> Bool {
        !getQueue().isEmpty
    }

    // MARK: - Private

    private func saveQueue(_ queue: [QueuedTask]) {
        if let data = try? JSONEncoder().encode(queue) {
            defaults.set(data, forKey: queueKey)
        }
    }
}

// MARK: - Notification

extension Notification.Name {
    static let shortcutTaskQueued = Notification.Name("ShortcutTaskQueued")
}

// MARK: - One-off Shortcuts job (Optimize Media safety valve)

/// Builds and enqueues a one-off folder job for media that the Optimize
/// Media intent predicts would outlive Shortcuts' foreground time budget
/// (see `SamiIntentServices.longConversionThreshold`). The files are staged
/// into the app's own container — no user-granted security scope needed —
/// and the job runs through the normal queued-task path the next time the
/// app is active (or via background processing on iOS).
@MainActor
enum OneOffShortcutJobFactory {
    static let stagingDirectoryName = "ShortcutsOneOffJobs"
    static let bookmarkKeyPrefix = "com.sami.oneOffShortcutJob."

    /// Root of all staged one-off jobs (Application Support, hidden from
    /// the user — outputs are *delivered* out of here on completion).
    static func stagingRoot() -> URL? {
        guard let root = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else { return nil }
        return root.appendingPathComponent(stagingDirectoryName, isDirectory: true)
    }

    /// The staging folder for one job (may or may not still exist).
    static func stagingFolder(for jobID: UUID) -> URL? {
        stagingRoot()?.appendingPathComponent(jobID.uuidString, isDirectory: true)
    }

    /// Seam for the queued-fallback notification (QA round 2, bug 1): when
    /// a continued-processing submission is refused, the user must hear
    /// about the fallback. Tests record; production posts a notification.
    @MainActor static var postFallbackNotification: (_ jobName: String, _ reason: String) -> Void = { jobName, reason in
        Task { await NotificationService.shared.notifyQueuedFallback(jobName: jobName, reason: reason) }
    }

    /// Build-34 path: stage + register the job, then queue it for the next
    /// time the app is active (plus a BGProcessing request on iOS). When
    /// the queueing is a *fallback* from a failed continued-processing
    /// submission, `fallbackReason` is recorded on the activity board so
    /// the failure is never silent (QA round 2, bug 1).
    static func makeAndEnqueue(
        files: [(data: Data, filename: String, sourceURL: URL?)],
        settings: OptimizationSettings,
        fallbackReason: String? = nil
    ) throws -> TaskDefinition {
        let staged = try makeStagedJob(files: files, settings: settings)

        let detail: String
        if let fallbackReason {
            detail = "Background start failed (\(fallbackReason)) — runs in Sami instead"
            shortcutJobLog.error("Queued-job FALLBACK for \(staged.job.id, privacy: .public): \(fallbackReason, privacy: .public)")
            postFallbackNotification(staged.job.name, fallbackReason)
        } else {
            detail = "Runs the next time Sami opens"
            shortcutJobLog.info("Staged queued one-off job \(staged.job.id, privacy: .public) (\(staged.filenames.count) files)")
        }
        ShortcutJobActivityBoard.shared.update(
            jobID: staged.job.id,
            name: staged.job.name,
            state: .queued,
            fileCount: staged.filenames.count,
            detail: detail
        )
        ShortcutTaskQueue.shared.enqueueTask(
            taskId: staged.job.id,
            taskName: staged.job.name,
            estimatedItemCount: staged.filenames.count
        )
        #if os(iOS)
        BackgroundRunner.requestRun(requiresExternalPower: false)
        #endif
        return staged.job
    }

    /// Stages the files into the app container, wraps them in a one-off
    /// folder job, and registers it on the job store (so List Jobs / Get Job
    /// Status / the in-app job list all see it) — but does NOT queue it.
    /// The continued-processing path runs the staged job itself; the queued
    /// path layers ShortcutTaskQueue on top (see `makeAndEnqueue`).
    static func makeStagedJob(
        files: [(data: Data, filename: String, sourceURL: URL?)],
        settings: OptimizationSettings
    ) throws -> (job: TaskDefinition, folder: URL, filenames: [String]) {
        var job = TaskDefinition(name: jobName(), sourceType: .photosLibrary)

        // Stage the input bytes in Application Support, keyed by the job id.
        guard let folder = stagingFolder(for: job.id) else {
            throw CocoaError(.fileNoSuchFile)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var stagedNames: [String] = []
        var manifestEntries: [StagedJobManifest.Entry] = []
        for file in files {
            let name = (file.filename as NSString).lastPathComponent
            let staged = name.isEmpty ? "Media" : name
            try file.data.write(to: folder.appendingPathComponent(staged))
            stagedNames.append(staged)
            manifestEntries.append(StagedJobManifest.Entry(
                filename: staged,
                destination: OutputDestinationPolicy.destination(filename: staged, sourceURL: file.sourceURL)
            ))
        }
        // Provenance manifest: read back at delivery time so outputs go
        // somewhere user-visible (Photos or Documents/Optimized) instead
        // of dying in this hidden staging folder.
        StagedJobManifest(entries: manifestEntries).save(to: folder)

        // Folder tasks store a Keychain bookmark *key* in the source type.
        let bookmarkKey = bookmarkKeyPrefix + job.id.uuidString
        try FolderService.saveBookmark(for: folder, key: bookmarkKey)
        job.sourceType = .localFolder(bookmark: Data(bookmarkKey.utf8))

        job.description = "One-off job created by the Optimize Media shortcut (long video conversion)."
        job.requirePreviewBeforeOptimization = false
        job.optimizationConfig = .from(settings)

        // The staged copies were written milliseconds ago — every filter
        // must pass them, so the job's filter is fully permissive.
        var filter = MediaTypeFilter()
        filter.includeHEIF = true
        filter.minFileSize = 0
        filter.olderThan = .immediately
        filter.favoriteFilter = .all
        filter.albumMembershipFilter = .all
        filter.excludeLivePhotos = false
        filter.includeScreenshots = true
        job.mediaTypeFilter = filter

        let store = SamiIntentServices.jobStore
        store.saveAll(store.loadAll() + [job])
        SamiIndexer.reindex()

        return (job, folder, stagedNames)
    }

    /// Rolls back a staged job that never started (e.g. the continued-
    /// processing submission was rejected and the caller re-stages via the
    /// queued path): removes the store entry, bookmark, and staged bytes.
    static func discardStagedJob(_ job: TaskDefinition, folder: URL) {
        let store = SamiIntentServices.jobStore
        store.saveAll(store.loadAll().filter { $0.id != job.id })
        SamiIndexer.reindex()
        FolderService.deleteBookmark(for: bookmarkKeyPrefix + job.id.uuidString)
        try? FileManager.default.removeItem(at: folder)
        ShortcutJobActivityBoard.shared.remove(jobID: job.id)
    }

    private static func jobName() -> String {
        "Shortcuts Optimize \(Date.now.formatted(date: .abbreviated, time: .shortened))"
    }
}
