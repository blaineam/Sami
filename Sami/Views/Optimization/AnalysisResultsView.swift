import SwiftUI

/// View displaying analysis results (dry run mode)
struct AnalysisResultsView: View {
    let results: AnalysisResults

    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    var body: some View {
        NavigationStack {
            List {
                // Summary section
                Section {
                    SummaryCard(results: results)
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)

                // Breakdown by type
                Section("By Media Type") {
                    ForEach(results.byType) { typeResult in
                        TypeBreakdownRow(typeResult: typeResult)
                    }
                }

                // Disclaimer
                Section {
                    Text("Estimates are approximate and actual savings may vary based on content.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Analysis Results")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .primaryAction) {
                    Button("Optimize All") {
                        optimizeAll()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private func optimizeAll() {
        // With task-centric flow, analysis results trigger optimization on the active task
        dismiss()
    }
}

// MARK: - Summary Card

struct SummaryCard: View {
    let results: AnalysisResults

    var body: some View {
        VStack(spacing: 20) {
            // Main statistics
            HStack(spacing: 30) {
                VStack(spacing: 4) {
                    Text("\(results.totalCount)")
                        .font(.title.bold())
                    Text("Items")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                VStack(spacing: 4) {
                    Text(results.currentSize.formatted(.byteCount(style: .file)))
                        .font(.title.bold())
                    Text("Current Size")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                VStack(spacing: 4) {
                    Text(results.estimatedSize.formatted(.byteCount(style: .file)))
                        .font(.title.bold())
                    Text("Estimated")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // Savings highlight
            VStack(spacing: 8) {
                Text("Potential Savings")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(results.savings.formatted(.byteCount(style: .file)))
                        .font(.largeTitle.bold())
                        .foregroundStyle(.green)

                    Text("(\(Int(results.savingsPercentage))%)")
                        .font(.title3)
                        .foregroundStyle(.green.opacity(0.8))
                }
            }
            .padding()
            #if os(iOS)
            .glassEffect(.regular.tint(.green))
            #else
            .background(.green.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
            #endif
        }
        .padding()
    }
}

// MARK: - Type Breakdown Row

struct TypeBreakdownRow: View {
    let typeResult: TypeAnalysis

    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            if !typeResult.assets.isEmpty {
                ForEach(typeResult.assets.prefix(10)) { asset in
                    AssetPreviewRow(asset: asset)
                }

                if typeResult.assets.count > 10 {
                    Text("+ \(typeResult.assets.count - 10) more items")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } label: {
            HStack {
                Image(systemName: typeResult.icon)
                    .foregroundStyle(.secondary)
                    .frame(width: 30)

                VStack(alignment: .leading, spacing: 2) {
                    Text(typeResult.name)
                        .font(.subheadline.bold())

                    Text("\(typeResult.count) items • \(typeResult.currentSize.formatted(.byteCount(style: .file)))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text("-\(typeResult.savings.formatted(.byteCount(style: .file)))")
                        .font(.subheadline.bold())
                        .foregroundStyle(.green)

                    let percentage = typeResult.currentSize > 0
                        ? Int(Double(typeResult.savings) / Double(typeResult.currentSize) * 100)
                        : 0
                    Text("\(percentage)% savings")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Asset Preview Row

struct AssetPreviewRow: View {
    let asset: MediaAsset

    var body: some View {
        HStack(spacing: 8) {
            Rectangle()
                .fill(.quaternary)
                .frame(width: 30, height: 30)
                .overlay {
                    Image(systemName: asset.resourceType.icon)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))

            Text(asset.fileName)
                .font(.caption)
                .lineLimit(1)

            Spacer()

            Text(asset.formattedFileSize)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.leading, 30)
    }
}

// MARK: - Preview

#Preview {
    AnalysisResultsView(
        results: AnalysisResults(
            totalCount: 150,
            currentSize: 5_000_000_000,
            estimatedSize: 2_500_000_000,
            byType: [
                TypeAnalysis(
                    name: "RAW",
                    icon: "camera.aperture",
                    count: 50,
                    currentSize: 2_500_000_000,
                    estimatedSize: 500_000_000,
                    assets: []
                ),
                TypeAnalysis(
                    name: "Video",
                    icon: "video",
                    count: 30,
                    currentSize: 1_500_000_000,
                    estimatedSize: 1_000_000_000,
                    assets: []
                ),
                TypeAnalysis(
                    name: "JPEG",
                    icon: "photo",
                    count: 70,
                    currentSize: 1_000_000_000,
                    estimatedSize: 700_000_000,
                    assets: []
                )
            ]
        )
    )
    .environment(AppState())
}
