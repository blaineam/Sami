import AppIntents
import SwiftUI
import SwiftData
import Photos

// MARK: - App Shortcuts Provider

struct SamiShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RunTaskIntent(),
            phrases: [
                "Run \(.applicationName) task",
                "Optimize photos with \(.applicationName)",
                "Compress photos in \(.applicationName)"
            ],
            shortTitle: "Run Task",
            systemImageName: "play.circle.fill"
        )
        AppShortcut(
            intent: OptimizeMediaOnTheFlyIntent(),
            phrases: [
                "Optimize media with \(.applicationName)",
                "Shrink files with \(.applicationName)"
            ],
            shortTitle: "Optimize Media",
            systemImageName: "arrow.down.right.and.arrow.up.left"
        )
    }
}

// MARK: - Task Entity for Shortcuts

struct TaskEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Task")
    }

    static var defaultQuery = TaskQuery()

    var id: String
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }

    var name: String
    var taskDefinition: TaskDefinition
}

struct TaskQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [TaskEntity] {
        let tasks = SamiIntentServices.jobStore.loadAll()
        return tasks
            .filter { identifiers.contains($0.id.uuidString) }
            .map { TaskEntity(id: $0.id.uuidString, name: $0.name, taskDefinition: $0) }
    }

    @MainActor
    func suggestedEntities() async throws -> [TaskEntity] {
        let tasks = SamiIntentServices.jobStore.loadAll().filter { $0.isEnabled }
        return tasks.map { TaskEntity(id: $0.id.uuidString, name: $0.name, taskDefinition: $0) }
    }

    func defaultResult() async -> TaskEntity? {
        try? await suggestedEntities().first
    }
}

// MARK: - Run Task Intent

struct RunTaskIntent: AppIntent {
    static var title: LocalizedStringResource = "Run Sami Task"
    static var description = IntentDescription("Run a configured optimization task from Sami")

    @Parameter(title: "Task")
    var task: TaskEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Run \(\.$task)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        guard let taskEntity = task else {
            return .result(value: "No task selected", dialog: "Please select a task to run")
        }

        let taskDef = taskEntity.taskDefinition

        // Only support Photos Library tasks for now (folder tasks need UI)
        guard case .photosLibrary = taskDef.sourceType else {
            return .result(
                value: "Task type not supported in Shortcuts",
                dialog: "This task requires the Sami app to run. Only Photos Library tasks can be run from Shortcuts."
            )
        }

        // Queue the task for background processing and return immediately
        // Don't fetch assets here - that happens in the app to avoid timeout
        await MainActor.run {
            ShortcutTaskQueue.shared.enqueueTask(
                taskId: taskDef.id,
                taskName: taskDef.name,
                estimatedItemCount: 0  // Unknown until app processes it
            )
        }

        // Schedule background task to process it
        #if os(iOS)
        BackgroundTaskService.scheduleBackgroundOptimization(requiresExternalPower: false)
        #endif

        let message = "Queued '\(taskDef.name)' for processing. Task will run when the app is active or in background."

        return .result(
            value: message,
            dialog: IntentDialog(stringLiteral: message)
        )
    }
}
