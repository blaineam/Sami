import Foundation
import SwiftData
import Photos
import os

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Runs tasks: the ones started from the task list, the ones the schedule
/// starts, and the ones a background launch starts on an iPhone.
///
/// It used to live inside the task list view, which meant a run needed a
/// window. A scheduled run on a Mac with only the menu bar item open, or a
/// background run on an iPhone, has none.
@MainActor
final class TaskExecutor {
    /// Who started a run. It decides what the run may do without asking.
    enum Origin: Equatable {
        /// Someone pressed Run. The summary is shown at the end.
        case user
        /// The schedule, with Sami running. No summary sheet; a notification.
        case automation
        /// An iPhone background launch: no GPU and no video encoding, and no
        /// prompts, because nobody is there to answer them.
        case background
    }

    let appState: AppState
    let modelContainer: ModelContainer

    init(appState: AppState, modelContainer: ModelContainer) {
        self.appState = appState
        self.modelContainer = modelContainer
    }

    /// A fixed read of the environment for tests, in place of the live
    /// `RunConditions` monitors. Always nil in the app.
    var conditionsOverride: RunConditions.Snapshot?

    /// True while a unit-test process is hosted in this app.
    var isHostingUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.environment["XCTestSessionIdentifier"] != nil
    }

    // MARK: - Starting runs

    /// Starts a run and returns at once.
    func run(_ task: TaskDefinition, preSelection: TaskPreviewSelection? = nil, origin: Origin = .user) {
        appState.setActiveTask(task)
        let priority = appState.settings.resourceUsageLevel.taskPriority
        #if os(macOS)
        // POSIX nice value for "Low" resource mode. Nicing up (positive) doesn't
        // require root; restored by the task itself when it finishes so other
        // apps don't get stuck behind Sami's niced process priority.
        let nice = appState.settings.resourceUsageLevel.niceValue
        if nice != 0 {
            setpriority(PRIO_PROCESS, 0, nice)
        }
        #endif
        Task(priority: priority) {
            await startTaskExecution(task, preSelection: preSelection, origin: origin)
            #if os(macOS)
            if nice != 0 { setpriority(PRIO_PROCESS, 0, 0) }
            #endif
        }
    }

    /// Runs to the end, for a caller that has to know when it is done — the
    /// background task, which must report completion to the system.
    func runToCompletion(
        _ task: TaskDefinition, preSelection: TaskPreviewSelection? = nil, origin: Origin
    ) async {
        appState.setActiveTask(task)
        await startTaskExecution(task, preSelection: preSelection, origin: origin)
    }

    /// Run the next watched-folder or scheduled trigger, if nothing is running.
    ///
    /// Called by the task list when it is on screen and by the scheduler when
    /// it is not, so a trigger never waits for a window to be opened.
    func drainTriggers() {
        guard !appState.isOptimizing, appState.runningTaskId == nil else { return }
        guard let taskID = appState.dequeueWatchedTaskTrigger() else { return }
        guard let task = appState.taskDefinitions.first(where: { $0.id == taskID }) else { return }
        // Skip the preview for triggered runs: the user asked for them to run
        // by themselves when they turned on watching or a schedule.
        run(task, origin: .automation)
    }

    // MARK: - Run conditions

    /// The global run conditions, and for a run nobody started by hand, the
    /// task's own automation rules too.
    private func evaluateConditions(for task: TaskDefinition, origin: Origin) -> RunConditions.Decision {
        let conditions = RunConditions.shared
        let snapshot = conditionsOverride ?? conditions.snapshot
        let decision = RunConditions.evaluate(snapshot: snapshot, task: task, settings: appState.settings)
        guard case .allowed = decision, origin != .user, let rules = task.automationRules else {
            return decision
        }
        if rules.runWhenCharging && !snapshot.isOnExternalPower {
            return .blocked(reason: String(localized: "Waiting for power"))
        }
        let expensive = conditionsOverride?.isNetworkExpensive ?? conditions.isOnExpensiveNetworkNow
        if rules.runOnWiFi && expensive {
            return .blocked(reason: String(localized: "Waiting for Wi-Fi"))
        }
        return .allowed
    }

    // MARK: - Running

    private func startTaskExecution(
        _ task: TaskDefinition, preSelection: TaskPreviewSelection?, origin: Origin
    ) async {
        // A run cancelled a moment ago may still be finishing its item. Its
        // generation is no longer current, so it neither paints this run's
        // card nor goes on to the next item; see `AppState.runGeneration`.
        let generation = appState.beginRun()
        await RunScope.$generation.withValue(generation) {
            await executeTask(task, preSelection: preSelection, origin: origin)
        }
    }

    private func executeTask(
        _ task: TaskDefinition, preSelection: TaskPreviewSelection?, origin: Origin
    ) async {
        // Startup run-condition gate. We check before we spin up services or
        // touch the store so a blocked task can be set to paused cheaply.
        if case .blocked(let reason) = evaluateConditions(for: task, origin: origin) {
            await pauseForCondition(task: task, reason: reason, startingFresh: true)
            return
        }

        // Free tier. Runs nobody started by hand (schedule, watched folder, background launch) are a Miller Suite
        // feature: stop here if the entitlement lapsed after they were set up. A run someone started goes ahead,
        // and counts its items one by one against the free monthly allowance (see `admitItem`).
        let entitled = await SamiSuite.shared.isEntitled()
        if origin != .user, !entitled, !task.isOneOffShortcutJob {
            appState.setTaskStatus(.idle, for: task.id)
            return
        }
        appState.itemLimitSkipped[task.id] = nil

        let photosService = PhotosService()
        let store = OptimizedAssetStore(modelContainer: modelContainer)

        await MainActor.run {
            appState.setTaskStatus(.scanning(found: 0), for: task.id)
            appState.isOptimizing = true  // Enable cancellation during scanning
            appState.runningTaskId = task.id
        }

        do {
            // Check if this is a folder-based task or Photos Library task
            if case .localFolder(let bookmark, let options) = task.sourceType {
                // Folder-based task execution
                let preSelectedFiles: [FileAsset]?
                if case .files(let files) = preSelection { preSelectedFiles = files } else { preSelectedFiles = nil }
                try await executeFolderTask(
                    task,
                    bookmark: bookmark,
                    options: options,
                    store: store,
                    preSelectedFiles: preSelectedFiles,
                    origin: origin
                )
            } else {
                // Photos Library task execution
                let preSelectedPhotos: [MediaAsset]?
                if case .photos(let assets) = preSelection { preSelectedPhotos = assets } else { preSelectedPhotos = nil }
                try await executePhotosLibraryTask(
                    task,
                    photosService: photosService,
                    store: store,
                    preSelectedAssets: preSelectedPhotos,
                    origin: origin
                )
            }

            // One-off shortcut job (queued Optimize Media fallback): the run
            // optimized the staged copies in place, in a hidden Application
            // Support folder. Deliver the outputs somewhere user-visible —
            // Photos for Photos-sourced media, Documents/Optimized for the
            // rest (QA round 2, bug 3) — and record where they went.
            if task.isOneOffShortcutJob,
               case .completed(let summary) = appState.taskStatus(for: task.id),
               let folder = OneOffShortcutJobFactory.stagingFolder(for: task.id) {
                let report = await OutputDeliveryService().deliverOutputs(
                    from: folder,
                    manifest: StagedJobManifest.load(from: folder)
                )
                shortcutJobLog.info("Queued-path job \(task.id, privacy: .public) delivered: \(report.locationSummary, privacy: .public)")
                ShortcutJobActivityBoard.shared.update(
                    jobID: task.id, name: task.name, state: .completed,
                    progressFraction: 1, fileCount: summary.totalAssets,
                    detail: summary.formattedSavings + " saved — " + report.locationSummary,
                    deliveredToPhotos: report.photosCount,
                    deliveredToFiles: report.filesCount
                )
                await NotificationService.shared.notifyCompleted(
                    jobName: task.name,
                    fileCount: summary.totalAssets,
                    primaryFilename: nil,
                    destination: report.locationSummary
                )
            }

            // Send success notification if enabled
            if task.notifyOnSuccess {
                if case .completed(let summary) = appState.taskStatus(for: task.id) {
                    await NotificationService.shared.notifyTaskCompleted(
                        taskName: task.name,
                        itemsOptimized: summary.successfulOptimizations,
                        spaceSaved: summary.totalSavings
                    )
                }
            }

        } catch {
            await MainActor.run {
                appState.setTaskStatus(.failed(error: error.localizedDescription), for: task.id)
                if appState.isCurrentRun { appState.isOptimizing = false }
            }

            // One-off shortcut job: record the failure on the activity board
            // so the row moves to Shortcut History with its reason visible.
            if task.isOneOffShortcutJob {
                ShortcutJobActivityBoard.shared.update(
                    jobID: task.id, name: task.name, state: .failed,
                    detail: error.localizedDescription
                )
            }

            // Send failure notification if enabled
            if task.notifyOnFailure {
                await NotificationService.shared.notifyTaskFailed(
                    taskName: task.name,
                    error: error.localizedDescription
                )
            }
        }
    }

    // MARK: - Photos Library Task Execution

    private func executePhotosLibraryTask(
        _ task: TaskDefinition,
        photosService: PhotosService,
        store: OptimizedAssetStore,
        preSelectedAssets: [MediaAsset]? = nil,
        origin: Origin
    ) async throws {
        let settings = task.photosScanSettings
        let config = task.optimizationConfig

        // Check for cancellation before starting scan
        guard appState.isRunActive else {
            appState.setTaskStatus(.idle, for: task.id)
            return
        }

        // The backup comes first. A destination that can't be resolved or
        // reached stops the run before anything is scanned or changed.
        let backupContext = try resolveTaskBackup(task: task)
        defer {
            if let context = backupContext, context.needsRelease {
                context.folderURL.stopAccessingSecurityScopedResource()
            }
        }
        let archive = backupContext.map { PhotoArchive(root: $0.folderURL) }
        try archive?.checkReachable()

        // Honor the exact set of assets chosen in preview — do not re-scan, which would
        // silently pull in newly-matching media the user never saw or approved.
        let filteredAssets: [MediaAsset]
        if let preSelectedAssets {
            filteredAssets = preSelectedAssets
        } else {
            let optimizedIdentifiers = try await store.getOptimizedIdentifiers()
            let assets = try await photosService.fetchOptimizableAssetsWithProgress(
                settings: settings,
                optimizedIdentifiers: optimizedIdentifiers,
                includeLivePhotos: config.livePhotoHandling != .skip,
                needsAlbumMembership: task.scanNeedsAlbumMembership,
                progressCallback: { [appState] found, _ in
                    Task { @MainActor in
                        if appState.isRunActive {
                            appState.setTaskStatus(.scanning(found: found), for: task.id)
                        }
                    }
                }
            )

            guard appState.isRunActive else {
                appState.setTaskStatus(.idle, for: task.id)
                return
            }

            filteredAssets = assets.filter { task.mediaTypeFilter.matches($0) }
        }

        if filteredAssets.isEmpty {
            appState.setTaskStatus(.completed(summary: .empty), for: task.id)
            AutomationScheduler.noteChecked(task.id)
            return
        }

        let totalBytes = filteredAssets.reduce(Int64(0)) { $0 + $1.fileSize }
        appState.startOptimization(
            taskId: task.id,
            totalItems: filteredAssets.count,
            totalBytes: totalBytes
        )

        let pipeline = PhotoLibraryPipeline(
            settings: settings,
            livePhotoHandling: config.livePhotoHandling,
            archive: archive,
            photosService: photosService,
            // No GPU for a background run on an iPhone; see Origin.background.
            imageOptimizer: ImageOptimizer(softwareRendering: origin == .background),
            videoOptimizer: VideoOptimizer(),
            store: store,
            allowsVideoEncoding: origin != .background
        )

        var verifiedOriginals: [String] = []
        var deferredCount = 0
        var reachedCount = 0
        var stoppingError: Error?

        for asset in filteredAssets {
            // Pause takes effect here, between items, once the one in
            // flight has finished. A cancel while paused ends the wait.
            await appState.waitWhilePaused()
            guard appState.isRunActive else { break }

            if case .blocked(let reason) = evaluateConditions(for: task, origin: origin) {
                await pauseForCondition(task: task, reason: reason)
                break
            }
            // The commit point for the free monthly allowance: this item's job is about to start. A queued
            // one-off shortcut job was counted when the intent accepted its files.
            if !task.isOneOffShortcutJob, !SamiSuite.shared.admitItem(SamiItemID.photo(asset.id)) {
                appState.skipRunItemForLimit(task: task.id, bytes: asset.fileSize)
                continue
            }
            reachedCount += 1

            appState.updateCurrentItemProgress(
                assetId: asset.id, fileName: asset.fileName, phase: .loading, progress: 0)

            do {
                let outcome = try await pipeline.process(asset) { [appState] phase, fraction in
                    appState.updateCurrentItemProgress(
                        assetId: asset.id, fileName: asset.fileName,
                        phase: phase, progress: fraction)
                }
                appState.addCompletedResult(outcome.result, for: task.id)
                appState.completeCurrentItem(bytesProcessed: asset.fileSize, success: outcome.result.success)
                if outcome.backupVerified, let original = outcome.queuedOriginal {
                    verifiedOriginals.append(original)
                }
                if outcome.result.success && outcome.result.bytesSaved > 0 {
                    AppStoreRatingManager.shared.incrementSignificantActionCount()
                }
            } catch PhotoLibraryPipeline.PipelineError.deferredToForeground {
                // Not a failure: it waits for a run with Sami open.
                deferredCount += 1
                appState.completeCurrentItem(bytesProcessed: asset.fileSize, success: true)
            } catch {
                let failed = OptimizationResult.failure(
                    assetIdentifier: asset.id,
                    fileName: asset.fileName,
                    resourceType: asset.resourceType,
                    originalSize: asset.fileSize,
                    error: error.localizedDescription
                )
                appState.addCompletedResult(failed, for: task.id)
                appState.completeCurrentItem(bytesProcessed: asset.fileSize, success: false)

                // A destination that went away mid-run fails every item after
                // it the same way. Stop, with the rest untouched.
                if let archiveError = error as? ArchiveError, archiveError.stopsTheRun {
                    stoppingError = error
                    break
                }
            }
        }

        appState.finishOptimization()
        if origin == .user {
            appState.completionToPresent = task.id
            PlansOffer.runFinished(appState.taskCompletedResults[task.id] ?? [])
        }
        PlansOffer.askForReviewIfAppropriate()
        await persistRunRecord(task: task, store: store)
        AutomationScheduler.noteChecked(task.id)

        if deferredCount > 0 {
            photosLog.info("\(deferredCount, privacy: .public) item(s) left for a foreground run")
        }
        // Videos and Live Photos a background run had to leave make the task
        // due the next time Sami is open, rather than at its next interval.
        if origin == .background {
            AutomationScheduler.setForegroundWork(deferredCount > 0, for: task.id)
        } else if stoppingError == nil && reachedCount + (appState.itemLimitSkipped[task.id] ?? 0) == filteredAssets.count {
            AutomationScheduler.setForegroundWork(false, for: task.id)
        }

        if config.deleteVerifiedOriginals && !verifiedOriginals.isEmpty {
            await deleteOrAnnounceOriginals(verifiedOriginals, origin: origin)
        }

        if let stoppingError { throw stoppingError }
    }

    // MARK: - Deleting verified originals

    /// Nothing in iCloud gets smaller until the originals are deleted, and the
    /// system asks before any app deletes a photo — that prompt cannot be
    /// skipped. When someone is there to answer it, it is asked once for the
    /// whole run. When not, they are told the originals are ready.
    private func deleteOrAnnounceOriginals(_ identifiers: [String], origin: Origin) async {
        if origin != .background && Self.isAppActive {
            await deleteVerifiedOriginals(identifiers)
        } else {
            let assets = PhotosService.assets(withIdentifiers: identifiers)
            let bytes = assets.reduce(Int64(0)) { total, asset in
                total + PHAssetResource.assetResources(for: asset)
                    .reduce(Int64(0)) { $0 + PhotoArchive.size(of: $1) }
            }
            await NotificationService.shared.notifyOriginalsReadyToDelete(
                count: assets.count, bytes: bytes)
        }
    }

    /// Deletes originals whose backup was verified, in one change — one
    /// system prompt. Declining it leaves them in the Deletion Queue.
    ///
    /// - Returns: how many were deleted.
    @discardableResult
    func deleteVerifiedOriginals(_ identifiers: [String]) async -> Int {
        let store = OptimizedAssetStore(modelContainer: modelContainer)
        let verified = (try? await store.verifiedBackupIdentifiers()) ?? []
        // Only what this device's records say was backed up and checked.
        let assets = PhotosService.assets(withIdentifiers: identifiers.filter { verified.contains($0) })
        guard !assets.isEmpty else { return 0 }
        do {
            try await PhotosService().permanentlyDeleteAssets(assets)
            return assets.count
        } catch {
            photosLog.info("Originals kept: \(error.localizedDescription, privacy: .public)")
            return 0
        }
    }

    private static var isAppActive: Bool {
        #if os(iOS)
        return UIApplication.shared.applicationState == .active
        #else
        return NSApplication.shared.isActive
        #endif
    }

    // MARK: - Folder Task Execution

    private func executeFolderTask(
        _ task: TaskDefinition,
        bookmark: Data?,
        options: FolderSourceOptions,
        store: OptimizedAssetStore,
        preSelectedFiles: [FileAsset]? = nil,
        origin: Origin
    ) async throws {
        // Get bookmark key from task
        guard let bookmarkKeyData = bookmark,
              let bookmarkKey = String(data: bookmarkKeyData, encoding: .utf8) else {
            throw NSError(domain: "Sami", code: -1, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "No folder selected for this task")
            ])
        }

        #if DEBUG
        print("🔍 Restoring folder bookmark with key: \(bookmarkKey)")
        #endif

        // Load bookmark data from Keychain first, fallback to UserDefaults for migration
        let bookmarkData: Data
        if let keychainData = FolderService.loadBookmarkFromKeychain(forKey: bookmarkKey) {
            bookmarkData = keychainData
        } else if let legacyData = UserDefaults.standard.data(forKey: bookmarkKey) {
            // Migrate from UserDefaults to Keychain
            bookmarkData = legacyData
            try? FolderService.saveBookmarkToKeychain(legacyData, forKey: bookmarkKey)
            UserDefaults.standard.removeObject(forKey: bookmarkKey)
        } else {
            throw NSError(domain: "Sami", code: -1, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "Folder bookmark not found. Please re-select the folder in task settings.")
            ])
        }

        #if DEBUG
        print("📦 Found bookmark data: \(bookmarkData.count) bytes")
        #endif

        // Restore URL from bookmark data
        var isStale = false
        #if os(macOS)
        let url = try URL(
            resolvingBookmarkData: bookmarkData,
            options: .withSecurityScope,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
        #else
        let url = try URL(
            resolvingBookmarkData: bookmarkData,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
        #endif

        #if DEBUG
        print("✅ Restored folder URL: \(url.path)")
        print("   Stale: \(isStale)")
        #endif

        // If bookmark is stale, recreate it in Keychain
        if isStale {
            #if DEBUG
            print("⚠️ Bookmark is stale, recreating...")
            #endif
            #if os(macOS)
            let newBookmarkData = try url.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            try? FolderService.saveBookmarkToKeychain(newBookmarkData, forKey: bookmarkKey)
            #if DEBUG
            print("✅ Bookmark recreated and saved to Keychain")
            #endif
            #endif
        }

        // Start accessing the security-scoped resource
        // CRITICAL: Must call this before any file operations on the folder
        guard url.startAccessingSecurityScopedResource() else {
            throw NSError(domain: "Sami", code: -1, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "Failed to access folder. Please grant permission and try again.")
            ])
        }
        #if DEBUG
        print("🔓 Started accessing security-scoped resource")
        #endif

        // Ensure we stop accessing when done
        defer {
            url.stopAccessingSecurityScopedResource()
            #if DEBUG
            print("🔒 Stopped accessing security-scoped resource")
            #endif
        }

        let folderService = FolderService()
        let settings = task.folderScanSettings

        // Backup is per-task: we no longer auto-enable it just because a global backup
        // folder is configured. Forcing it on caused the "file too large for backup"
        // failure to take out optimizations on tasks that never asked for backup.
        // If you want backup for a folder task, tick the box in the task editor.

        // Check for cancellation before starting scan
        guard appState.isRunActive else {
            await MainActor.run {
                appState.setTaskStatus(.idle, for: task.id)
            }
            return
        }

        // Determine the file set. When the user chose items in the preview, honor that exact set.
        // Re-scanning would silently pull in newly-matching files the user never approved.
        let filteredFiles: [FileAsset]
        if let preSelectedFiles {
            filteredFiles = preSelectedFiles
        } else {
            let optimizedIdentifiers = try await store.getOptimizedIdentifiers()
            let optimizedPaths = Set(optimizedIdentifiers.compactMap { $0 })

            let fileAssets = try await folderService.scanFolder(
                at: url,
                settings: settings,
                optimizedPaths: optimizedPaths
            )

            #if DEBUG
            print("📊 Folder scan results:")
            print("   Total files found: \(fileAssets.count)")
            print("   Filter settings:")
            print("     - Older than: \(task.mediaTypeFilter.olderThan.rawValue)")
            print("     - Min size: \(ByteCountFormatter.string(fromByteCount: task.mediaTypeFilter.minFileSize, countStyle: .file))")
            #endif

            // Filter by age and size (folder-specific filters)
            let isImmediate = task.mediaTypeFilter.olderThan.isImmediate
            let cutoffDate = task.mediaTypeFilter.olderThan.date
            let minSize = task.mediaTypeFilter.minFileSize

            var ageFiltered = 0
            var sizeFiltered = 0
            filteredFiles = fileAssets.filter { file in
                if !isImmediate, let creationDate = file.creationDate, creationDate > cutoffDate {
                    ageFiltered += 1
                    return false
                }
                if file.fileSize < minSize {
                    sizeFiltered += 1
                    return false
                }
                return true
            }

            #if DEBUG
            print("   Files after filtering: \(filteredFiles.count)")
            if ageFiltered > 0 { print("     ⚠️ Filtered out \(ageFiltered) files (too new)") }
            if sizeFiltered > 0 { print("     ⚠️ Filtered out \(sizeFiltered) files (too small)") }
            #endif
        }

        await MainActor.run {
            appState.setTaskStatus(.scanning(found: filteredFiles.count), for: task.id)
        }

        // Check for cancellation after scan completes
        guard appState.isRunActive else {
            await MainActor.run {
                appState.setTaskStatus(.idle, for: task.id)
            }
            return
        }

        if filteredFiles.isEmpty {
            await MainActor.run {
                appState.setTaskStatus(.completed(summary: .empty), for: task.id)
            }
            return
        }

        let totalBytes = filteredFiles.reduce(Int64(0)) { $0 + $1.fileSize }
        await MainActor.run {
            appState.startOptimization(
                taskId: task.id,
                totalItems: filteredFiles.count,
                totalBytes: totalBytes
            )
        }

        let imageOptimizer = ImageOptimizer()
        let videoOptimizer = VideoOptimizer()
        let pdfOptimizer = PDFOptimizer()

        // Backup is strictly per-task now. The task stores a security-scoped bookmark
        // for its chosen backup folder in `optimizationConfig.backupFolderBookmark`.
        // We resolve it here, start scoped access for the duration of the run, and
        // hand a folder-scoped BackupService into the optimizer.
        // A task that backs up never runs without its backup: an unresolvable
        // or unreachable folder stops the run here, with nothing changed.
        let backupContext = try resolveTaskBackup(task: task)
        let backupService = backupContext?.service
        defer {
            // Only release the backup security scope when we resolved it (and actually
            // started access). Nil backupContext → nothing to release.
            if let context = backupContext, context.needsRelease {
                context.folderURL.stopAccessingSecurityScopedResource()
            }
        }
        if let backupContext {
            try PhotoArchive(root: backupContext.folderURL).checkReachable()
        }

        // Classify the volume so we can throttle appropriately and enable File Provider
        // materialization when needed. The current executor runs files serially, but on
        // bandwidth-sensitive volumes we also insert a short pause between files to keep
        // the link from being hammered by burst reads of the next file's data.
        let volumeKind = VolumeInfo.classify(url)
        let remoteCoordinator = volumeKind.mayRequireMaterialization ? RemoteFileCoordinator() : nil
        let evictAfter = options.evictAfterOptimization && volumeKind.mayRequireMaterialization
        // Pause between files on bandwidth-sensitive volumes so we don't hammer the link
        // with back-to-back reads. User-configurable via FolderSourceOptions.
        let interFilePauseNanos: UInt64 = {
            guard volumeKind.isBandwidthSensitive else { return 0 }
            // 0.5s default, scaled down when the user sets a higher concurrency override.
            let concurrencyBoost = max(1, options.networkVolumeMaxConcurrency)
            let base = UInt64(500_000_000 / concurrencyBoost)
            // Low resource mode adds extra breathing room between files across all
            // volume kinds — a user asking for "Low" wants Sami to back off even
            // on local SSDs, and the inter-file pause is a simple lever.
            if appState.settings.resourceUsageLevel == .low { return base + 250_000_000 }
            return base
        }()

        #if DEBUG
        let limit = resolvedConcurrencyLimit(volumeKind: volumeKind, folderOptions: options)
        print("🗄️ Volume classified as \(volumeKind.displayName), concurrency hint=\(limit), evictAfter=\(evictAfter), interFilePauseMs=\(interFilePauseNanos / 1_000_000)")
        #endif

        var isFirstFile = true
        for fileAsset in filteredFiles {
            // Pause takes effect here, between files, once the one in
            // flight has finished. A cancel while paused ends the wait.
            await appState.waitWhilePaused()
            guard appState.isRunActive else { break }

            // Run-condition gate: environment may have changed mid-run (power
            // unplugged, Low Data Mode toggled, Low Power Mode kicked in). Pause
            // the task with a human-readable reason and break out — the user can
            // resume from the task row or menu bar once conditions are back.
            if case .blocked(let reason) = evaluateConditions(for: task, origin: origin) {
                await pauseForCondition(task: task, reason: reason)
                break
            }

            // The commit point for the free monthly allowance (see the Photos loop).
            if !task.isOneOffShortcutJob, !SamiSuite.shared.admitItem(SamiItemID.folderFile(fileAsset.url)) {
                appState.skipRunItemForLimit(task: task.id, bytes: fileAsset.fileSize)
                continue
            }

            if !isFirstFile && interFilePauseNanos > 0 {
                try? await Task.sleep(nanoseconds: interFilePauseNanos)
            }
            isFirstFile = false

            await MainActor.run {
                appState.updateCurrentItemProgress(
                    assetId: fileAsset.url.path,
                    fileName: fileAsset.fileName,
                    phase: .loading,
                    progress: 0
                )
            }

            do {
                #if DEBUG
                print("🔄 Starting file optimization: \(fileAsset.fileName) (\(fileAsset.formattedFileSize))")
                #endif
                // Capture the display name in a local so the @Sendable closure doesn't
                // reach into fileAsset (which isn't Sendable) directly.
                let displayName = fileAsset.fileName
                let identifier = fileAsset.url.path
                let result = try await folderService.optimizeFileInPlace(
                    at: fileAsset.url,
                    settings: settings,
                    imageOptimizer: imageOptimizer,
                    videoOptimizer: videoOptimizer,
                    pdfOptimizer: pdfOptimizer,
                    backupService: backupService,
                    parentFolderAccessed: true,  // Folder scope already active from executeFolderTask
                    remoteCoordinator: remoteCoordinator,
                    evictAfter: evictAfter,
                    progressCallback: { [appState] progress in
                        // Video encodes can run for minutes; surface incremental progress
                        // so the user doesn't stare at an unchanging bar. Mirror the
                        // Photos Library mapping: reserve the first 20% for loading and
                        // the last 20% for saving, with encoding filling the middle 60%.
                        Task { @MainActor in
                            appState.updateCurrentItemProgress(
                                assetId: identifier,
                                fileName: displayName,
                                phase: .encoding,
                                progress: 0.2 + progress * 0.6
                            )
                        }
                    }
                )

                await MainActor.run {
                    appState.addCompletedResult(result, for: task.id)
                    appState.completeCurrentItem(bytesProcessed: fileAsset.fileSize, success: result.success)
                }

                if result.success {
                    #if DEBUG
                    print("✅ Completed file optimization: \(fileAsset.fileName) - Saved \(result.formattedSavings)")
                    #endif
                    AppStoreRatingManager.shared.incrementSignificantActionCount()
                } else {
                    #if DEBUG
                    print("❌ File optimization failed: \(fileAsset.fileName) - \(result.errorMessage ?? "Unknown error")")
                    #endif
                }

                // Record optimization in store
                // Under the new name when it has one, so the next run
                // doesn't compress a renamed result a second time.
                if result.success {
                    try await store.recordOptimization(
                        assetIdentifier: result.renamedPath ?? fileAsset.url.path,
                        originalSize: result.originalSize,
                        optimizedSize: result.optimizedSize,
                        compressionType: result.resourceType,
                        backupPath: result.backupPath
                    )
                }
            } catch {
                #if DEBUG
                print("❌ Exception during file optimization of \(fileAsset.fileName): \(error.localizedDescription)")
                #endif

                let failedResult = OptimizationResult.failure(
                    assetIdentifier: fileAsset.url.path,
                    fileName: fileAsset.fileName,
                    resourceType: fileAsset.resourceType,
                    originalSize: fileAsset.fileSize,
                    error: error.localizedDescription
                )

                await MainActor.run {
                    appState.addCompletedResult(failedResult, for: task.id)
                    appState.completeCurrentItem(bytesProcessed: fileAsset.fileSize, success: false)
                }
            }
        }

        await MainActor.run {
            appState.finishOptimization()
            if origin == .user {
                appState.completionToPresent = task.id
                PlansOffer.runFinished(appState.taskCompletedResults[task.id] ?? [])
            }

            // Request review if appropriate
            PlansOffer.askForReviewIfAppropriate()
        }

        // Persist run record
        await persistRunRecord(task: task, store: store)
    }

    // MARK: - Run Conditions

    /// Transition the task into a paused state with the condition's reason. Called
    /// from both the startup gate and the in-loop gate; the `startingFresh` flag
    /// distinguishes the two so we use `.failed` (no progress to preserve) for the
    /// former and `.paused(progress:)` for the latter.
    private func pauseForCondition(task: TaskDefinition, reason: String, startingFresh: Bool = false) async {
        await MainActor.run {
            if startingFresh {
                appState.setTaskStatus(.failed(error: String(localized: "Paused — \(reason)")), for: task.id)
            } else {
                let snapshot = appState.optimizationProgress
                appState.setTaskStatus(.paused(progress: snapshot), for: task.id)
            }
            if appState.isCurrentRun {
                appState.isOptimizing = false
                appState.runningTaskId = nil
            }
        }
        #if DEBUG
        print("⏸ Task '\(task.name)' paused: \(reason)")
        #endif
    }

    /// Resolve the effective concurrency limit from volume recommendation × user
    /// resource-usage multiplier, optionally clamped by the global max-concurrency
    /// setting. Returns at least 1.
    private func resolvedConcurrencyLimit(
        volumeKind: VolumeKind,
        folderOptions: FolderSourceOptions
    ) -> Int {
        let userOverride = folderOptions.networkVolumeMaxConcurrency
        let base = volumeKind.recommendedConcurrency(userOverride: userOverride)
        let scaled = max(1, Int(Double(base) * appState.settings.resourceUsageLevel.concurrencyMultiplier))
        let cap = appState.settings.maxConcurrencyCap
        return cap > 0 ? min(scaled, cap) : scaled
    }

    // MARK: - Per-Task Backup Resolution

    /// A resolved backup context for a single run: the scoped folder URL + a service
    /// configured to write into it. `needsRelease` tells the caller whether the deferred
    /// `stopAccessingSecurityScopedResource` is required (it is when we started access).
    private struct BackupContext {
        let folderURL: URL
        let service: BackupService
        let needsRelease: Bool
    }

    /// Resolve the task's per-task backup bookmark into a live, scoped URL + service.
    /// Returns nil only when the task does not back up. A task that does, and whose
    /// folder can't be resolved, throws: carrying on without the backup it asked for
    /// is exactly what a backup setting exists to prevent.
    private func resolveTaskBackup(task: TaskDefinition) throws -> BackupContext? {
        guard task.optimizationConfig.createBackup else { return nil }
        guard let bookmarkKeyData = task.optimizationConfig.backupFolderBookmark,
              let bookmarkKey = String(data: bookmarkKeyData, encoding: .utf8),
              let bookmarkData = FolderService.loadBookmarkFromKeychain(forKey: bookmarkKey) else {
            throw BackupServiceError.accessDenied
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
            throw BackupServiceError.accessDenied
        }

        let started = url.startAccessingSecurityScopedResource()
        return BackupContext(
            folderURL: url,
            service: BackupService(backupFolder: url),
            needsRelease: started
        )
    }


    private func persistRunRecord(task: TaskDefinition, store: OptimizedAssetStore) async {
        guard case .completed(let summary) = appState.taskStatus(for: task.id) else { return }

        // Encode results as JSON
        let results = appState.taskCompletedResults[task.id] ?? []
        let encodableResults = results.map { CodableOptimizationResult(from: $0) }
        let resultsData = try? JSONEncoder().encode(encodableResults)

        do {
            try await store.recordTaskRun(
                taskId: task.id,
                taskName: task.name,
                totalAssets: summary.totalAssets,
                successfulOptimizations: summary.successfulOptimizations,
                failedOptimizations: summary.failedOptimizations,
                totalOriginalSize: summary.totalOriginalSize,
                totalOptimizedSize: summary.totalOptimizedSize,
                duration: summary.duration,
                resultsData: resultsData
            )
        } catch {
            #if DEBUG
            print("Failed to persist run record: \(error)")
            #endif
        }
    }
}

private let photosLog = Logger(subsystem: "com.blainemiller.Sami", category: "PhotosTasks")
