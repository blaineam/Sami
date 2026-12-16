import SwiftUI

/// Shown after a task completes optimization, summarizing results
struct TaskCompletionView: View {
    let summary: OptimizationSummary
    let results: [OptimizationResult]
    let sourceType: TaskSourceType
    /// Items left alone because the free monthly allowance ran out. Zero for everyone entitled.
    var skippedForLimit = 0
    @State private var showingPaywall = false
    let onShowDeletionQueue: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    // Hero stat
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 48))
                            .foregroundStyle(.green)

                        Text("Optimization Complete")
                            .font(.title2.bold())

                        if summary.totalSavings > 0 {
                            Text("\(summary.formattedSavings) saved")
                                .font(.title.bold())
                                .foregroundStyle(.green)
                                .accessibilityIdentifier("completion.saved")
                        }
                    }
                    .padding(.top, 20)

                    // Stats grid
                    LazyVGrid(columns: [
                        GridItem(.flexible()),
                        GridItem(.flexible())
                    ], spacing: 12) {
                        // Card labels are disambiguated: two cards used to both read
                        // "Optimized" — one showing an item count and one showing a byte
                        // size — which read as "optimized count is larger than original
                        // size" at a glance.
                        StatCard(
                            label: "Successful",
                            value: "\(summary.successfulOptimizations)",
                            icon: "checkmark.circle.fill",
                            color: .green
                        )

                        if summary.failedOptimizations > 0 {
                            StatCard(
                                label: "Failed",
                                value: "\(summary.failedOptimizations)",
                                icon: "xmark.circle.fill",
                                color: .red
                            )
                        }

                        StatCard(
                            label: "Original Size",
                            value: ByteCountFormatter.string(fromByteCount: summary.totalOriginalSize, countStyle: .file),
                            icon: "arrow.up.doc",
                            color: .secondary
                        )

                        StatCard(
                            label: "Optimized Size",
                            value: ByteCountFormatter.string(fromByteCount: summary.totalOptimizedSize, countStyle: .file),
                            icon: "arrow.down.doc",
                            color: .blue
                        )

                        if summary.totalOriginalSize > 0 {
                            StatCard(
                                label: "Compression",
                                value: "\(Int(summary.savingsPercentage))%",
                                icon: "gauge.with.dots.needle.33percent",
                                color: .orange
                            )
                        }

                        if summary.duration > 0 {
                            StatCard(
                                label: "Duration",
                                value: formattedDuration(summary.duration),
                                icon: "clock",
                                color: .purple
                            )
                        }
                    }
                    .padding(.horizontal)

                    if skippedForLimit > 0 {
                        VStack(spacing: 10) {
                            Label(SamiSuite.itemLimitNote(skipped: skippedForLimit), systemImage: "gauge.with.dots.needle.100percent")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("completion.itemLimit")
                            Button(String(localized: "See options")) { showingPaywall = true }
                                .buttonStyle(.borderedProminent)
                                .accessibilityIdentifier("completion.seeOptions")
                        }
                        .padding(.horizontal)
                    }

                    // Failed items
                    let failedResults = results.filter { !$0.success }
                    if !failedResults.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Failed Items")
                                .font(.headline)
                                .padding(.horizontal)

                            ForEach(failedResults, id: \.assetIdentifier) { result in
                                HStack {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.red)
                                        .font(.caption)

                                    Text(result.fileName)
                                        .font(.subheadline)
                                        .lineLimit(1)

                                    Spacer()

                                    if let error = result.errorMessage {
                                        Text(error)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.horizontal)
                                .padding(.vertical, 4)
                            }
                        }
                    }

                    // Action buttons (context-specific)
                    VStack(spacing: 12) {
                        // Photos Library specific actions
                        if case .photosLibrary = sourceType {
                            Button {
                                onShowDeletionQueue()
                            } label: {
                                Label("Review Deletion Queue", systemImage: "trash.circle")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)

                            #if os(iOS)
                            Button {
                                if let url = URL(string: "photos-redirect://") {
                                    UIApplication.shared.open(url)
                                }
                            } label: {
                                Label("Open Photos App", systemImage: "photo.on.rectangle.angled")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                            #endif
                        }

                        // Local Folder specific actions
                        if case .localFolder = sourceType {
                            Text("Files have been optimized in place")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.vertical, 8)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 20)
                }
            }
            .sheet(isPresented: $showingPaywall) { SamiPaywallSheet() }
            .task {
                // The batch hit the limit: show the options once the results are on screen.
                guard skippedForLimit > 0 else { return }
                try? await Task.sleep(for: .milliseconds(700))
                showingPaywall = true
            }
            .navigationTitle("Results")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { onDismiss() }
                        .accessibilityIdentifier("completion.done")
                }
            }
        }
    }

    private func formattedDuration(_ interval: TimeInterval) -> String {
        let minutes = Int(interval) / 60
        let seconds = Int(interval) % 60
        if minutes > 0 {
            return "\(minutes)m \(seconds)s"
        }
        return "\(seconds)s"
    }
}

// MARK: - Stat Card

private struct StatCard: View {
    let label: String
    let value: String
    let icon: String
    let color: Color

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)

            Text(value)
                .font(.headline.monospacedDigit())
                .accessibilityIdentifier("completion.\(label)")

            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }
}
