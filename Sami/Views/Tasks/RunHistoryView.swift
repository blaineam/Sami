import SwiftUI
import SwiftData

/// Shows past optimization runs for a specific task
struct RunHistoryView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    let taskId: UUID
    let taskName: String

    @State private var runs: [TaskRunRecord] = []
    @State private var isLoading = true
    @State private var selectedRun: TaskRunRecord?

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("Loading history...")
                } else if runs.isEmpty {
                    ContentUnavailableView(
                        "No Run History",
                        systemImage: "clock",
                        description: Text("Run this task to see optimization history here.")
                    )
                } else {
                    runList
                }
            }
            .navigationTitle("Run History")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $selectedRun) { run in
                RunDetailView(run: run)
                    #if os(macOS)
                    .frame(minWidth: 500, minHeight: 400)
                    #endif
            }
            .task {
                await loadHistory()
            }
        }
    }

    private var runList: some View {
        List {
            Section {
                Text(taskName)
                    .font(.headline)
                Text("\(runs.count) past runs")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("history.count")
            }

            Section("Runs") {
                ForEach(runs) { run in
                    Button {
                        selectedRun = run
                    } label: {
                        RunHistoryRow(run: run)
                    }
                    .foregroundStyle(.primary)
                    .accessibilityIdentifier("history.row")
                }
            }
        }
    }

    /// Fetched in this view's own (main) context, so the records stay valid
    /// while the list shows them. They used to come from a store actor's
    /// context, which went away when the fetch returned, and reading a row's
    /// date then crashed the app.
    private func loadHistory() async {
        let taskId = taskId
        let descriptor = FetchDescriptor<TaskRunRecord>(
            predicate: #Predicate { $0.taskId == taskId },
            sortBy: [SortDescriptor(\.runDate, order: .reverse)]
        )
        runs = (try? modelContext.fetch(descriptor)) ?? []
        isLoading = false
    }
}

// MARK: - Run History Row

private struct RunHistoryRow: View {
    let run: TaskRunRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(run.runDate, style: .date)
                    .font(.subheadline.weight(.medium))
                Text(run.runDate, style: .time)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            HStack(spacing: 16) {
                Label("\(run.successfulOptimizations) items", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)

                if run.failedOptimizations > 0 {
                    Label("\(run.failedOptimizations) failed", systemImage: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                if run.totalSavings > 0 {
                    Text("\(run.formattedSavings) saved")
                        .font(.caption.bold())
                        .foregroundStyle(.green)
                }

                Spacer()

                Text(run.formattedDuration)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Run Detail View

private struct RunDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    let run: TaskRunRecord

    var body: some View {
        NavigationStack {
            let summary = OptimizationSummary(
                totalAssets: run.totalAssets,
                successfulOptimizations: run.successfulOptimizations,
                failedOptimizations: run.failedOptimizations,
                totalOriginalSize: run.totalOriginalSize,
                totalOptimizedSize: run.totalOptimizedSize,
                duration: run.duration
            )
            let results = decodeResults()
            // Look up task to get source type, default to photosLibrary for old runs
            let sourceType = appState.taskDefinitions.first(where: { $0.id == run.taskId })?.sourceType ?? .photosLibrary

            TaskCompletionView(
                summary: summary,
                results: results,
                sourceType: sourceType,
                onShowDeletionQueue: { dismiss() },
                onDismiss: { dismiss() }
            )
        }
    }

    private func decodeResults() -> [OptimizationResult] {
        guard let data = run.resultsData,
              let codable = try? JSONDecoder().decode([CodableOptimizationResult].self, from: data) else {
            return []
        }
        return codable.map { $0.toOptimizationResult() }
    }
}

