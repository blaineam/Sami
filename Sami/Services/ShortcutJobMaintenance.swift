//
//  ShortcutJobMaintenance.swift
//  Sami
//
//  Housekeeping for one-off shortcut jobs (QA round 2, bug 2: "intent
//  jobs stay listed forever" + bug 3c: "no orphaned outputs in tmp or
//  Application Support").
//
//  - `ShortcutJobPruner` (pure): decides which finished one-off jobs to
//    remove from the job list. Completed jobs disappear on the next app
//    foreground once the user has had an hour to see the result (the
//    completion notification + the "Saved to …" row); failed jobs stick
//    around for a day so the failure reason stays visible.
//  - `StagedJobJanitor`: launch/foreground sweep for stranded bytes —
//    staging folders whose job no longer exists, and `SamiIntent-*` /
//    `SamiIntentProbe-*` temp directories left behind by a killed intent.
//

import Foundation

// MARK: - Pruning finished one-off jobs

extension TaskDefinition {
    /// True for the throwaway jobs the Optimize Media intent stages for
    /// long conversions (never for user-created tasks).
    @MainActor
    var isOneOffShortcutJob: Bool {
        guard case .localFolder(let keyData, _) = sourceType,
              let keyData,
              let key = String(data: keyData, encoding: .utf8) else { return false }
        return key.hasPrefix(OneOffShortcutJobFactory.bookmarkKeyPrefix)
    }
}

@MainActor
enum ShortcutJobPruner {
    /// Completed one-off jobs are removed on the next foreground after
    /// this much time — long enough to see the result, short enough that
    /// dead rows never accumulate.
    static let completedRetention: TimeInterval = 60 * 60
    /// Failed jobs keep their reason visible for a day.
    static let failedRetention: TimeInterval = 24 * 60 * 60

    /// Pure decision: which one-off shortcut jobs are finished and old
    /// enough to remove. Never touches user-created tasks, queued jobs,
    /// or anything currently running.
    static func jobIDsToPrune(
        jobs: [TaskDefinition],
        activities: [UUID: ShortcutJobActivity],
        queuedIDs: Set<UUID>,
        runningID: UUID? = nil,
        now: Date = Date()
    ) -> [UUID] {
        jobs.compactMap { job in
            guard job.isOneOffShortcutJob,
                  !queuedIDs.contains(job.id),
                  job.id != runningID else { return nil }

            if let activity = activities[job.id] {
                switch activity.state {
                case .completed where now.timeIntervalSince(activity.updatedAt) >= completedRetention:
                    return job.id
                case .failed where now.timeIntervalSince(activity.updatedAt) >= failedRetention:
                    return job.id
                default:
                    return nil
                }
            }

            // No activity record (board bounded out / cleared): once the
            // job has a finished run older than the failed retention it's
            // certainly dead.
            if let lastRun = job.lastRunDate,
               now.timeIntervalSince(lastRun) >= failedRetention {
                return job.id
            }
            return nil
        }
    }
}

// MARK: - Stranded-bytes janitor

enum StagedJobJanitor {
    /// Temp directories an interrupted Optimize Media intent can strand.
    static let tempDirectoryPrefixes = ["SamiIntent-", "SamiIntentProbe-"]
    /// Grace period so the sweep never races a live intent's temp dir.
    static let tempGracePeriod: TimeInterval = 60 * 60

    /// Staging folders under `root` whose UUID isn't a known job (pure,
    /// injectable root for tests).
    static func orphanedStagingFolders(
        root: URL,
        knownJobIDs: Set<UUID>,
        fileManager: FileManager = .default
    ) -> [URL] {
        let contents = (try? fileManager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey]
        )) ?? []
        return contents.filter { url in
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                return false
            }
            guard let id = UUID(uuidString: url.lastPathComponent) else { return true }
            return !knownJobIDs.contains(id)
        }
    }

    /// Stranded intent temp dirs older than the grace period (pure,
    /// injectable root + clock for tests).
    static func strandedTempDirectories(
        root: URL,
        now: Date = Date(),
        fileManager: FileManager = .default
    ) -> [URL] {
        let contents = (try? fileManager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        return contents.filter { url in
            let name = url.lastPathComponent
            guard tempDirectoryPrefixes.contains(where: { name.hasPrefix($0) }) else { return false }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? .distantPast
            return now.timeIntervalSince(modified) >= tempGracePeriod
        }
    }

    /// Production sweep: remove orphaned staging folders and stale intent
    /// temp dirs. Best-effort; never throws into the caller.
    @MainActor
    static func sweep(knownJobIDs: Set<UUID>) {
        let fileManager = FileManager.default
        if let stagingRoot = OneOffShortcutJobFactory.stagingRoot() {
            for orphan in orphanedStagingFolders(root: stagingRoot, knownJobIDs: knownJobIDs) {
                try? fileManager.removeItem(at: orphan)
            }
        }
        for stranded in strandedTempDirectories(root: fileManager.temporaryDirectory) {
            try? fileManager.removeItem(at: stranded)
        }
    }
}
