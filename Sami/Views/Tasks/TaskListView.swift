import SwiftUI
import MillerSuite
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
    @State private var showingBackupBrowser = false
    @State private var showingCompletion = false
    @State private var showingSettings = false
    @State private var showingPlans = false
    @ObservedObject private var suite = SamiSuite.shared
    @State private var showingMetadata = false
    @State private var showingLivePhotos = false
    @State private var showingSWF = false
    @State private var showingConvertImporter = false
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    @State private var completedTaskId: UUID?

    /// The task whose run history is open. One value rather than a flag and
    /// an id: set together, the sheet read the id before it was there and
    /// opened with nothing in it, so the history could not be reached.
    @State private var runHistoryTask: TaskDefinition?

    // Preview navigation
    @State private var previewingTask: TaskDefinition?

    // iOS background tap handler for shark attacks
    #if os(iOS)
    var onBackgroundTap: ((CGPoint) -> Void)? = nil
    #endif

    private var plansPlacement: ToolbarItemPlacement {
        #if os(iOS)
        .topBarLeading
        #else
        .primaryAction
        #endif
    }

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
                ToolbarItem(placement: plansPlacement) {
                    SuitePlansButton(owned: suite.isPro || SamiScreenshotMode.isActive, colors: [.teal, .blue], still: appState.isOptimizing) {
                        showingPlans = true
                    }
                }
                // Without the system's glass, which washes the gem out and clips its tile.
                .sharedBackgroundVisibility(.hidden)
                ToolbarItemGroup(placement: .primaryAction) {
                    Menu {
                        Button {
                            showingSettings = true
                        } label: {
                            Label("Settings", systemImage: "gearshape")
                        }
                        .keyboardShortcut(",", modifiers: .command)
                        .accessibilityIdentifier("menu.settings")

                        Divider()

                        Button {
                            showingStatistics = true
                        } label: {
                            Label("Statistics", systemImage: "chart.bar")
                        }
                        .accessibilityIdentifier("menu.statistics")

                        Button {
                            showingDeletionQueue = true
                        } label: {
                            Label("Review Queue", systemImage: "tray.full")
                        }
                        .accessibilityIdentifier("menu.reviewQueue")

                        Button {
                            showingBackupBrowser = true
                        } label: {
                            Label("Browse Backups", systemImage: "externaldrive")
                        }
                        .accessibilityIdentifier("menu.browseBackups")

                        Divider()

                        Button(role: .destructive) {
                            clearOptimizationHistory()
                        } label: {
                            Label("Clear History", systemImage: "trash")
                        }
                        .accessibilityIdentifier("menu.clearHistory")
                    } label: {
                        Label("Menu", systemImage: "ellipsis.circle")
                    }
                    .accessibilityIdentifier("toolbar.menu")

                    Button {
                        showingNewTask = true
                    } label: {
                        Label("New Task", systemImage: "plus")
                    }
                    .accessibilityIdentifier("toolbar.newTask")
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
            .sheet(isPresented: $showingPlans) { SamiPaywallSheet() }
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
            .sheet(isPresented: $showingBackupBrowser) {
                BackupBrowserView()
                    #if os(macOS)
                    .frame(minWidth: 720, minHeight: 520)
                    #endif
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
            .sheet(item: $runHistoryTask) { task in
                RunHistoryView(taskId: task.id, taskName: task.name)
                    // A Mac sheet sizes to its content's ideal size, and a
                    // List's is next to nothing: the runs were not drawn.
                    #if os(macOS)
                    .frame(minWidth: 500, minHeight: 400)
                    #endif
            }
            .sheet(isPresented: $showingCompletion) {
                if let taskId = completedTaskId,
                   case .completed(let summary) = appState.taskStatus(for: taskId),
                   let task = appState.taskDefinitions.first(where: { $0.id == taskId }) {
                    TaskCompletionView(
                        summary: summary,
                        results: appState.taskCompletedResults[taskId] ?? [],
                        sourceType: task.sourceType,
                        skippedForLimit: appState.itemLimitSkipped[taskId] ?? 0,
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
                if appState.showDeletionQueueRequest {
                    appState.showDeletionQueueRequest = false
                    showingDeletionQueue = true
                }
                pruneFinishedShortcutJobs()
                checkForQueuedTasks()
                checkForWatchedFolderTriggers()
                routeLaunchScreen()
            }
            .onChange(of: appState.pendingWatchedTaskTriggers.count) { _, _ in
                checkForWatchedFolderTriggers()
            }
            .onChange(of: appState.completionToPresent) { _, taskID in
                guard let taskID else { return }
                completedTaskId = taskID
                showingCompletion = true
                appState.completionToPresent = nil
            }
            .onChange(of: appState.showDeletionQueueRequest) { _, requested in
                guard requested else { return }
                appState.showDeletionQueueRequest = false
                showingDeletionQueue = true
            }
            .onChange(of: showingCompletion) { _, showing in
                if !showing, !appState.isOptimizing { PlansOffer.center.calmMoment() }
            }
            .onChange(of: appState.isOptimizing) { _, isOptimizing in
                if isOptimizing { PlansOffer.center.startedSomething() }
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
                    if !isHostingUnitTests && !SamiUITestMode.isActive {
                        ContinuedOptimizationRunner.resumePausedJobs()
                    }
                    #endif
                    pruneFinishedShortcutJobs()
                    checkForQueuedTasks()
                    // Anything the schedule says is due runs now that Sami
                    // is open — including videos a background run left.
                    appState.automationScheduler?.checkNow()
                }
                #if os(iOS)
                if phase == .background {
                    BackgroundRunner.schedule(
                        tasks: appState.taskDefinitions, settings: appState.settings)
                }
                #endif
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
        // The executor owns the policy (never on top of a running task), so a
        // trigger runs whether or not this view is on screen.
        appState.executor?.drainTriggers()
    }

    // MARK: - Empty State

    /// Open the screen this launch asked for: the App Store screenshot
    /// capture's scene, or a UI test's.
    ///
    /// The capture's scenes are the app's own screens over the simulator's own
    /// photo library, which the capture seeds before launching — the savings
    /// and the before/after in a shot are what Sami actually did to those
    /// pictures, not a mock-up of it.
    private func routeLaunchScreen() {
        guard let route = LaunchRoute.requested else { return }
        // A moment for the list to settle, so the sheet animates over a drawn
        // screen rather than an empty one.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            open(route)
        }
    }

    private func open(_ route: LaunchRoute) {
        switch route {
        case .preview:
            previewingTask = appState.taskDefinitions.first
        case .tags:
            showingMetadata = true
        case .quickTask:
            openQuickTaskForLaunch()
        case .livePhotos:
            showingLivePhotos = true
        case .editFirstTask:
            // The schedule lives on the last step of a task's own editor,
            // which is where someone actually sets it.
            editingTask = appState.taskDefinitions.first
        case .history:
            runHistoryTask = appState.taskDefinitions.first
        case .statistics:
            showingStatistics = true
        case .flashPlayer:
            #if os(macOS)
            openWindow(id: "swf-player")
            #else
            showingSWF = true
            #endif
        case .backups:
            showingBackupBrowser = true
        case .settings:
            showingSettings = true
        case .deletionQueue:
            showingDeletionQueue = true
        case .newTask:
            showingNewTask = true
        case .error:
            // Only a UI test asks for this route.
            appState.showError("The folder could not be read.")
        }
    }

    private func openQuickTaskForLaunch() {
        if SamiScreenshotMode.isActive {
            let files = SamiScreenshotMode.demoFiles
            if !files.isEmpty {
                _ = appState.beginQuickTask(copying: files, named: String(localized: "Holiday photos"))
            }
            return
        }
        #if DEBUG
        Task { @MainActor in
            await SamiUITestMode.timedFixtures?.value
            _ = appState.beginQuickTask(
                copying: SamiUITestMode.Fixtures.quickTaskFiles, named: String(localized: "Quick Task"))
        }
        #endif
    }

    private var tools: [ToolCardsView.Tool] {
        [
            .init(id: "convert", title: String(localized: "Convert & Combine"),
                  detail: String(localized: "Convert audio, pull out frames, or combine images into a GIF, WebP, PDF, CBZ or video."),
                  symbol: "square.stack.3d.down.right", tint: .cyan, feature: .conversionTools) {
                showingConvertImporter = true
            },
            .init(id: "tags", title: String(localized: "Edit Tags"),
                  detail: String(localized: "Tag films and whole seasons at once — artwork, chapters and TMDb lookup."),
                  symbol: "tag", tint: .pink, feature: .tagEditor) {
                #if os(macOS)
                openWindow(id: "tag-editor")
                #else
                showingMetadata = true
                #endif
            },
            .init(id: "live", title: String(localized: "Live Photos"),
                  detail: String(localized: "Make Live Photos from videos and animations, or turn them back."),
                  symbol: "livephoto", tint: .teal, feature: .livePhotoStudio) {
                showingLivePhotos = true
            },
            .init(id: "swf", title: String(localized: "Flash Movies"),
                  detail: String(localized: "Play and record SWF movies and games in up to 4K, sound included."),
                  symbol: "play.rectangle.on.rectangle", tint: .pink, feature: .swfStudio) {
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
            .accessibilityIdentifier("taskList.createFirst")
        }
        .background(.clear)
        // The screen behind is dark in both appearances.
        .environment(\.colorScheme, .dark)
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
                        onResume: { resumeTask(task) },
                        isPausing: appState.runningTaskId == task.id && appState.isPausing,
                        onCancel: { cancelTask(task) },
                        onEdit: { editingTask = task },
                        onShowHistory: {
                            runHistoryTask = task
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
                            .accessibilityIdentifier("shortcutHistory.clear")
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
        appState.executor?.run(task, preSelection: preSelection, origin: .user)
    }

    private func pauseTask(_ task: TaskDefinition) {
        appState.pauseOptimization()
    }

    /// A run paused by Pause picks up where it stopped. One paused by a run
    /// condition has already ended, so it is run again.
    private func resumeTask(_ task: TaskDefinition) {
        if appState.runningTaskId == task.id {
            appState.resumeOptimization()
        } else {
            runTask(task)
        }
    }

    private func cancelTask(_ task: TaskDefinition) {
        appState.cancelOptimization()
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
                    .accessibilityIdentifier("shortcutHistory.row.\(job.name)")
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
    /// Carries a paused run on. Nil falls back to `onRun`.
    var onResume: (() -> Void)? = nil
    /// Pause was pressed and the item in flight is still finishing.
    var isPausing = false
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
                            .accessibilityIdentifier("taskRow.\(task.name)")
                        statusBadge
                            .accessibilityIdentifier("taskRow.\(task.name).status")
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
                .accessibilityIdentifier("taskRow.\(task.name).history")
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
            // A key, not a String: a ternary of literals would infer String
            // and skip localization.
            let title: LocalizedStringKey = isPausing ? "Pausing…" : "Paused"
            Label(title, systemImage: "pause.fill")
                .font(.caption2)
                .foregroundStyle(.indigo)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.indigo.opacity(0.15), in: Capsule())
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
                .accessibilityIdentifier("taskRow.\(task.name).saved")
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
                .accessibilityIdentifier("taskRow.\(task.name).run")
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .foregroundStyle(.white)

            case .running:
                Button { onPause() } label: {
                    Label("Pause", systemImage: "pause.fill")
                }
                .accessibilityIdentifier("taskRow.\(task.name).pause")
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(role: .destructive) { onCancel() } label: {
                    Label("Cancel", systemImage: "xmark")
                }
                .accessibilityIdentifier("taskRow.\(task.name).cancel")
                .buttonStyle(.bordered)
                .controlSize(.small)

            case .paused:
                Button { (onResume ?? onRun)() } label: {
                    Label("Resume", systemImage: "play.fill")
                }
                .accessibilityIdentifier("taskRow.\(task.name).resume")
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .foregroundStyle(.white)

                Button(role: .destructive) { onCancel() } label: {
                    Label("Cancel", systemImage: "xmark")
                }
                .accessibilityIdentifier("taskRow.\(task.name).cancel")
                .buttonStyle(.bordered)
                .controlSize(.small)

            case .scanning:
                Button(role: .destructive) { onCancel() } label: {
                    Label("Cancel", systemImage: "xmark")
                }
                .accessibilityIdentifier("taskRow.\(task.name).cancel")
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Button { onEdit() } label: {
                Label("Edit", systemImage: "pencil")
            }
            .accessibilityIdentifier("taskRow.\(task.name).edit")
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

// MARK: - Preview

#Preview {
    TaskListView()
        .environment(AppState())
}
