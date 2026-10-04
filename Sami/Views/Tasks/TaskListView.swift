import SwiftUI
import SwiftData
import Photos
import os

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Primary view: task list with inline progress, status badges, and run controls
struct TaskListView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase

    @State private var showingNewTask = false
    @State private var editingTask: TaskDefinition?
    @State private var showingStatistics = false
    @State private var showingDeletionQueue = false
    @State private var showingCompletion = false
    @State private var showingSettings = false
    @State private var showingMetadata = false
    @State private var showingLivePhotos = false
    @State private var showingSWF = false
    @State private var showingConvertImporter = false
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    @State private var completedTaskId: UUID?

    @State private var showingRunHistory = false
    @State private var runHistoryTaskId: UUID?

    // Preview navigation
    @State private var previewingTask: TaskDefinition?

    // iOS background tap handler for shark attacks
    #if os(iOS)
    var onBackgroundTap: ((CGPoint) -> Void)? = nil
    #endif

    var body: some View {
        NavigationStack {
            Group {
                if appState.taskDefinitions.isEmpty {
                    emptyStateView
                } else {
                    taskListContent
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.clear)
            .navigationTitle("Sami")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            // The bar is transparent over the ocean, so its title is drawn
            // for a dark background whatever the system appearance.
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbarBackground(.clear, for: .navigationBar)
            .containerBackground(.clear, for: .navigation)
            #else
            .toolbarColorScheme(.dark, for: .windowToolbar)
            #endif
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Menu {
                        Button {
                            showingSettings = true
                        } label: {
                            Label("Settings", systemImage: "gearshape")
                        }
                        .keyboardShortcut(",", modifiers: .command)

                        Divider()

                        Button {
                            showingStatistics = true
                        } label: {
                            Label("Statistics", systemImage: "chart.bar")
                        }

                        Button {
                            showingDeletionQueue = true
                        } label: {
                            Label("Review Queue", systemImage: "tray.full")
                        }

                        Divider()

                        Button(role: .destructive) {
                            clearOptimizationHistory()
                        } label: {
                            Label("Clear History", systemImage: "trash")
                        }
                    } label: {
                        Label("Menu", systemImage: "ellipsis.circle")
                    }

                    Button {
                        showingNewTask = true
                    } label: {
                        Label("New Task", systemImage: "plus")
                    }
                }
            }
            .navigationDestination(item: $previewingTask) { task in
                TaskPreviewView(
                    task: task,
                    onRun: { selection in runTask(task, preSelection: selection) }
                )
            }
            .sheet(isPresented: $showingNewTask) {
                TaskEditorView(task: nil) { newTask in
                    appState.saveTask(newTask)
                }
            }
            .sheet(item: $editingTask) { task in
                TaskEditorView(task: task) { updatedTask in
                    appState.saveTask(updatedTask)
                }
            }
            .sheet(isPresented: $showingStatistics) {
                StatisticsSheetView()
                    #if os(macOS)
                    .frame(minWidth: 500, minHeight: 400)
                    #endif
            }
            .sheet(isPresented: $showingSettings) {
                SettingsView()
                    .environment(appState)
                    #if os(macOS)
                    .frame(minWidth: 600, minHeight: 500)
                    #endif
            }
            .sheet(isPresented: $showingDeletionQueue) {
                DeletionQueueReviewView()
            }
            #if !os(macOS)
            .sheet(isPresented: $showingMetadata) {
                NavigationStack {
                    TagEditorView()
                        .environment(appState)
                }
            }
            #else
            // The Mac opens the tag editor in a window of its own, which a
            // screenshot cannot hold: a capture is the app's windows cropped
            // to the largest, so a separate window is cut at the main one's
            // edges. Only the screenshot scene raises this.
            .sheet(isPresented: $showingMetadata) {
                TagEditorView()
                    .environment(appState)
                    .frame(width: 940, height: 600)
            }
            #endif
            .sheet(isPresented: $showingLivePhotos) {
                LivePhotoStudioView()
            }
            #if os(iOS)
            .fullScreenCover(isPresented: $showingSWF) {
                SWFPlayerView()
                    .environment(appState)
            }
            #endif
            .fileImporter(
                isPresented: $showingConvertImporter,
                allowedContentTypes: MediaTypes.importTypes + [.folder],
                allowsMultipleSelection: true
            ) { result in
                guard case .success(let urls) = result else { return }
                appState.beginQuickTask(copying: urls, named: String(localized: "Quick Task"))
            }
            .sheet(isPresented: $showingRunHistory) {
                if let taskId = runHistoryTaskId,
                   let task = appState.taskDefinitions.first(where: { $0.id == taskId }) {
                    RunHistoryView(taskId: taskId, taskName: task.name)
                }
            }
            .sheet(isPresented: $showingCompletion) {
                if let taskId = completedTaskId,
                   case .completed(let summary) = appState.taskStatus(for: taskId),
                   let task = appState.taskDefinitions.first(where: { $0.id == taskId }) {
                    TaskCompletionView(
                        summary: summary,
                        results: appState.taskCompletedResults[taskId] ?? [],
                        sourceType: task.sourceType,
                        onShowDeletionQueue: {
                            showingCompletion = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                showingDeletionQueue = true
                            }
                        },
                        onDismiss: {
                            showingCompletion = false
                        }
                    )
                    #if os(macOS)
                    .frame(minWidth: 500, minHeight: 400)
                    #endif
                } else {
                    // Data not ready - dismiss immediately
                    Color.clear
                        .onAppear {
                            showingCompletion = false
                        }
                }
            }
            .onAppear {
                pruneFinishedShortcutJobs()
                checkForQueuedTasks()
                checkForWatchedFolderTriggers()
                routeScreenshotScene()
            }
            .onChange(of: appState.pendingWatchedTaskTriggers.count) { _, _ in
                checkForWatchedFolderTriggers()
            }
            .onChange(of: appState.isOptimizing) { _, isOptimizing in
                if !isOptimizing {
                    // A run just finished — flush any triggers that arrived while busy.
                    checkForWatchedFolderTriggers()
                    checkForQueuedTasks()
                }
            }
            // QA round 2, bug 1: the Optimize Media intent can queue a job
            // while the app is ALREADY open (continued-processing submission
            // refused after the intent foreground-hopped Sami). onAppear has
            // long passed by then, so without these two hooks the job sat
            // queued invisibly until the next cold open — the "chimed,
            // foregrounded, then nothing" failure.
            .onReceive(NotificationCenter.default.publisher(for: .shortcutTaskQueued)) { _ in
                checkForQueuedTasks()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    // Bug 2 (QA round 3): when the Optimize Media intent
                    // foregrounds Sami, the in-progress encode's live row must
                    // appear IMMEDIATELY — not after the user taps Run. The
                    // board already holds the running job's record (the runner
                    // set it on submit); mirror it into AppState right now so
                    // the TaskRowView progress bar renders on this foreground
                    // pass instead of waiting for the next change notification.
                    appState.refreshShortcutJobActivities()
                    // Bug 1 (QA round 3): a continued task that the system
                    // expired mid-encode (backgrounding/locking) left a
                    // RESUMABLE checkpoint. We're foregrounded now, so a fresh
                    // continued-processing submission is legal — resume it
                    // (Pano-Owl pattern) so it finishes instead of dying.
                    #if os(iOS)
                    if !isHostingUnitTests {
                        ContinuedOptimizationRunner.resumePausedJobs()
                    }
                    #endif
                    pruneFinishedShortcutJobs()
                    checkForQueuedTasks()
                }
            }
        }
    }

    // MARK: - Queued Tasks from Shortcuts

    /// True while a unit-test process is hosted in this app. The hosted
    /// tests exercise the real ShortcutTaskQueue; the live UI must not
    /// race them by draining (or pruning) underneath.
    private var isHostingUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.environment["XCTestSessionIdentifier"] != nil
    }

    private func checkForQueuedTasks() {
        guard !isHostingUnitTests else { return }
        Task { @MainActor in
            // Never start on top of an in-progress run; the queue is drained
            // again when `isOptimizing` flips back to false.
            guard !appState.isOptimizing, appState.runningTaskId == nil else { return }
            guard let queuedTask = ShortcutTaskQueue.shared.dequeueNextTask() else {
                return
            }

            // Find the task definition. A job staged by an in-process intent
            // moments ago may not be mirrored into AppState yet — reload from
            // the store before giving up.
            if appState.taskDefinitions.first(where: { $0.id == queuedTask.taskId }) == nil {
                appState.taskDefinitions = TaskDefinition.loadAll()
            }
            guard let task = appState.taskDefinitions.first(where: { $0.id == queuedTask.taskId }) else {
                shortcutJobLog.error("Queued task not found in store: \(queuedTask.taskId, privacy: .public)")
                return
            }

            shortcutJobLog.info("Draining shortcut queue — running \(task.name, privacy: .public) now")

            // Run the task
            runTask(task)
        }
    }

    /// QA round 2, bug 2: finished one-off shortcut jobs used to stay in the
    /// task list forever. Remove the ones the user has had time to see
    /// (completed > 1 h, failed > 24 h) and sweep stranded staging/temp
    /// bytes. Runs at appear and on every return to the foreground.
    private func pruneFinishedShortcutJobs() {
        guard !isHostingUnitTests else { return }
        let ids = ShortcutJobPruner.jobIDsToPrune(
            jobs: appState.taskDefinitions,
            activities: appState.shortcutJobActivities,
            queuedIDs: Set(ShortcutTaskQueue.shared.getQueue().map(\.taskId)),
            runningID: appState.runningTaskId
        )
        for id in ids {
            if let task = appState.taskDefinitions.first(where: { $0.id == id }) {
                shortcutJobLog.info("Pruning finished one-off shortcut job \(id, privacy: .public)")
                appState.deleteTask(task)
            }
            ShortcutJobActivityBoard.shared.remove(jobID: id)
        }
        StagedJobJanitor.sweep(knownJobIDs: Set(appState.taskDefinitions.map(\.id)))
    }

    // MARK: - Watched Folder Triggers

    /// Drain the watched-folder trigger queue. Only start a new run if nothing else is
    /// running — otherwise the trigger stays queued and we try again when the current
    /// run completes (via `onChange(of: appState.isOptimizing)`).
    private func checkForWatchedFolderTriggers() {
        guard !appState.isOptimizing, appState.runningTaskId == nil else { return }
        guard let taskID = appState.dequeueWatchedTaskTrigger() else { return }
        guard let task = appState.taskDefinitions.first(where: { $0.id == taskID }) else { return }

        #if DEBUG
        print("👁️ Watched folder fired — running task '\(task.name)'")
        #endif

        // Skip the preview for watched runs: the user explicitly asked for automatic
        // re-optimization. If they want confirmation, they can toggle off watching.
        runTask(task)
    }

    // MARK: - Empty State

    /// App Store screenshots: open the screen the capture asked for.
    ///
    /// The scenes are the app's own screens over the simulator's own photo
    /// library, which the capture seeds before launching — the savings and the
    /// before/after in a shot are what Sami actually did to those pictures,
    /// not a mock-up of it.
    private func routeScreenshotScene() {
        guard SamiScreenshotMode.isActive else { return }
        // A moment for the list to settle, so the sheet animates over a drawn
        // screen rather than an empty one.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            switch SamiScreenshotMode.scene {
            case "preview":
                previewingTask = appState.taskDefinitions.first
            case "compare":
                previewingTask = appState.taskDefinitions.first
            case "tags":
                showingMetadata = true
            case "convert":
                let files = SamiScreenshotMode.demoFiles
                if !files.isEmpty {
                    _ = appState.beginQuickTask(copying: files, named: String(localized: "Holiday photos"))
                }
            case "live-photos":
                showingLivePhotos = true
            case "automation":
                // The schedule lives on the last step of a task's own editor,
                // which is where someone actually sets it.
                editingTask = appState.taskDefinitions.first
            case "history":
                showingRunHistory = true
            case "statistics":
                showingStatistics = true
            default:
                break // welcome and tasks are the screen itself
            }
        }
    }

    private var tools: [ToolCardsView.Tool] {
        [
            .init(id: "convert", title: String(localized: "Convert & Combine"),
                  detail: String(localized: "Convert audio, pull out frames, or combine images into a GIF, WebP, PDF, CBZ or video."),
                  symbol: "square.stack.3d.down.right", tint: .cyan) {
                showingConvertImporter = true
            },
            .init(id: "tags", title: String(localized: "Edit Tags"),
                  detail: String(localized: "Tag films and whole seasons at once — artwork, chapters and TMDb lookup."),
                  symbol: "tag", tint: .orange) {
                #if os(macOS)
                openWindow(id: "tag-editor")
                #else
                showingMetadata = true
                #endif
            },
            .init(id: "live", title: String(localized: "Live Photos"),
                  detail: String(localized: "Make Live Photos from videos and animations, or turn them back."),
                  symbol: "livephoto", tint: .yellow) {
                showingLivePhotos = true
            },
            .init(id: "swf", title: String(localized: "Flash Movies"),
                  detail: String(localized: "Play and record SWF movies and games in up to 4K, sound included."),
                  symbol: "play.rectangle.on.rectangle", tint: .pink) {
                #if os(macOS)
                openWindow(id: "swf-player")
                #else
                showingSWF = true
                #endif
            },
        ]
    }

    private var emptyStateView: some View {
        ScrollView {
            VStack(spacing: 24) {
                ToolCardsView(tools: tools)
                emptyTasksMessage
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
        .scrollContentBackground(.hidden)
    }

    private var emptyTasksMessage: some View {
        ContentUnavailableView {
            Label("No Tasks", systemImage: "checklist")
        } description: {
            Text("Create a task to define rules for optimizing your photos, videos, and PDFs. Each task has its own filter rules, quality settings, and source configuration.")
        } actions: {
            Button {
                showingNewTask = true
            } label: {
                Label("Create Your First Task", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
        }
        .background(.clear)
    }

    // MARK: - Task List

    /// Finished one-off shortcut jobs (QA round 2, bug 2): grouped under a
    /// "Shortcut History" section with a Clear button instead of cluttering
    /// the main task list as dead, never-runnable-again rows.
    private var shortcutHistoryJobs: [TaskDefinition] {
        appState.taskDefinitions.filter { task in
            guard task.isOneOffShortcutJob, !appState.isTaskRunning(task.id) else { return false }
            switch appState.shortcutJobActivities[task.id]?.state {
            case .completed, .failed:
                return true
            case .queued, .running, .resumable:
                // A resumable job is still live work (it resumes on the next
                // foreground) — keep it in the main list, not history.
                return false
            case nil:
                // No activity record (board bounded out): a finished run
                // means it's history; a never-run job stays in the main list
                // (it's still queued or awaiting its run).
                return task.lastRunDate != nil
            }
        }
    }

    private var taskListContent: some View {
        let historyJobs = shortcutHistoryJobs
        let historyIDs = Set(historyJobs.map(\.id))
        let activeTasks = appState.taskDefinitions.filter { !historyIDs.contains($0.id) }
        return GeometryReader { geometry in
            ScrollView {
                LazyVStack(spacing: 12) {
                    ToolCardsView(tools: tools)
                        .padding(.bottom, 8)

                    HStack {
                        // On the ocean, dark in either appearance.
                        Text("Tasks")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.7))
                        Spacer()
                    }

                    // Task rows - tappable to open preview
                    ForEach(activeTasks) { task in
                    TaskRowView(
                        task: task,
                        status: appState.taskStatus(for: task.id),
                        shortcutActivity: appState.shortcutJobActivities[task.id],
                        results: appState.taskCompletedResults[task.id] ?? [],
                        onRun: { runTask(task) },
                        onPause: { pauseTask(task) },
                        onCancel: { cancelTask(task) },
                        onEdit: { editingTask = task },
                        onShowHistory: {
                            runHistoryTaskId = task.id
                            showingRunHistory = true
                        }
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        // Only allow preview when task is not active
                        let status = appState.taskStatus(for: task.id)
                        switch status {
                        case .idle, .completed, .failed:
                            previewingTask = task
                        case .scanning, .running, .paused:
                            break  // Ignore tap when task is active
                        }
                    }
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .contextMenu {
                        Button(role: .destructive) {
                            appState.deleteTask(task)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }

                    // Shortcut history: finished one-off Optimize Media jobs.
                    if !historyJobs.isEmpty {
                        HStack {
                            Text("Shortcut History")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.7))
                            Spacer()
                            Button("Clear") {
                                clearShortcutHistory(historyJobs)
                            }
                            .font(.subheadline)
                        }
                        .padding(.top, 8)

                        ForEach(historyJobs) { job in
                            ShortcutHistoryRowView(
                                job: job,
                                activity: appState.shortcutJobActivities[job.id]
                            )
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                            .contextMenu {
                                Button(role: .destructive) {
                                    clearShortcutHistory([job])
                                } label: {
                                    Label("Remove", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .frame(minWidth: geometry.size.width, minHeight: geometry.size.height, alignment: .top)
            }
            .scrollContentBackground(.hidden)
            #if os(iOS)
            .simultaneousGesture(
                SpatialTapGesture(coordinateSpace: .global)
                    .onEnded { event in
                        let location = event.location
                        #if DEBUG
                        print("🎯 Tap detected at: \(location)")
                        #endif
                        onBackgroundTap?(location)
                    }
            )
            #endif
        }
    }

    // MARK: - Actions

    private func clearOptimizationHistory() {
        Task {
            do {
                let store = OptimizedAssetStore(modelContainer: modelContext.container)
                try await store.clearAllRecords()
                #if DEBUG
                print("✅ Cleared optimization history - tasks can now re-process files")
                #endif
            } catch {
                #if DEBUG
                print("❌ Failed to clear optimization history: \(error)")
                #endif
            }
        }
    }

    /// Remove finished one-off shortcut jobs (history rows). Their staged
    /// bytes — already delivered or failed — go with them via deleteTask's
    /// bookmark cleanup + the janitor sweep.
    private func clearShortcutHistory(_ jobs: [TaskDefinition]) {
        for job in jobs {
            appState.deleteTask(job)
            ShortcutJobActivityBoard.shared.remove(jobID: job.id)
            if let folder = OneOffShortcutJobFactory.stagingFolder(for: job.id) {
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }

    private func runTask(_ task: TaskDefinition, preSelection: TaskPreviewSelection? = nil) {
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
            await startTaskExecution(task, preSelection: preSelection)
            #if os(macOS)
            if nice != 0 { setpriority(PRIO_PROCESS, 0, 0) }
            #endif
        }
    }

    private func pauseTask(_ task: TaskDefinition) {
        appState.pauseOptimization()
    }

    private func cancelTask(_ task: TaskDefinition) {
        appState.cancelOptimization()
    }

    private func startTaskExecution(_ task: TaskDefinition, preSelection: TaskPreviewSelection? = nil) async {
        // Startup run-condition gate. We check before we spin up services or
        // touch the store so a blocked task can be set to paused cheaply.
        if case .blocked(let reason) = await MainActor.run(body: {
            RunConditions.shared.evaluate(task: task, settings: appState.settings)
        }) {
            await pauseForCondition(task: task, reason: reason, startingFresh: true)
            return
        }

        let photosService = PhotosService()
        let store = OptimizedAssetStore(modelContainer: modelContext.container)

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
                    preSelectedFiles: preSelectedFiles
                )
            } else {
                // Photos Library task execution
                let preSelectedPhotos: [MediaAsset]?
                if case .photos(let assets) = preSelection { preSelectedPhotos = assets } else { preSelectedPhotos = nil }
                try await executePhotosLibraryTask(
                    task,
                    photosService: photosService,
                    store: store,
                    preSelectedAssets: preSelectedPhotos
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
                appState.isOptimizing = false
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
        preSelectedAssets: [MediaAsset]? = nil
    ) async throws {
        let settings = task.optimizationConfig.toOptimizationSettings()

        // Check for cancellation before starting scan
        guard appState.isOptimizing else {
            await MainActor.run {
                appState.setTaskStatus(.idle, for: task.id)
            }
            return
        }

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
                progressCallback: { found, _ in
                    Task { @MainActor in
                        if appState.isOptimizing {
                            appState.setTaskStatus(.scanning(found: found), for: task.id)
                        }
                    }
                }
            )

            guard appState.isOptimizing else {
                await MainActor.run {
                    appState.setTaskStatus(.idle, for: task.id)
                }
                return
            }

            filteredAssets = assets.filter { task.mediaTypeFilter.matches($0) }
        }

        if filteredAssets.isEmpty {
            await MainActor.run {
                appState.setTaskStatus(.completed(summary: .empty), for: task.id)
            }
            return
        }

        // Resolve per-task backup folder (replaces the former global backupService).
        // Service is nil when backup is off or the bookmark can't be resolved.
        let backupContext = try? await resolveTaskBackup(task: task)
        let backupService = backupContext?.service
        defer {
            if let context = backupContext, context.needsRelease {
                context.folderURL.stopAccessingSecurityScopedResource()
            }
        }
        // Replacing a Photos asset discards the original, so a task that asked for a
        // backup must not run without one (e.g. the NAS share is unreachable).
        if task.optimizationConfig.createBackup && backupService == nil {
            throw BackupServiceError.accessDenied
        }

        let totalBytes = filteredAssets.reduce(Int64(0)) { $0 + $1.fileSize }
        await MainActor.run {
            appState.startOptimization(
                taskId: task.id,
                totalItems: filteredAssets.count,
                totalBytes: totalBytes
            )
        }

        let imageOptimizer = ImageOptimizer()
        let videoOptimizer = VideoOptimizer()

        for asset in filteredAssets {
            guard appState.isOptimizing else { break }

            if case .blocked(let reason) = await MainActor.run(body: {
                RunConditions.shared.evaluate(task: task, settings: appState.settings)
            }) {
                await pauseForCondition(task: task, reason: reason)
                break
            }

            await MainActor.run {
                appState.updateCurrentItemProgress(
                    assetId: asset.id,
                    fileName: asset.fileName,
                    phase: .loading,
                    progress: 0
                )
            }

            do {
                #if DEBUG
                print("🔄 Starting optimization: \(asset.fileName) (\(asset.formattedFileSize))")
                #endif
                let result = try await optimizeAsset(
                    asset,
                    task: task,
                    photosService: photosService,
                    imageOptimizer: imageOptimizer,
                    videoOptimizer: videoOptimizer,
                    backupService: backupService,
                    store: store,
                    settings: settings
                )

                await MainActor.run {
                    appState.addCompletedResult(result, for: task.id)
                    appState.completeCurrentItem(bytesProcessed: asset.fileSize, success: result.success)
                }

                if result.success {
                    #if DEBUG
                    print("✅ Completed optimization: \(asset.fileName) - Saved \(result.formattedSavings)")
                    #endif

                    // Track successful optimization for app review prompting
                    AppStoreRatingManager.shared.incrementSignificantActionCount()
                } else {
                    #if DEBUG
                    print("❌ Optimization failed: \(asset.fileName) - \(result.errorMessage ?? "Unknown error")")
                    #endif
                }
            } catch {
                #if DEBUG
                print("❌ Exception during optimization of \(asset.fileName): \(error.localizedDescription)")
                if let nsError = error as NSError? {
                    print("   Error domain: \(nsError.domain), code: \(nsError.code)")
                    print("   User info: \(nsError.userInfo)")
                }
                #endif

                let failedResult = OptimizationResult.failure(
                    assetIdentifier: asset.id,
                    fileName: asset.fileName,
                    resourceType: asset.resourceType,
                    originalSize: asset.fileSize,
                    error: error.localizedDescription
                )

                await MainActor.run {
                    appState.addCompletedResult(failedResult, for: task.id)
                    appState.completeCurrentItem(bytesProcessed: asset.fileSize, success: false)
                }
            }
        }

        await MainActor.run {
            appState.finishOptimization()
            completedTaskId = task.id
            showingCompletion = true

            // Request review if appropriate (after successful optimizations)
            AppStoreRatingManager.shared.requestReviewIfAppropriate()
        }

        // Persist run record
        await persistRunRecord(task: task, store: store)
    }

    // MARK: - Folder Task Execution

    private func executeFolderTask(
        _ task: TaskDefinition,
        bookmark: Data?,
        options: FolderSourceOptions,
        store: OptimizedAssetStore,
        preSelectedFiles: [FileAsset]? = nil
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
        let settings = task.optimizationConfig.toOptimizationSettings()

        // Backup is per-task: we no longer auto-enable it just because a global backup
        // folder is configured. Forcing it on caused the "file too large for backup"
        // failure to take out optimizations on tasks that never asked for backup.
        // If you want backup for a folder task, tick the box in the task editor.

        // Check for cancellation before starting scan
        guard appState.isOptimizing else {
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
        guard appState.isOptimizing else {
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
        let backupContext = try? await resolveTaskBackup(task: task)
        let backupService = backupContext?.service
        if task.optimizationConfig.createBackup && backupService == nil {
            #if DEBUG
            print("⚠️ Task asked for backup but couldn't resolve its backup folder — proceeding without backup")
            #endif
        }
        defer {
            // Only release the backup security scope when we resolved it (and actually
            // started access). Nil backupContext → nothing to release.
            if let context = backupContext, context.needsRelease {
                context.folderURL.stopAccessingSecurityScopedResource()
            }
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
            guard appState.isOptimizing else { break }

            // Run-condition gate: environment may have changed mid-run (power
            // unplugged, Low Data Mode toggled, Low Power Mode kicked in). Pause
            // the task with a human-readable reason and break out — the user can
            // resume from the task row or menu bar once conditions are back.
            if case .blocked(let reason) = await MainActor.run(body: {
                RunConditions.shared.evaluate(task: task, settings: appState.settings)
            }) {
                await pauseForCondition(task: task, reason: reason)
                break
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
                    progressCallback: { progress in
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
                if result.success {
                    try await store.recordOptimization(
                        assetIdentifier: fileAsset.url.path,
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
            completedTaskId = task.id
            showingCompletion = true

            // Request review if appropriate
            AppStoreRatingManager.shared.requestReviewIfAppropriate()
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
            appState.isOptimizing = false
            appState.runningTaskId = nil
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
    /// Returns nil when backup is disabled or the bookmark can't be resolved (caller
    /// treats that as "no backup"). Never throws into the optimization path —
    /// everything falls back to nil on failure so the run can continue without backup.
    private func resolveTaskBackup(task: TaskDefinition) async throws -> BackupContext? {
        guard task.optimizationConfig.createBackup else { return nil }
        guard let bookmarkKeyData = task.optimizationConfig.backupFolderBookmark,
              let bookmarkKey = String(data: bookmarkKeyData, encoding: .utf8),
              let bookmarkData = FolderService.loadBookmarkFromKeychain(forKey: bookmarkKey) else {
            return nil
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
            return nil
        }

        let started = url.startAccessingSecurityScopedResource()
        return BackupContext(
            folderURL: url,
            service: BackupService(backupFolder: url),
            needsRelease: started
        )
    }

    private func optimizeAsset(
        _ asset: MediaAsset,
        task: TaskDefinition,
        photosService: PhotosService,
        imageOptimizer: ImageOptimizer,
        videoOptimizer: VideoOptimizer,
        backupService: BackupService?,
        store: OptimizedAssetStore,
        settings: OptimizationSettings
    ) async throws -> OptimizationResult {
        let originalSize = asset.fileSize
        var backupPath: String?

        if asset.isImage {
            await MainActor.run {
                appState.updateCurrentItemProgress(
                    assetId: asset.id, fileName: asset.fileName,
                    phase: .loading, progress: 0.1
                )
            }

            let (data, _) = try await photosService.requestImageData(for: asset.phAsset)

            // A failed backup leaves the original in Photos untouched.
            if let backupService {
                guard let backupURL = await backupService.backupImage(
                    data: data, fileName: asset.fileName, creationDate: asset.creationDate
                ) else {
                    throw BackupServiceError.writeFailed
                }
                backupPath = backupURL.path
            }

            await MainActor.run {
                appState.updateCurrentItemProgress(
                    assetId: asset.id, fileName: asset.fileName,
                    phase: .compressing, progress: 0.3
                )
            }

            // Coerced, because this replaces an asset in the photo library
            // rather than writing a file: see `forPhotosLibrary`.
            let optimizedData = try await imageOptimizer.optimizeImage(
                data: data, sourceType: asset.resourceType, settings: settings.forPhotosLibrary
            )

            // Only replace if optimized version is smaller
            if Int64(optimizedData.count) < originalSize {
                await MainActor.run {
                    appState.updateCurrentItemProgress(
                        assetId: asset.id, fileName: asset.fileName,
                        phase: .saving, progress: 0.7
                    )
                }

                try await photosService.replaceAsset(asset.phAsset, withImageData: optimizedData)

                try await store.recordOptimization(
                    assetIdentifier: asset.id,
                    originalSize: originalSize,
                    optimizedSize: Int64(optimizedData.count),
                    compressionType: asset.resourceType,
                    backupPath: backupPath
                )

                return OptimizationResult(
                    assetIdentifier: asset.id, fileName: asset.fileName,
                    resourceType: asset.resourceType,
                    originalSize: originalSize, optimizedSize: Int64(optimizedData.count),
                    backupPath: backupPath
                )
            } else {
                // Optimized version is larger - consider already optimized
                #if DEBUG
                print("⚠️ \(asset.fileName): Optimized size (\(ByteCountFormatter.string(fromByteCount: Int64(optimizedData.count), countStyle: .file))) >= original (\(ByteCountFormatter.string(fromByteCount: originalSize, countStyle: .file))), skipping")
                #endif

                try await store.recordOptimization(
                    assetIdentifier: asset.id,
                    originalSize: originalSize,
                    optimizedSize: originalSize,  // No change
                    compressionType: asset.resourceType,
                    backupPath: nil
                )

                return OptimizationResult(
                    assetIdentifier: asset.id, fileName: asset.fileName,
                    resourceType: asset.resourceType,
                    originalSize: originalSize, optimizedSize: originalSize,  // No savings
                    backupPath: nil
                )
            }

        } else if asset.isVideo {
            await MainActor.run {
                appState.updateCurrentItemProgress(
                    assetId: asset.id, fileName: asset.fileName,
                    phase: .loading, progress: 0.1
                )
            }

            let videoURL = try await photosService.requestVideoURL(for: asset.phAsset)

            if let backupService {
                guard let backupURL = await backupService.backupVideo(
                    at: videoURL, creationDate: asset.creationDate
                ) else {
                    throw BackupServiceError.writeFailed
                }
                backupPath = backupURL.path
            }

            await MainActor.run {
                appState.updateCurrentItemProgress(
                    assetId: asset.id, fileName: asset.fileName,
                    phase: .encoding, progress: 0.2
                )
            }

            let outputDirectory = FileManager.default.temporaryDirectory
            let optimizedURL = try await videoOptimizer.optimizeVideo(
                at: videoURL, settings: settings, outputDirectory: outputDirectory,
                progressCallback: { progress in
                    Task { @MainActor in
                        appState.updateCurrentItemProgress(
                            assetId: asset.id, fileName: asset.fileName,
                            phase: .encoding, progress: 0.2 + progress * 0.6
                        )
                    }
                }
            )

            let optimizedAttributes = try FileManager.default.attributesOfItem(atPath: optimizedURL.path)
            let optimizedSize = optimizedAttributes[.size] as? Int64 ?? 0

            // Only replace if optimized version is smaller
            if optimizedSize < originalSize {
                await MainActor.run {
                    appState.updateCurrentItemProgress(
                        assetId: asset.id, fileName: asset.fileName,
                        phase: .saving, progress: 0.9
                    )
                }

                try await photosService.replaceAsset(asset.phAsset, withVideoURL: optimizedURL)
                try? FileManager.default.removeItem(at: optimizedURL)

                try await store.recordOptimization(
                    assetIdentifier: asset.id, originalSize: originalSize,
                    optimizedSize: optimizedSize, compressionType: .video, backupPath: backupPath
                )

                return OptimizationResult(
                    assetIdentifier: asset.id, fileName: asset.fileName,
                    resourceType: .video, originalSize: originalSize,
                    optimizedSize: optimizedSize, backupPath: backupPath
                )
            } else {
                // Optimized version is larger - consider already optimized
                #if DEBUG
                print("⚠️ \(asset.fileName): Optimized size (\(ByteCountFormatter.string(fromByteCount: optimizedSize, countStyle: .file))) >= original (\(ByteCountFormatter.string(fromByteCount: originalSize, countStyle: .file))), skipping")
                #endif

                try? FileManager.default.removeItem(at: optimizedURL)

                try await store.recordOptimization(
                    assetIdentifier: asset.id, originalSize: originalSize,
                    optimizedSize: originalSize,  // No change
                    compressionType: .video, backupPath: nil
                )

                return OptimizationResult(
                    assetIdentifier: asset.id, fileName: asset.fileName,
                    resourceType: .video, originalSize: originalSize,
                    optimizedSize: originalSize,  // No savings
                    backupPath: nil
                )
            }
        }

        throw NSError(domain: "Sami", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Unsupported asset type")])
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

// MARK: - Shortcut History Row

/// Compact row for a finished one-off Optimize Media job (QA round 2,
/// bug 2): result, where the outputs went, and a jump to them in Files.
struct ShortcutHistoryRowView: View {
    let job: TaskDefinition
    let activity: ShortcutJobActivity?

    private var failed: Bool { activity?.state == .failed }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(failed ? .red : .green)
                Text(job.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer()
                if let when = activity?.updatedAt ?? job.lastRunDate {
                    Text(when, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            // Output destination / failure reason (bug 3d: the job detail
            // must say where the files went).
            if let detail = activity?.detail ?? job.lastRunSummary.map({ String(localized: "\($0.formattedSavings) saved") }) {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(failed ? .red : .secondary)
                    .lineLimit(3)
            }

            if (activity?.deliveredToFiles ?? 0) > 0 {
                Button {
                    Self.openOptimizedFolder()
                } label: {
                    Label("Show in Files", systemImage: "folder")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    /// Jump to Documents/Optimized — visible in the Files app thanks to
    /// UIFileSharingEnabled + LSSupportsOpeningDocumentsInPlace.
    @MainActor
    static func openOptimizedFolder() {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let folder = documents.appendingPathComponent(OutputDeliveryService.optimizedFolderName, isDirectory: true)
        #if os(iOS)
        var components = URLComponents(url: folder, resolvingAgainstBaseURL: false)
        components?.scheme = "shareddocuments"
        if let url = components?.url {
            UIApplication.shared.open(url)
        }
        #elseif os(macOS)
        NSWorkspace.shared.open(folder)
        #endif
    }
}

// MARK: - Task Row View

struct TaskRowView: View {
    let task: TaskDefinition
    let status: TaskStatus
    /// Shortcut-initiated background activity (continued-processing encode
    /// or staged one-off), if any. Rendered only while the in-app pipeline
    /// is idle for this task — these jobs run outside AppState's run loop.
    var shortcutActivity: ShortcutJobActivity? = nil
    let results: [OptimizationResult]
    let onRun: () -> Void
    let onPause: () -> Void
    let onCancel: () -> Void
    let onEdit: () -> Void
    var onShowHistory: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(task.name)
                            .font(.headline)
                        statusBadge
                    }

                    if let description = task.description, !description.isEmpty {
                        Text(description)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Image(systemName: task.sourceType.icon)
                    .foregroundStyle(.secondary)
                    .font(.caption)
            }

            // Filters
            filterSummaryRow

            // Inline progress
            if case .running(let progress) = status {
                DualProgressIndicator(progress: progress)
                // Live activity feed — lets the user watch successes/failures scroll by
                // with reasons, which is the only way to understand failure clusters.
                if !results.isEmpty {
                    LiveActivityFeed(results: results)
                }
            }

            if case .scanning(let found) = status {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Scanning... \(found) items found")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // Shortcut-initiated background activity (continued-processing
            // encode with the system pill, or a staged one-off awaiting its
            // run). Only while the in-app pipeline is idle for this task, so
            // the two progress UIs never stack. Completed activities are
            // omitted: the runner stamps lastRunSummary, so the standard
            // "Last:" row below already covers them.
            if status == .idle, let activity = shortcutActivity, activity.state != .completed {
                shortcutActivityRow(activity)
            }

            if case .completed(let summary) = status {
                completedSummaryView(summary)
            }

            if case .failed(let error) = status {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
            }

            // Last run (tappable to show history)
            if status == .idle, let lastRun = task.lastRunDate {
                Button {
                    onShowHistory?()
                } label: {
                    if let summary = task.lastRunSummary {
                        HStack(spacing: 8) {
                            Text("Last: \(lastRun, style: .relative) ago")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            Text("•")
                                .foregroundStyle(.tertiary)
                            Text("\(summary.successfulOptimizations) items, \(summary.formattedSavings) saved")
                                .font(.caption2)
                                .foregroundStyle(.green)
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    } else {
                        HStack(spacing: 8) {
                            Text("Last: \(lastRun, style: .relative) ago")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .buttonStyle(.plain)
            }

            // Actions
            actionButtons
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    /// Status line for a job started from Shortcuts. Running encodes show a
    /// live bar mirroring the system progress pill; queued one-offs explain
    /// when they run; failures surface the reason.
    @ViewBuilder
    private func shortcutActivityRow(_ activity: ShortcutJobActivity) -> some View {
        switch activity.state {
        case .running:
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Label("Optimizing in background", systemImage: "bolt.badge.clock")
                        .font(.caption)
                        .foregroundStyle(.green)
                    Spacer()
                    Text("\(Int((activity.progressFraction * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: activity.progressFraction)
                    .controlSize(.small)
                if let detail = activity.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        case .queued:
            Label(activity.detail ?? "Queued from Shortcuts", systemImage: "clock")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .resumable:
            // Continued task expired mid-encode (backgrounding/locking the
            // device). Resumes automatically on this foreground pass.
            Label(activity.detail ?? "Paused — resuming…", systemImage: "pause.circle")
                .font(.caption)
                .foregroundStyle(.orange)
                .lineLimit(2)
        case .failed:
            Label(activity.detail ?? "Background optimization failed", systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(2)
        case .completed:
            EmptyView()
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch status {
        case .idle:
            if task.automationRules?.isAutomated == true {
                Label("Auto", systemImage: "bolt.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.orange.opacity(0.15), in: Capsule())
            } else if !task.isEnabled {
                Text("Disabled")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
            }
        case .scanning:
            Label("Scanning", systemImage: "magnifyingglass")
                .font(.caption2)
                .foregroundStyle(.blue)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.blue.opacity(0.15), in: Capsule())
        case .running:
            Label("Running", systemImage: "bolt.fill")
                .font(.caption2)
                .foregroundStyle(.green)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.green.opacity(0.15), in: Capsule())
        case .paused:
            Label("Paused", systemImage: "pause.fill")
                .font(.caption2)
                .foregroundStyle(.yellow)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.yellow.opacity(0.15), in: Capsule())
        case .completed:
            Label("Done", systemImage: "checkmark.circle.fill")
                .font(.caption2)
                .foregroundStyle(.green)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.green.opacity(0.15), in: Capsule())
        case .failed:
            Label("Failed", systemImage: "xmark.circle.fill")
                .font(.caption2)
                .foregroundStyle(.red)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.red.opacity(0.15), in: Capsule())
        }
    }

    private var filterSummaryRow: some View {
        HStack(spacing: 12) {
            let types = [
                task.mediaTypeFilter.includePhotos ? String(localized: "Photos") : nil,
                task.mediaTypeFilter.includeVideos ? String(localized: "Videos") : nil,
                task.mediaTypeFilter.includePDFs ? "PDFs" : nil,
            ].compactMap { $0 }

            if !types.isEmpty {
                Label(types.joined(separator: ", "), systemImage: "photo.on.rectangle.angled")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if !task.albumRules.isEmpty {
                let includeCount = task.albumRules.filter { $0.ruleType == .include }.count
                let excludeCount = task.albumRules.filter { $0.ruleType == .exclude }.count
                if includeCount > 0 {
                    Label("\(includeCount) included", systemImage: "folder.badge.plus")
                        .font(.caption2)
                        .foregroundStyle(.green)
                }
                if excludeCount > 0 {
                    Label("\(excludeCount) excluded", systemImage: "folder.badge.minus")
                        .font(.caption2)
                        .foregroundStyle(.red)
                }
            }

            Label(
                task.mediaTypeFilter.olderThan.isImmediate ? String(localized: "Any age") : task.mediaTypeFilter.olderThan.localizedName,
                systemImage: "calendar"
            )
                .font(.caption2)
                .foregroundStyle(.secondary)

            if case .localFolder(_, let options) = task.sourceType, options.watchForChanges {
                Label("Watching", systemImage: "eye")
                    .font(.caption2)
                    .foregroundStyle(.blue)
            }

            if task.mediaTypeFilter.includeVideos {
                Label(task.optimizationConfig.videoCodec.rawValue, systemImage: task.optimizationConfig.videoCodec.icon)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func completedSummaryView(_ summary: OptimizationSummary) -> some View {
        HStack(spacing: 16) {
            Label("\(summary.successfulOptimizations) optimized", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)

            if summary.failedOptimizations > 0 {
                Label("\(summary.failedOptimizations) failed", systemImage: "xmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Spacer()

            Text("\(summary.formattedSavings) saved")
                .font(.caption.bold())
                .foregroundStyle(.green)
        }
        .padding(10)
        .background(.green.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }

    private var actionButtons: some View {
        HStack {
            switch status {
            case .idle, .completed, .failed:
                Button { onRun() } label: {
                    Label("Run", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .foregroundStyle(.white)

            case .running:
                Button { onPause() } label: {
                    Label("Pause", systemImage: "pause.fill")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(role: .destructive) { onCancel() } label: {
                    Label("Cancel", systemImage: "xmark")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

            case .paused:
                Button { onRun() } label: {
                    Label("Resume", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .foregroundStyle(.white)

                Button(role: .destructive) { onCancel() } label: {
                    Label("Cancel", systemImage: "xmark")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

            case .scanning:
                Button(role: .destructive) { onCancel() } label: {
                    Label("Cancel", systemImage: "xmark")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Button { onEdit() } label: {
                Label("Edit", systemImage: "pencil")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!isTaskIdle)

            Spacer()
        }
    }

    // Helper to check if task is in an editable state
    private var isTaskIdle: Bool {
        switch status {
        case .idle, .completed, .failed:
            return true
        case .scanning, .running, .paused:
            return false
        }
    }
}

// MARK: - Statistics Sheet

struct StatisticsSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var statistics: OptimizationStatistics?
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    VStack(spacing: 16) {
                        ProgressView()
                            .controlSize(.large)
                        Text("Loading statistics...")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let stats = statistics, stats.totalOptimized > 0 {
                    List {
                        Section("Overview") {
                            StatRow(label: String(localized: "Total Optimized"), value: "\(stats.totalOptimized) items")
                            StatRow(label: String(localized: "Total Savings"), value: stats.formattedSavings, valueColor: .green)
                            if stats.totalOriginalSize > 0 {
                                StatRow(label: String(localized: "Compression Ratio"), value: "\(Int(stats.savingsPercentage))%")
                                StatRow(label: String(localized: "Original Size"), value: ByteCountFormatter.string(fromByteCount: stats.totalOriginalSize, countStyle: .file))
                                StatRow(label: String(localized: "Optimized Size"), value: ByteCountFormatter.string(fromByteCount: stats.totalOptimizedSize, countStyle: .file))
                            }
                        }

                        if !stats.countByType.isEmpty {
                            Section("By Type") {
                                ForEach(stats.countByType.sorted(by: { $0.value > $1.value }), id: \.key) { type, count in
                                    StatRow(label: type, value: "\(count) items")
                                }
                            }
                        }
                    }
                } else {
                    ContentUnavailableView {
                        Label("No Statistics Yet", systemImage: "chart.bar.xaxis")
                    } description: {
                        Text("Run some optimization tasks to see your statistics here.\n\nYou'll see total savings, compression ratios, and breakdowns by media type.")
                    } actions: {
                        Button("Done") {
                            dismiss()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            .navigationTitle("Statistics")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { await loadStatistics() }
            // Another device's totals arriving while the sheet is open.
            .onReceive(NotificationCenter.default.publisher(for: .cloudStatsDidUpdate)) { _ in
                Task { await loadStatistics() }
            }
        }
    }

    private func loadStatistics() async {
        do {
            let store = OptimizedAssetStore(modelContainer: modelContext.container)
            statistics = try await store.getStatistics()
        } catch {
            statistics = nil
        }
        isLoading = false
    }
}

// MARK: - Deletion Queue Review View

struct DeletionQueueReviewView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @State private var assets: [MediaAsset] = []
    @State private var isLoading = true
    @State private var selectedAssets: Set<String> = []
    @State private var showingDeleteConfirmation = false
    @State private var showingRestoreConfirmation = false
    @State private var isProcessing = false
    @State private var thumbnails: [String: Image] = [:]

    private let photosService = PhotosService()

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("Loading deletion queue...")
                } else if assets.isEmpty {
                    ContentUnavailableView(
                        "Queue Empty",
                        systemImage: "checkmark.circle",
                        description: Text("No original files pending review. After optimization, replaced originals appear here for batch deletion.")
                    )
                } else {
                    queueContent
                }
            }
            .navigationTitle("Deletion Queue")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }

                if !assets.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Button {
                                selectedAssets = Set(assets.map { $0.id })
                            } label: {
                                Label("Select All", systemImage: "checkmark.circle")
                            }

                            Button {
                                selectedAssets.removeAll()
                            } label: {
                                Label("Deselect All", systemImage: "circle")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
            }
            .alert("Delete Originals", isPresented: $showingDeleteConfirmation) {
                Button("Delete \(selectedAssets.count) Items", role: .destructive) {
                    deleteSelectedAssets()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Permanently delete \(selectedAssets.count) original files? This cannot be undone. Make sure you're satisfied with the optimized versions.")
            }
            .alert("Restore Originals", isPresented: $showingRestoreConfirmation) {
                Button("Restore \(selectedAssets.count) Items") {
                    restoreSelectedAssets()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Remove \(selectedAssets.count) items from the deletion queue? They will remain in your library.")
            }
            .task {
                await loadAssets()
            }
        }
    }

    // MARK: - Queue Content

    private var queueContent: some View {
        VStack(spacing: 0) {
            // Header stats
            VStack(spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(assets.count) originals pending review")
                            .font(.headline)
                        Text(formattedTotalSize)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if !selectedAssets.isEmpty {
                        Text("\(selectedAssets.count) selected")
                            .font(.caption)
                            .foregroundStyle(.blue)
                    }
                }

                if !selectedAssets.isEmpty {
                    HStack(spacing: 12) {
                        Button(role: .destructive) {
                            showingDeleteConfirmation = true
                        } label: {
                            Label("Delete Selected", systemImage: "trash")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .controlSize(.small)
                        .disabled(isProcessing)

                        Button {
                            showingRestoreConfirmation = true
                        } label: {
                            Label("Restore Selected", systemImage: "arrow.uturn.backward")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isProcessing)

                        Spacer()
                    }
                }
            }
            .padding()
            .background(.bar)

            // Asset grid
            ScrollView {
                LazyVGrid(columns: [
                    GridItem(.adaptive(minimum: 100, maximum: 150), spacing: 4)
                ], spacing: 4) {
                    ForEach(assets) { asset in
                        DeletionQueueAssetCell(
                            asset: asset,
                            thumbnail: thumbnails[asset.id],
                            isSelected: selectedAssets.contains(asset.id),
                            onTap: {
                                toggleSelection(asset.id)
                            }
                        )
                        .task {
                            await loadThumbnail(for: asset)
                        }
                    }
                }
                .padding(4)
            }

            if isProcessing {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Processing...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding()
                .frame(maxWidth: .infinity)
                .background(.bar)
            }
        }
    }

    // MARK: - Helpers

    private var formattedTotalSize: String {
        let total = assets.reduce(Int64(0)) { $0 + $1.fileSize }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }

    private func toggleSelection(_ id: String) {
        if selectedAssets.contains(id) {
            selectedAssets.remove(id)
        } else {
            selectedAssets.insert(id)
        }
    }

    private func loadAssets() async {
        let fetched = await photosService.fetchDeletionQueueAssets()
        await MainActor.run {
            assets = fetched
            isLoading = false
        }
    }

    private func loadThumbnail(for asset: MediaAsset) async {
        guard thumbnails[asset.id] == nil else { return }
        if let platformImage = await photosService.requestThumbnail(for: asset.phAsset, size: CGSize(width: 200, height: 200)) {
            await MainActor.run {
                #if os(iOS)
                thumbnails[asset.id] = Image(uiImage: platformImage)
                #else
                thumbnails[asset.id] = Image(nsImage: platformImage)
                #endif
            }
        }
    }

    private func deleteSelectedAssets() {
        let toDelete = assets.filter { selectedAssets.contains($0.id) }.map { $0.phAsset }
        isProcessing = true

        Task {
            do {
                try await photosService.permanentlyDeleteAssets(toDelete)
                await MainActor.run {
                    assets.removeAll { selectedAssets.contains($0.id) }
                    selectedAssets.removeAll()
                    isProcessing = false
                }
            } catch {
                await MainActor.run {
                    isProcessing = false
                }
            }
        }
    }

    private func restoreSelectedAssets() {
        let toRestore = assets.filter { selectedAssets.contains($0.id) }
        isProcessing = true

        Task {
            let store = OptimizedAssetStore(modelContainer: modelContext.container)
            var restoredCount = 0
            var noBackupCount = 0

            for asset in toRestore {
                do {
                    // Try to get optimization record with backup path
                    let record = try await store.getOptimizationRecord(for: asset.id)

                    if let backupPath = record?.backupPath, FileManager.default.fileExists(atPath: backupPath) {
                        // Previously this check enforced that the backup path lived inside
                        // the global backup folder. With per-task backup folders there is
                        // no single authoritative parent to compare against; the backup
                        // path is trusted because it was written by the same app into a
                        // security-scoped location chosen by the user at task-creation time.
                        let backupURL = URL(fileURLWithPath: backupPath).standardizedFileURL

                        #if DEBUG
                        print("📦 Restoring \(asset.fileName) from backup: \(backupPath)")
                        #endif

                        if asset.isImage {
                            let backupData = try Data(contentsOf: backupURL, options: .mappedIfSafe)
                            try await photosService.replaceAsset(asset.phAsset, withImageData: backupData)
                            #if DEBUG
                            print("✅ Restored image: \(asset.fileName)")
                            #endif
                        } else if asset.isVideo {
                            try await photosService.replaceAsset(asset.phAsset, withVideoURL: backupURL)
                            #if DEBUG
                            print("✅ Restored video: \(asset.fileName)")
                            #endif
                        }

                        // Remove optimization record
                        try await store.removeOptimizationRecord(for: asset.id)
                        restoredCount += 1
                    } else {
                        #if DEBUG
                        print("⚠️ No backup found for \(asset.fileName), just removing from queue")
                        #endif
                        noBackupCount += 1
                    }

                    // Remove from deletion queue regardless
                    try await photosService.removeAssetsFromDeletionQueue([asset.phAsset])

                } catch {
                    #if DEBUG
                    print("❌ Failed to restore \(asset.fileName): \(error.localizedDescription)")
                    #endif
                }
            }

            await MainActor.run {
                assets.removeAll { selectedAssets.contains($0.id) }
                selectedAssets.removeAll()
                isProcessing = false

                #if DEBUG
                if restoredCount > 0 {
                    print("✅ Restored \(restoredCount) asset(s) from backup")
                }
                if noBackupCount > 0 {
                    print("⚠️ \(noBackupCount) asset(s) had no backup (optimized version kept)")
                }
                #endif
            }
        }
    }
}

// MARK: - Deletion Queue Asset Cell

private struct DeletionQueueAssetCell: View {
    let asset: MediaAsset
    let thumbnail: Image?
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            ZStack(alignment: .topTrailing) {
                // Thumbnail
                Group {
                    if let thumbnail {
                        thumbnail
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    } else {
                        Rectangle()
                            .fill(.quaternary)
                            .overlay {
                                Image(systemName: asset.resourceType.icon)
                                    .foregroundStyle(.secondary)
                            }
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 100, maxHeight: 100)
                .clipped()

                // Selection indicator
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? .blue : .white)
                    .shadow(color: .black.opacity(0.5), radius: 2)
                    .padding(6)

                // File size label
                VStack {
                    Spacer()
                    HStack {
                        Text(asset.formattedFileSize)
                            .font(.caption2)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                        Spacer()
                    }
                    .padding(4)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(isSelected ? .blue : .clear, lineWidth: 2)
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Preview

#Preview {
    TaskListView()
        .environment(AppState())
}
