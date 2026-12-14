import SwiftUI
import SwiftData
import Photos

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Global application state using the Observation framework
@Observable
final class AppState {
    // MARK: - Authorization
    var photoLibraryAuthorizationStatus: PHAuthorizationStatus = .notDetermined

    // MARK: - Settings (default settings used as template for new tasks)
    var settings: OptimizationSettings

    // MARK: - Task Definitions
    var taskDefinitions: [TaskDefinition]
    var activeTask: TaskDefinition?

    // MARK: - Task Status Tracking (runtime only)
    var taskStatuses: [UUID: TaskStatus] = [:]
    var runningTaskId: UUID?
    var taskCompletedResults: [UUID: [OptimizationResult]] = [:]

    // MARK: - Temporary Task (for drag & drop / open with)
    var temporaryTask: TaskDefinition?
    var temporaryFiles: [URL] = []
    var showingQuickTask = false
    /// Flash movies dropped on the main window, waiting in the thumbnail sheet.
    var droppedFlashMovies: [URL] = []
    var showingFlashThumbnails = false
    /// A single dropped movie, while the person chooses between playing it
    /// and cutting its thumbnail.
    var flashChoice: URL?
    /// A movie the Flash Player should open as soon as it appears.
    var flashPlayerMovie: URL?
    var showingFlashPlayer = false

    /// Where Flash movies dropped on the main window go: one asks whether to
    /// play it or picture it, several go straight to the thumbnail batch.
    func receiveDroppedFlashMovies(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        droppedFlashMovies = urls
        if urls.count == 1 {
            flashChoice = urls[0]
        } else {
            showingFlashThumbnails = true
        }
    }
    /// Set when what arrived was a *folder* of images: the quick task opens on
    /// Combine rather than Optimize, since a folder of frames is far more
    /// often a sequence than a batch.
    var quickTaskPrefersCombine = false

    // MARK: - Welcome Screen
    var showingWelcome: Bool

    // MARK: - Initialization
    init() {
        self.settings = OptimizationSettings.load()
        self.taskDefinitions = TaskDefinition.loadAll()
        #if DEBUG
        // A UI-test launch shows the onboarding only when a test asks for it.
        self.showingWelcome = SamiUITestMode.isActive ? SamiUITestMode.showsWelcome : true
        #else
        self.showingWelcome = !UserDefaults.standard.bool(forKey: "com.sami.hasCompletedWelcome")
        #endif

        // App Store screenshot automation (gated; never set in normal builds):
        // seed fictional tasks + a completed run so the UI looks populated with
        // no real photo-library access. -SamiScreenshotScene welcome shows the
        // onboarding instead.
        if SamiScreenshotMode.isActive {
            // The capture seeds the simulator's library moments before
            // launching, so the stock age filter would leave every scene
            // looking at an empty library. The seeds are large on purpose;
            // the size filters stay where they are.
            self.settings.timeWindow = .immediately
            self.settings.excludeFavorites = false
            self.settings.excludeAlbumMembers = false
            let defs = SamiScreenshotMode.demoTaskDefinitions()
            self.taskDefinitions = defs
            self.taskStatuses = SamiScreenshotMode.demoStatuses(for: defs)
            self.showingWelcome = (SamiScreenshotMode.scene == "welcome")
        }

        // The global backup folder concept is gone — each task owns its own bookmark,
        // resolved by the executor at run time. No app-lifetime security-scoped
        // access is held here anymore.

        // Donate jobs + preference profiles to Spotlight (App Intents
        // IndexedEntity). Skipped in screenshot mode (fictional demo data).
        if !SamiDeterministic.isActive {
            Task { @MainActor in SamiIndexer.reindex() }
        }
    }

    // MARK: - Optimization State (per-task now, kept for compatibility)
    var isOptimizing = false

    /// Which run owns the progress UI. Cancelling does not stop a run on the
    /// spot: the item in flight finishes, and its progress ticks, results and
    /// final status kept landing on the task's card, so a new run started
    /// straight after flashed between the old run's bar and its own
    /// "Scanning". Every run takes a generation when it starts and cancel
    /// takes the next one; a run that no longer holds the current generation
    /// is ignored here and stops at its next check.
    private(set) var runGeneration = 0

    /// Starts a run's generation. Anything the run does must happen inside
    /// `RunScope.$generation.withValue(_:)` for it to be told apart.
    func beginRun() -> Int {
        runGeneration += 1
        return runGeneration
    }

    /// False inside a run that has been cancelled or superseded. Code outside
    /// any run has no generation and is always current.
    var isCurrentRun: Bool {
        RunScope.generation.map { $0 == runGeneration } ?? true
    }

    /// The run asking is the current one and has not been stopped.
    var isRunActive: Bool { isOptimizing && isCurrentRun }
    var optimizationProgress: OptimizationProgress = OptimizationProgress()
    var currentOptimizationAsset: String?
    private var lastProgressUpdate: Date = .distantPast  // Throttle progress updates

    // MARK: - Watched Folders
    /// Task IDs that a folder watcher has flagged for a triggered run. TaskListView
    /// consumes this queue and invokes a normal run for each item. This indirection
    /// keeps the execution policy (don't run on top of an in-progress run) in one place.
    var pendingWatchedTaskTriggers: [UUID] = []
    private var watchedFoldersManager: WatchedFoldersManager?

    // MARK: - Shortcut Job Activity
    /// Last known state of shortcut-initiated jobs (continued-processing
    /// encodes and staged one-offs), keyed by job ID. Mirrored from
    /// `ShortcutJobActivityBoard` so the task list can show a live status for
    /// jobs that run outside the in-app pipeline.
    var shortcutJobActivities: [UUID: ShortcutJobActivity] = [:]
    @ObservationIgnored private var shortcutActivityObserver: (any NSObjectProtocol)?

    /// Mirror the activity board into observable state and keep it current.
    /// Idempotent; call once at launch (intents run in-process, so the
    /// change notification fires while a continued-processing encode runs).
    @MainActor
    func startObservingShortcutJobActivity() {
        refreshShortcutJobActivities()
        guard shortcutActivityObserver == nil else { return }
        shortcutActivityObserver = NotificationCenter.default.addObserver(
            forName: .shortcutJobActivityChanged, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshShortcutJobActivities() }
        }
    }

    @MainActor
    func refreshShortcutJobActivities() {
        shortcutJobActivities = Dictionary(
            ShortcutJobActivityBoard.shared.all().map { ($0.jobID, $0) },
            uniquingKeysWith: { newest, _ in newest }
        )
        // A shortcut may have staged a brand-new one-off job — reload the
        // definitions so it appears in the list. Only live (queued/running)
        // activities force a reload: stale records for user-deleted jobs
        // must not re-trigger it. Safe to reload: every mutation path
        // persists via TaskDefinition.saveAll immediately.
        let knownIDs = Set(taskDefinitions.map(\.id))
        let hasUnknownLiveJob = shortcutJobActivities.values.contains {
            ($0.state == .queued || $0.state == .running || $0.state == .resumable) && !knownIDs.contains($0.jobID)
        }
        if hasUnknownLiveJob {
            taskDefinitions = TaskDefinition.loadAll()
        }
    }

    // MARK: - Running Tasks
    /// Runs tasks for the task list, the schedule and background launches.
    /// Installed at launch, once the model container exists.
    @ObservationIgnored var executor: TaskExecutor?
    @ObservationIgnored var automationScheduler: AutomationScheduler?

    /// A run someone started by hand has finished; the task list shows its
    /// summary and clears this.
    var completionToPresent: UUID?

    /// Open the Deletion Queue — set when a notification about originals
    /// ready to delete is tapped.
    var showDeletionQueueRequest = false

    /// Install the executor and the schedule. Idempotent.
    @MainActor
    func installExecution(modelContainer: ModelContainer) {
        if executor == nil {
            executor = TaskExecutor(appState: self, modelContainer: modelContainer)
        }
        if automationScheduler == nil {
            let scheduler = AutomationScheduler(appState: self)
            automationScheduler = scheduler
            scheduler.start()
        }
    }

    // MARK: - UI State
    var showingError = false
    var errorMessage: String?

    // MARK: - Grid State
    var gridSelectionMode: GridSelectionMode = .preview
    var selectedAssetIds: Set<String> = []

    // MARK: - Preview State
    var previewAsset: MediaAsset?
    var showingPreview = false

    // MARK: - Computed Properties
    var canOptimize: Bool {
        photoLibraryAuthorizationStatus == .authorized && !isOptimizing
    }

    var totalSavings: Int64 {
        taskCompletedResults.values.flatMap { $0 }.reduce(0) { $0 + $1.bytesSaved }
    }

    // MARK: - Methods
    func requestPhotoLibraryAccess() async {
        let status = await PhotosService.requestAuthorization()
        await MainActor.run {
            self.photoLibraryAuthorizationStatus = status
        }
    }

    func completeWelcome() {
        showingWelcome = false
        SamiAppDefaults.store.set(true, forKey: "com.sami.hasCompletedWelcome")
    }

    func showError(_ message: String) {
        errorMessage = message
        showingError = true
    }

    func clearError() {
        errorMessage = nil
        showingError = false
    }

    // MARK: - Task Management
    func saveTask(_ task: TaskDefinition) {
        if let index = taskDefinitions.firstIndex(where: { $0.id == task.id }) {
            taskDefinitions[index] = task
        } else {
            taskDefinitions.append(task)
        }
        TaskDefinition.saveAll(taskDefinitions)
        syncWatchedFolders()
        Task { @MainActor in
            SamiIndexer.reindex()
            #if os(iOS)
            // A schedule may have been added, changed or turned off.
            BackgroundRunner.schedule(tasks: taskDefinitions, settings: settings)
            #endif
        }
    }

    func deleteTask(_ task: TaskDefinition) {
        // Clean up folder bookmark if this is a folder-based task
        if case .localFolder(let bookmarkKeyData, _) = task.sourceType,
           let keyData = bookmarkKeyData,
           let bookmarkKey = String(data: keyData, encoding: .utf8) {
            FolderService.deleteBookmarkFromKeychain(forKey: bookmarkKey)
            UserDefaults.standard.removeObject(forKey: bookmarkKey)  // Clean up legacy entry
            #if DEBUG
            print("🗑️ Cleaned up folder bookmark: \(bookmarkKey)")
            #endif
        }

        taskDefinitions.removeAll { $0.id == task.id }
        taskStatuses.removeValue(forKey: task.id)
        taskCompletedResults.removeValue(forKey: task.id)
        TaskDefinition.saveAll(taskDefinitions)
        syncWatchedFolders()
        Task { @MainActor in SamiIndexer.reindex() }
    }

    // MARK: - Watched Folders Lifecycle

    /// Install a watcher for every task that has `watchForChanges` enabled. Call this
    /// once at app launch (after SwiftData is ready). Also invoked automatically from
    /// saveTask/deleteTask so the watcher set stays in sync.
    @MainActor
    func syncWatchedFolders() {
        // A UI-test launch's folders are fixtures in the temporary directory.
        guard !SamiUITestMode.isActive else { return }
        if watchedFoldersManager == nil {
            watchedFoldersManager = WatchedFoldersManager { [weak self] taskID in
                // Enqueue the triggered run. TaskListView picks this up and decides
                // whether it's safe to start another run right now.
                guard let self else { return }
                // Watched folders are a Miller Suite feature.
                Task { @MainActor in
                    guard await SamiSuite.shared.isEntitled() else { return }
                    if !self.pendingWatchedTaskTriggers.contains(taskID) {
                        self.pendingWatchedTaskTriggers.append(taskID)
                    }
                }
            }
        }
        watchedFoldersManager?.sync(with: taskDefinitions)
    }

    /// Consume the next watched-task trigger, if any. Returns nil when the queue is empty.
    func dequeueWatchedTaskTrigger() -> UUID? {
        guard !pendingWatchedTaskTriggers.isEmpty else { return nil }
        return pendingWatchedTaskTriggers.removeFirst()
    }

    // MARK: - App Presence (macOS only)

    /// Apply the user's Dock / menu bar visibility preferences. Called at launch and
    /// whenever the user toggles `hideDockIconWhenBackgrounded` in Settings. The macOS
    /// activation policy is the single knob that drives Dock presence: `.regular` keeps
    /// the Dock icon, `.accessory` hides it and turns Sami into a menu-bar / background
    /// app. Windows can still be opened via `NSApp.activate`.
    ///
    /// Quirk we have to work around: calling `setActivationPolicy(.accessory)` while
    /// the app is the frontmost application leaves the Dock icon visible until the
    /// app next loses and regains focus. That produced the "invisible mode still
    /// shows the Dock icon" bug. The reliable fix is to force a deactivate/
    /// reactivate cycle so AppKit re-evaluates Dock presence immediately.
    @MainActor
    func applyActivationPolicy() {
        #if os(macOS)
        let desired: NSApplication.ActivationPolicy = settings.hideDockIconWhenBackgrounded ? .accessory : .regular
        guard NSApp.activationPolicy() != desired else { return }
        NSApp.setActivationPolicy(desired)

        // Force AppKit to refresh the Dock state. Without the hide-then-unhide
        // dance, switching to .accessory at runtime leaves a phantom Dock icon
        // behind until the user clicks away and comes back.
        if desired == .accessory {
            NSApp.hide(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                // Bring the main window back without the Dock icon tagging along.
                NSApp.unhide(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        #endif
    }

    /// True when the app has background work that justifies staying alive after the
    /// last window closes: an opted-in keep-alive preference, an accessory-mode app
    /// (invisible otherwise), an in-flight optimization, or watched/automated tasks.
    /// `SamiApp`'s AppDelegate consults this in `applicationShouldTerminateAfterLastWindowClosed`.
    @MainActor
    var shouldStayAliveWithoutWindow: Bool {
        #if os(macOS)
        if settings.keepRunningInBackground { return true }
        if settings.hideDockIconWhenBackgrounded { return true }
        if isOptimizing { return true }
        let hasBackgroundWork = taskDefinitions.contains { task in
            guard task.isEnabled else { return false }
            if case .localFolder(_, let options) = task.sourceType, options.watchForChanges {
                return true
            }
            return task.automationRules?.isAutomated == true
        }
        return hasBackgroundWork
        #else
        return false
        #endif
    }

    func setActiveTask(_ task: TaskDefinition?) {
        activeTask = task
        selectedAssetIds.removeAll()
        gridSelectionMode = .preview
    }

    // MARK: - Task Status Management
    func taskStatus(for taskId: UUID) -> TaskStatus {
        taskStatuses[taskId] ?? .idle
    }

    func setTaskStatus(_ status: TaskStatus, for taskId: UUID) {
        guard isCurrentRun else { return }
        taskStatuses[taskId] = status
        if case .completed = status {
            runningTaskId = nil
            isOptimizing = false

            // Re-enable idle timer
            #if os(iOS)
            UIApplication.shared.isIdleTimerDisabled = false
            #endif
        }
    }

    func isTaskRunning(_ taskId: UUID) -> Bool {
        if case .running = taskStatuses[taskId] {
            return true
        }
        return false
    }

    // MARK: - Grid Selection
    func toggleAssetSelection(_ assetId: String) {
        if selectedAssetIds.contains(assetId) {
            selectedAssetIds.remove(assetId)
        } else {
            selectedAssetIds.insert(assetId)
        }
    }

    func selectAllAssets(_ assetIds: [String]) {
        selectedAssetIds = Set(assetIds)
    }

    func clearSelection() {
        selectedAssetIds.removeAll()
    }

    // MARK: - Progress Updates
    @MainActor
    func startOptimization(taskId: UUID, totalItems: Int, totalBytes: Int64) {
        guard isCurrentRun else { return }
        isOptimizing = true
        runningTaskId = taskId
        pauseRequested = false
        pauseReached = false
        // An in-app run supersedes any shortcut-initiated activity record for
        // this job (queued one-off now being drained, or an old failure being
        // re-run) — drop it so the row doesn't show a stale status afterwards.
        if shortcutJobActivities[taskId] != nil {
            ShortcutJobActivityBoard.shared.remove(jobID: taskId)
        }
        let progress = OptimizationProgress(totalItems: totalItems, totalBytes: totalBytes)
        optimizationProgress = progress
        taskStatuses[taskId] = .running(progress: progress)
        taskCompletedResults[taskId] = []
        lastProgressUpdate = .distantPast  // Force the first real update through.

        // Prevent device from sleeping during optimization
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = true
        #endif
    }

    func startOptimization(totalItems: Int, totalBytes: Int64) {
        isOptimizing = true
        optimizationProgress = OptimizationProgress(totalItems: totalItems, totalBytes: totalBytes)

        // Prevent device from sleeping during optimization
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = true
        #endif
    }

    /// Items a run left alone because the free monthly allowance was spent, by task. Shown on the
    /// summary together with the way to lift the limit; cleared when the task runs again.
    var itemLimitSkipped: [UUID: Int] = [:]

    /// Takes one item out of the running batch because the free allowance has no room for it: it is neither
    /// completed nor failed, and is counted in `itemLimitSkipped` so the person is told.
    func skipRunItemForLimit(task taskId: UUID, bytes: Int64) {
        itemLimitSkipped[taskId, default: 0] += 1
        guard isCurrentRun else { return }
        optimizationProgress.overall.totalItems = max(0, optimizationProgress.overall.totalItems - 1)
        optimizationProgress.overall.totalBytes = max(0, optimizationProgress.overall.totalBytes - bytes)
        publishProgress()
    }

    /// Throttle all progress mutations — NOT just the status write. The per-item block
    /// disappearing/reappearing between files was the loudest source of flicker; we also
    /// cap writes to `optimizationProgress` at 10 Hz so intermediate phase ticks don't
    /// trigger SwiftUI re-renders back-to-back.
    func updateCurrentItemProgress(assetId: String, fileName: String, phase: ProcessingPhase, progress: Double) {
        guard isCurrentRun else { return }
        let now = Date()
        let isNewItem = optimizationProgress.currentItem?.assetId != assetId
        let isPhaseChange = optimizationProgress.currentItem?.phase != phase
        let isCompletion = progress >= 0.99

        // Always let item-change, phase-change, and completion through so the user sees
        // structural transitions immediately. Otherwise obey the 10 Hz cap.
        let shouldUpdate = isNewItem || isPhaseChange || isCompletion
            || now.timeIntervalSince(lastProgressUpdate) >= 0.1
        guard shouldUpdate else { return }

        if isNewItem {
            optimizationProgress.currentItem = ItemProgress(assetId: assetId, fileName: fileName)
        }
        optimizationProgress.currentItem?.phase = phase
        optimizationProgress.currentItem?.progress = progress
        currentOptimizationAsset = fileName

        publishProgress()
        lastProgressUpdate = now
    }

    /// Writes the current progress into the running task's status, keeping
    /// it paused if Pause was pressed: a progress tick used to overwrite
    /// `.paused` with `.running`, so pressing Pause unpaused itself on the
    /// next tick.
    private func publishProgress() {
        guard let taskId = runningTaskId else { return }
        taskStatuses[taskId] = pauseRequested
            ? .paused(progress: optimizationProgress)
            : .running(progress: optimizationProgress)
    }

    /// Complete the current item WITHOUT nulling the item block — that was the main
    /// flicker. We mark the item as finished and leave it visible until the next file's
    /// `.loading` phase replaces it. The `finishOptimization` call clears it on batch end.
    func completeCurrentItem(bytesProcessed: Int64, success: Bool) {
        guard isCurrentRun else { return }
        if success {
            optimizationProgress.overall.completedItems += 1
        } else {
            optimizationProgress.overall.failedItems += 1
        }
        optimizationProgress.overall.processedBytes += bytesProcessed

        // Snap the current item to 100% but leave its identity in place. The view keeps
        // rendering the same row; no appear/disappear animation fires.
        optimizationProgress.currentItem?.phase = success ? .verifying : .loading
        optimizationProgress.currentItem?.progress = 1.0

        publishProgress()
        lastProgressUpdate = Date()
    }

    func addCompletedResult(_ result: OptimizationResult, for taskId: UUID) {
        // A cancelled run's last item still counts as done work, and it is
        // kept; only the live card ignores it.
        taskCompletedResults[taskId, default: []].append(result)
    }

    func finishOptimization() {
        guard isCurrentRun else { return }
        isOptimizing = false
        pauseRequested = false
        pauseReached = false
        optimizationProgress.currentItem = nil
        currentOptimizationAsset = nil

        // Re-enable idle timer
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = false
        #endif

        if let taskId = runningTaskId {
            let results = taskCompletedResults[taskId] ?? []
            let summary = OptimizationSummary(
                totalAssets: optimizationProgress.overall.totalItems,
                successfulOptimizations: optimizationProgress.overall.completedItems,
                failedOptimizations: optimizationProgress.overall.failedItems,
                totalOriginalSize: results.reduce(0) { $0 + $1.originalSize },
                totalOptimizedSize: results.reduce(0) { $0 + $1.optimizedSize },
                duration: Date().timeIntervalSince(optimizationProgress.overall.startTime)
            )
            taskStatuses[taskId] = .completed(summary: summary)

            // Update last run date on the task
            if let index = taskDefinitions.firstIndex(where: { $0.id == taskId }) {
                taskDefinitions[index].lastRunDate = Date()
                taskDefinitions[index].lastRunSummary = summary
                TaskDefinition.saveAll(taskDefinitions)
            }

            runningTaskId = nil
        }
    }

    // MARK: - Pausing

    /// Set by Pause. The executor stops at its next item boundary while this
    /// is true; the item in flight finishes first, because an encode or a
    /// backup cannot be left half done.
    private(set) var pauseRequested = false

    /// True once the executor has reached that boundary and is waiting, so
    /// the interface can tell "pausing after this item" from "paused".
    private(set) var pauseReached = false

    /// Whether the running task is paused or about to be.
    var isPaused: Bool { pauseRequested && runningTaskId != nil }

    /// Whether Pause was pressed and the current item is still finishing.
    var isPausing: Bool { isPaused && !pauseReached }

    func pauseOptimization() {
        guard isOptimizing, let taskId = runningTaskId else { return }
        pauseRequested = true
        taskStatuses[taskId] = .paused(progress: optimizationProgress)
    }

    /// Lets a paused run carry on from where it stopped.
    func resumeOptimization() {
        guard let taskId = runningTaskId else { return }
        pauseRequested = false
        pauseReached = false
        taskStatuses[taskId] = .running(progress: optimizationProgress)
    }

    /// Called by the executor between items. Returns at once when nothing is
    /// paused, otherwise when the run is resumed or cancelled.
    func waitWhilePaused() async {
        guard pauseRequested else { return }
        pauseReached = true
        defer { pauseReached = false }
        while pauseRequested && isOptimizing {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    func cancelOptimization() {
        runGeneration += 1
        isOptimizing = false
        pauseRequested = false
        pauseReached = false
        if let taskId = runningTaskId {
            taskStatuses[taskId] = .idle
            runningTaskId = nil
        }
        optimizationProgress = OptimizationProgress()
        currentOptimizationAsset = nil

        // Re-enable idle timer
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = false
        #endif
    }
}

// MARK: - Analysis Results
struct AnalysisResults: Equatable {
    var totalCount: Int
    var currentSize: Int64
    var estimatedSize: Int64
    var byType: [TypeAnalysis]

    var savings: Int64 {
        currentSize - estimatedSize
    }

    var savingsPercentage: Double {
        guard currentSize > 0 else { return 0 }
        return Double(savings) / Double(currentSize) * 100
    }
}

struct TypeAnalysis: Identifiable, Equatable {
    let id = UUID()
    var name: String
    var icon: String
    var count: Int
    var currentSize: Int64
    var estimatedSize: Int64
    var assets: [MediaAsset]

    var savings: Int64 {
        currentSize - estimatedSize
    }
}

// MARK: - Screenshot automation

/// App Store screenshot mode (gated; never set in normal builds). Launch with
/// `-SamiScreenshotMode 1 [-SamiScreenshotScene welcome|tasks]` to render the
/// UI with fictional, PII-free demo tasks and no photo-library access.
enum SamiScreenshotMode {
    static let isActive = ProcessInfo.processInfo.arguments.contains("-SamiScreenshotMode")

    static var scene: String {
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-SamiScreenshotScene"), i + 1 < a.count { return a[i + 1] }
        return "tasks"
    }

    /// Files the capture drops into the container before launching, for the
    /// scenes that work on files rather than on the photo library.
    static var demoFiles: [URL] {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = documents.appendingPathComponent("ScreenshotMedia", isDirectory: true)
        let found = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        return (found ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Videos the capture leaves for the tag editor — films and episodes
    /// that already carry a title and a poster — in a folder of their own so
    /// the optimiser scenes keep working on photographs. Falls back to the
    /// photographs when a capture did not provide any.
    static var demoTagFiles: [URL] {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = documents.appendingPathComponent("ScreenshotTagMedia", isDirectory: true)
        let found = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return found.isEmpty ? demoFiles : found.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// The folder the capture fills, as a task source.
    ///
    /// A photo-library task would be the truer demonstration, but asking for
    /// the library puts a system alert on top of the shot, and neither
    /// simctl's grant nor the simulator's own authorisation table stops it
    /// being asked on this OS. A folder task is the same optimiser over the
    /// same pictures with nothing to permit — and folders are a source Sami
    /// really offers, so the scene is still the app doing its job.
    private static func demoFolderSource() -> TaskSourceType {
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ScreenshotMedia", isDirectory: true)
        let key = "screenshot-media"
        do {
            #if os(macOS)
            // A Mac resolves these with a security scope, and a bookmark made
            // without one comes back unusable — the scan then finds nothing
            // and says so, which looked like an empty folder.
            let bookmark = try folder.bookmarkData(options: .withSecurityScope,
                                                   includingResourceValuesForKeys: nil,
                                                   relativeTo: nil)
            #else
            let bookmark = try folder.bookmarkData()
            #endif
            try FolderService.saveBookmarkToKeychain(bookmark, forKey: key)
            return .localFolder(bookmark: Data(key.utf8))
        } catch {
            return .photosLibrary
        }
    }

    static func demoTaskDefinitions() -> [TaskDefinition] {
        var t1 = TaskDefinition(name: String(localized: "Holiday photos"), sourceType: demoFolderSource())
        t1.description = String(localized: "Recompress the big ones, keep them looking the same")
        t1.mediaTypeFilter.olderThan = .immediately
        t1.mediaTypeFilter.favoriteFilter = .all
        var t2 = TaskDefinition(name: String(localized: "Video Compression"), sourceType: .photosLibrary)
        t2.description = String(localized: "Convert 4K clips to HEVC")
        var t3 = TaskDefinition(name: String(localized: "Screenshots & Exports"), sourceType: .photosLibrary)
        t3.description = String(localized: "Shrink PNG screenshots and shared exports")
        return [t1, t2, t3]
    }

    static func demoStatuses(for defs: [TaskDefinition]) -> [UUID: TaskStatus] {
        guard let first = defs.first else { return [:] }
        let summary = OptimizationSummary(
            totalAssets: 248, successfulOptimizations: 246, failedOptimizations: 2,
            totalOriginalSize: 4_120_000_000, totalOptimizedSize: 1_180_000_000, duration: 92.4)
        return [first.id: .completed(summary: summary)]
    }
}

/// The run the current code belongs to, carried by the task so progress
/// callbacks created inside a run (`Task { @MainActor in … }`) keep it.
enum RunScope {
    @TaskLocal static var generation: Int?
}
