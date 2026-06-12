import Foundation

/// Manages tasks queued from Shortcuts to be processed by the app
@MainActor
final class ShortcutTaskQueue {
    static let shared = ShortcutTaskQueue()

    private let queueKey = "com.sami.shortcutTaskQueue"

    struct QueuedTask: Codable {
        let taskId: UUID
        let taskName: String
        let queuedAt: Date
        let estimatedItemCount: Int
    }

    /// Maximum number of tasks that can be queued to prevent DoS via Shortcuts
    private let maxQueueSize = 50

    private init() {}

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
        guard let data = UserDefaults.standard.data(forKey: queueKey),
              let queue = try? JSONDecoder().decode([QueuedTask].self, from: data) else {
            return []
        }
        return queue
    }

    func clearQueue() {
        UserDefaults.standard.removeObject(forKey: queueKey)
    }

    func hasQueuedTasks() -> Bool {
        !getQueue().isEmpty
    }

    // MARK: - Private

    private func saveQueue(_ queue: [QueuedTask]) {
        if let data = try? JSONEncoder().encode(queue) {
            UserDefaults.standard.set(data, forKey: queueKey)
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

    static func makeAndEnqueue(
        files: [(data: Data, filename: String)],
        settings: OptimizationSettings
    ) throws -> TaskDefinition {
        var job = TaskDefinition(name: jobName(), sourceType: .photosLibrary)

        // Stage the input bytes in Application Support, keyed by the job id.
        let root = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let folder = root
            .appendingPathComponent(stagingDirectoryName, isDirectory: true)
            .appendingPathComponent(job.id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in files {
            let name = (file.filename as NSString).lastPathComponent
            try file.data.write(to: folder.appendingPathComponent(name.isEmpty ? "Media" : name))
        }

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

        ShortcutTaskQueue.shared.enqueueTask(
            taskId: job.id,
            taskName: job.name,
            estimatedItemCount: files.count
        )
        #if os(iOS)
        BackgroundTaskService.scheduleBackgroundOptimization(requiresExternalPower: false)
        #endif
        return job
    }

    private static func jobName() -> String {
        "Shortcuts Optimize \(Date.now.formatted(date: .abbreviated, time: .shortened))"
    }
}
