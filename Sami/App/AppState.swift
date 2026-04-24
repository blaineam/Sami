import SwiftUI
import Photos

#if os(iOS)
import UIKit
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

    // MARK: - Welcome Screen
    var showingWelcome: Bool

    // MARK: - Initialization
    init() {
        self.settings = OptimizationSettings.load()
        self.taskDefinitions = TaskDefinition.loadAll()
        #if DEBUG
        self.showingWelcome = true
        #else
        self.showingWelcome = !UserDefaults.standard.bool(forKey: "com.sami.hasCompletedWelcome")
        #endif

        // Restore backup folder bookmark
        Task { @MainActor in
            do {
                if let url = try FolderService.restoreBookmark(for: BookmarkKeys.backupFolder) {
                    // Start accessing security-scoped resource and keep it accessed for app lifetime
                    guard url.startAccessingSecurityScopedResource() else {
                        #if DEBUG
                        print("⚠️ Failed to access backup folder security-scoped resource")
                        #endif
                        return
                    }
                    self.backupFolderURL = url
                    #if DEBUG
                    print("✅ Restored backup folder: \(url.path)")
                    print("🔓 Started accessing backup folder (will remain accessed for app lifetime)")
                    #endif
                }
            } catch {
                #if DEBUG
                print("⚠️ Failed to restore backup folder bookmark: \(error)")
                #endif
            }
        }
    }

    // MARK: - Optimization State (per-task now, kept for compatibility)
    var isOptimizing = false
    var optimizationProgress: OptimizationProgress = OptimizationProgress()
    var currentOptimizationAsset: String?
    private var lastProgressUpdate: Date = .distantPast  // Throttle progress updates

    // MARK: - Analysis State
    var isAnalyzing = false
    var analysisResults: AnalysisResults?

    // MARK: - Backup
    var backupFolderURL: URL?

    // MARK: - Watched Folders
    /// Task IDs that a folder watcher has flagged for a triggered run. TaskListView
    /// consumes this queue and invokes a normal run for each item. This indirection
    /// keeps the execution policy (don't run on top of an in-progress run) in one place.
    var pendingWatchedTaskTriggers: [UUID] = []
    private var watchedFoldersManager: WatchedFoldersManager?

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
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        await MainActor.run {
            self.photoLibraryAuthorizationStatus = status
        }
    }

    func completeWelcome() {
        showingWelcome = false
        UserDefaults.standard.set(true, forKey: "com.sami.hasCompletedWelcome")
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
    }

    // MARK: - Watched Folders Lifecycle

    /// Install a watcher for every task that has `watchForChanges` enabled. Call this
    /// once at app launch (after SwiftData is ready). Also invoked automatically from
    /// saveTask/deleteTask so the watcher set stays in sync.
    @MainActor
    func syncWatchedFolders() {
        if watchedFoldersManager == nil {
            watchedFoldersManager = WatchedFoldersManager { [weak self] taskID in
                // Enqueue the triggered run. TaskListView picks this up and decides
                // whether it's safe to start another run right now.
                guard let self else { return }
                if !self.pendingWatchedTaskTriggers.contains(taskID) {
                    self.pendingWatchedTaskTriggers.append(taskID)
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
    func startOptimization(taskId: UUID, totalItems: Int, totalBytes: Int64) {
        isOptimizing = true
        runningTaskId = taskId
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

    /// Throttle all progress mutations — NOT just the status write. The per-item block
    /// disappearing/reappearing between files was the loudest source of flicker; we also
    /// cap writes to `optimizationProgress` at 10 Hz so intermediate phase ticks don't
    /// trigger SwiftUI re-renders back-to-back.
    func updateCurrentItemProgress(assetId: String, fileName: String, phase: ProcessingPhase, progress: Double) {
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

        if let taskId = runningTaskId {
            taskStatuses[taskId] = .running(progress: optimizationProgress)
        }
        lastProgressUpdate = now
    }

    /// Complete the current item WITHOUT nulling the item block — that was the main
    /// flicker. We mark the item as finished and leave it visible until the next file's
    /// `.loading` phase replaces it. The `finishOptimization` call clears it on batch end.
    func completeCurrentItem(bytesProcessed: Int64, success: Bool) {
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

        if let taskId = runningTaskId {
            taskStatuses[taskId] = .running(progress: optimizationProgress)
        }
        lastProgressUpdate = Date()
    }

    func addCompletedResult(_ result: OptimizationResult, for taskId: UUID) {
        taskCompletedResults[taskId, default: []].append(result)
    }

    func finishOptimization() {
        isOptimizing = false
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

    func pauseOptimization() {
        if let taskId = runningTaskId {
            taskStatuses[taskId] = .paused(progress: optimizationProgress)
        }
    }

    func cancelOptimization() {
        isOptimizing = false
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
