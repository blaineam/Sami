import SwiftUI
import SwiftData

#if os(iOS)
import BackgroundTasks
#endif

@main
struct SamiApp: App {
    @State private var appState = AppState()

    var sharedModelContainer: ModelContainer = {
        let schema = Schema([
            OptimizedAssetRecord.self,
            TaskRunRecord.self,
        ])
        let modelConfiguration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)

        do {
            return try ModelContainer(for: schema, configurations: [modelConfiguration])
        } catch {
            fatalError("Could not create ModelContainer: \(error)")
        }
    }()

    init() {
        #if os(iOS)
        registerBackgroundTasks()
        #endif

        // Track app launch for review prompts
        AppStoreRatingManager.shared.incrementLaunchCount()
    }

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environment(appState)
                .task {
                    // Restore watchers for tasks with watchForChanges enabled.
                    await MainActor.run {
                        appState.syncWatchedFolders()
                    }
                }
        }
        .modelContainer(sharedModelContainer)

        #if os(macOS)
        Window("Preview", id: "preview") {
            if let asset = appState.previewAsset {
                OptimizationPreviewView(asset: asset)
                    .environment(appState)
            } else {
                ContentUnavailableView(
                    "No Preview Selected",
                    systemImage: "eye.slash",
                    description: Text("Select an asset from a task to preview optimization.")
                )
            }
        }
        .modelContainer(sharedModelContainer)
        #endif
    }

    #if os(iOS)
    private func registerBackgroundTasks() {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: "com.blainemiller.sami.optimize",
            using: nil
        ) { task in
            self.handleBackgroundOptimization(task: task as! BGProcessingTask)
        }

        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: "com.blainemiller.sami.refresh",
            using: nil
        ) { task in
            self.handleAppRefresh(task: task as! BGAppRefreshTask)
        }
    }

    private func handleBackgroundOptimization(task: BGProcessingTask) {
        task.expirationHandler = {
            task.setTaskCompleted(success: false)
        }

        Task {
            do {
                // Background optimization logic will be implemented in BackgroundTaskService
                let service = BackgroundTaskService(modelContainer: sharedModelContainer)
                try await service.performBackgroundOptimization()
                task.setTaskCompleted(success: true)
            } catch {
                task.setTaskCompleted(success: false)
            }

            // Reschedule for next run
            scheduleBackgroundOptimization()
        }
    }

    private func handleAppRefresh(task: BGAppRefreshTask) {
        task.expirationHandler = {
            task.setTaskCompleted(success: false)
        }

        Task {
            // Quick refresh to update asset counts
            task.setTaskCompleted(success: true)
            scheduleAppRefresh()
        }
    }

    func scheduleBackgroundOptimization() {
        let request = BGProcessingTaskRequest(identifier: "com.blainemiller.sami.optimize")
        request.requiresNetworkConnectivity = false
        request.requiresExternalPower = true

        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            #if DEBUG
            print("Failed to schedule background optimization: \(error)")
            #endif
        }
    }

    func scheduleAppRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: "com.blainemiller.sami.refresh")
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60) // 15 minutes

        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            #if DEBUG
            print("Failed to schedule app refresh: \(error)")
            #endif
        }
    }
    #endif
}
