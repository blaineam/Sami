import Foundation

#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Syncs FolderWatcher instances with the user's current set of watched tasks.
///
/// Tasks with `FolderSourceOptions.watchForChanges` get a live watcher. When the watcher
/// fires (debounced) the manager invokes the supplied trigger callback, which the UI
/// layer uses to kick off a task run.
///
/// Responsibilities:
///   • Start/stop watchers when tasks are added/removed/edited.
///   • Restore security-scoped bookmark access for each watched folder at app launch.
///   • Avoid duplicate watchers when the same task is re-saved.
///
/// This manager does NOT itself run tasks — it's a pure observer. The UI layer owns the
/// execution machinery (TaskListView) and decides whether a triggered run is appropriate
/// right now (e.g. don't pile runs on top of one that's already in progress).
@MainActor
final class WatchedFoldersManager {
    typealias TaskTrigger = (UUID) -> Void

    private var watchers: [UUID: FolderWatcher] = [:]
    private var accessedURLs: [UUID: URL] = [:]
    private let triggerTask: TaskTrigger

    init(triggerTask: @escaping TaskTrigger) {
        self.triggerTask = triggerTask
    }

    /// Diff the current set of tasks against our live watchers and reconcile. Call this
    /// whenever task definitions change (create/edit/delete, or app launch).
    ///
    /// On iOS this is a no-op: the watcher relies on the app staying active to receive
    /// file-system events, which iOS's app suspension model doesn't allow. Pre-existing
    /// tasks with `watchForChanges=true` from a macOS sync are tolerated but ignored.
    func sync(with tasks: [TaskDefinition]) {
        #if !os(macOS)
        _ = tasks
        return
        #else
        let desired = Dictionary(uniqueKeysWithValues: tasks.compactMap { task -> (UUID, TaskDefinition)? in
            guard case .localFolder(_, let options) = task.sourceType,
                  options.watchForChanges,
                  task.isEnabled else {
                return nil
            }
            return (task.id, task)
        })

        // Stop watchers for tasks that are no longer watched.
        let toStop = Set(watchers.keys).subtracting(desired.keys)
        for id in toStop {
            stopWatcher(for: id)
        }

        // Start watchers for newly-watched tasks.
        for (id, task) in desired {
            if watchers[id] == nil {
                startWatcher(for: task)
            }
        }
        #endif
    }

    /// Stop all watchers and release security-scoped resources.
    func stopAll() {
        for id in Array(watchers.keys) {
            stopWatcher(for: id)
        }
    }

    // MARK: - Private

    private func startWatcher(for task: TaskDefinition) {
        guard case .localFolder(let bookmarkKeyData, let options) = task.sourceType,
              let keyData = bookmarkKeyData,
              let bookmarkKey = String(data: keyData, encoding: .utf8),
              let bookmarkData = FolderService.loadBookmarkFromKeychain(forKey: bookmarkKey) else {
            return
        }

        var isStale = false
        let url: URL
        do {
            #if os(macOS)
            url = try URL(
                resolvingBookmarkData: bookmarkData,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            #else
            url = try URL(
                resolvingBookmarkData: bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            #endif
        } catch {
            #if DEBUG
            print("⚠️ WatchedFolders: failed to resolve bookmark for task \(task.name): \(error)")
            #endif
            return
        }

        guard url.startAccessingSecurityScopedResource() else {
            #if DEBUG
            print("⚠️ WatchedFolders: failed to access security-scoped resource for \(url.path)")
            #endif
            return
        }

        accessedURLs[task.id] = url

        let taskID = task.id
        let trigger = triggerTask
        let watcher = FolderWatcher(
            rootURL: url,
            debounceInterval: options.watchDebounceInterval
        ) { _ in
            await MainActor.run {
                trigger(taskID)
            }
        }

        watchers[task.id] = watcher
        Task {
            await watcher.start()
        }

        #if DEBUG
        print("👁️ Watching folder for task '\(task.name)' at \(url.path)")
        #endif
    }

    private func stopWatcher(for id: UUID) {
        if let watcher = watchers[id] {
            Task {
                await watcher.stop()
            }
            watchers[id] = nil
        }
        if let url = accessedURLs[id] {
            url.stopAccessingSecurityScopedResource()
            accessedURLs[id] = nil
        }
    }

    deinit {
        // Note: synchronous teardown — don't block on watcher stop(). Security-scoped
        // access leaks here are OS-reclaimed on process exit, which is the common case.
        for url in accessedURLs.values {
            url.stopAccessingSecurityScopedResource()
        }
    }
}
