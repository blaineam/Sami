import SwiftUI
import SwiftData

/// View for displaying optimization results for a specific task
/// (Legacy queue functionality is now integrated into TaskRunnerView)
struct OptimizationQueueView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        NavigationStack {
            Group {
                if let taskId = appState.runningTaskId,
                   let results = appState.taskCompletedResults[taskId], !results.isEmpty {
                    resultsList(results: results)
                } else {
                    EmptyQueueView()
                }
            }
            .navigationTitle("Optimization Results")
        }
    }

    private func resultsList(results: [OptimizationResult]) -> some View {
        List {
            // Summary
            Section {
                let totalSaved = results.reduce(Int64(0)) { $0 + $1.bytesSaved }
                let successCount = results.filter(\.success).count

                HStack(spacing: 20) {
                    StatisticsCard(
                        title: "Completed",
                        value: "\(successCount) items",
                        icon: "checkmark.circle.fill"
                    )

                    StatisticsCard(
                        title: "Space Saved",
                        value: ByteCountFormatter.string(fromByteCount: totalSaved, countStyle: .file),
                        icon: "arrow.down.circle.fill",
                        trendColor: .green
                    )
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }

            // Results
            Section("Results (\(results.count))") {
                ForEach(results) { result in
                    CompletedItemRow(result: result)
                }
            }

            // Failed items
            let failed = results.filter { !$0.success }
            if !failed.isEmpty {
                Section("Failed (\(failed.count))") {
                    ForEach(failed) { result in
                        CompletedItemRow(result: result)
                    }
                }
            }
        }
    }
}

// MARK: - Supporting Views

struct EmptyQueueView: View {
    var body: some View {
        ContentUnavailableView {
            Label("No Results", systemImage: "list.bullet")
        } description: {
            Text("Run a task to see optimization results here.")
        }
    }
}

struct QueueItemRow: View {
    let asset: MediaAsset

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: asset.resourceType.icon)
                .foregroundStyle(.secondary)
                .frame(width: 30)

            VStack(alignment: .leading, spacing: 2) {
                Text(asset.fileName)
                    .font(.subheadline)
                    .lineLimit(1)

                Text(asset.formattedFileSize)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Text(asset.resourceType.rawValue)
                .font(.caption2)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.quaternary, in: Capsule())
        }
    }
}

struct CompletedItemRow: View {
    let result: OptimizationResult

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: result.success ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(result.success ? .green : .red)
                .frame(width: 30)

            VStack(alignment: .leading, spacing: 2) {
                Text(result.fileName)
                    .font(.subheadline)
                    .lineLimit(1)

                if result.success {
                    Text("\(result.formattedOriginalSize) → \(result.formattedOptimizedSize)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(result.errorMessage ?? "Failed")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Spacer()

            if result.success {
                Text("-\(result.formattedSavings)")
                    .font(.caption.bold())
                    .foregroundStyle(.green)
            }
        }
    }
}

// MARK: - Preview

#Preview {
    OptimizationQueueView()
        .environment(AppState())
}
