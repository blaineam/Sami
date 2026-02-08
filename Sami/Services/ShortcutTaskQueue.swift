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

    private init() {}

    // MARK: - Queue Management

    func enqueueTask(taskId: UUID, taskName: String, estimatedItemCount: Int) {
        var queue = getQueue()

        let queuedTask = QueuedTask(
            taskId: taskId,
            taskName: taskName,
            queuedAt: Date(),
            estimatedItemCount: estimatedItemCount
        )

        queue.append(queuedTask)
        saveQueue(queue)

        print("📋 Queued task '\(taskName)' from Shortcut (\(estimatedItemCount) items)")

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
