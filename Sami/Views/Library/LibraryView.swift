import SwiftUI
import SwiftData
import Photos

#if os(macOS)
import AppKit
#endif

/// Sort options for the asset list
enum AssetSortOption: String, CaseIterable, Identifiable {
    case dateOldest = "Date (Oldest)"
    case dateNewest = "Date (Newest)"
    case sizeLargest = "Size (Largest)"
    case sizeSmallest = "Size (Smallest)"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .dateOldest, .dateNewest: return "calendar"
        case .sizeLargest, .sizeSmallest: return "arrow.up.arrow.down"
        }
    }
}

/// Main library view for scanning and displaying optimizable assets
struct LibraryView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext

    @State private var assets: [MediaAsset] = []
    @State private var manualReviewAssets: [MediaAsset] = []
    @State private var isScanning = false
    @State private var scanProgress: ScanProgress?
    @State private var selectedAssets: Set<String> = []
    @State private var showingAnalysis = false
    @State private var showingPreview = false
    @State private var previewAsset: MediaAsset?
    @State private var sortOption: AssetSortOption = .sizeLargest
    @State private var selectionMode: GridSelectionMode = .preview
    @State private var showManualReview = false

    var body: some View {
        NavigationStack {
            Group {
                if appState.photoLibraryAuthorizationStatus != .authorized {
                    AuthorizationRequiredView()
                } else if isScanning {
                    ScanningProgressView(progress: scanProgress)
                } else if assets.isEmpty && manualReviewAssets.isEmpty {
                    EmptyLibraryView(onScan: scanLibrary)
                } else {
                    gridContentView
                }
            }
            .navigationTitle("Library")
            .toolbar { toolbarContent }
            .sheet(isPresented: $showingAnalysis) {
                if let results = appState.analysisResults {
                    AnalysisResultsView(results: results)
                }
            }
            .sheet(isPresented: $showingPreview) {
                if let asset = previewAsset {
                    ComparisonPreviewView(asset: asset)
                }
            }
        }
    }

    // MARK: - Grid Content View

    @ViewBuilder
    private var gridContentView: some View {
        VStack(spacing: 0) {
            // Header with stats and controls
            gridHeader

            // Grid view
            MediaGridView(
                assets: showManualReview ? sortedManualReviewAssets : sortedAssets,
                selectedAssets: $selectedAssets,
                selectionMode: selectionMode,
                onTapAsset: handleAssetTap
            )
        }
    }

    private var gridHeader: some View {
        VStack(spacing: 8) {
            // Stats row
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(showManualReview ? String(localized: "Manual Review") : String(localized: "Ready to Optimize"))
                        .font(.headline)
                    Text("\(currentAssets.count) items • \(formattedTotalSize(currentAssets))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                // Selection mode toggle
                Picker("Mode", selection: $selectionMode) {
                    ForEach(GridSelectionMode.allCases) { mode in
                        Label(mode.rawValue, systemImage: mode.icon)
                            .tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 160)
            }

            // Manual review toggle if available
            if !manualReviewAssets.isEmpty {
                HStack {
                    Toggle(isOn: $showManualReview) {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                            Text("Show Manual Review (\(manualReviewAssets.count))")
                                .font(.caption)
                        }
                    }
                    .toggleStyle(.button)
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Spacer()

                    // Sort menu
                    Menu {
                        ForEach(AssetSortOption.allCases) { option in
                            Button {
                                sortOption = option
                            } label: {
                                HStack {
                                    Text(option.rawValue)
                                    if sortOption == option {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        Label(sortOption.rawValue, systemImage: sortOption.icon)
                            .font(.caption)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            // Selection actions bar (when in selection mode with selections)
            if selectionMode == .selection && !selectedAssets.isEmpty {
                selectionActionsBar
            }
        }
        .padding()
        .background(.bar)
    }

    private var selectionActionsBar: some View {
        HStack {
            Text("\(selectedAssets.count) selected")
                .font(.subheadline.weight(.medium))

            Spacer()

            Button("Select All") {
                selectAll()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button("Clear") {
                selectedAssets.removeAll()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                analyzeSelected()
            } label: {
                Label("Analyze", systemImage: "chart.bar")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                optimizeSelected()
            } label: {
                Label("Optimize", systemImage: "bolt.fill")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.top, 8)
    }

    private var currentAssets: [MediaAsset] {
        showManualReview ? sortedManualReviewAssets : sortedAssets
    }

    // MARK: - Toolbar Content

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            if !assets.isEmpty {
                Menu {
                    Button("Scan Library", systemImage: "arrow.clockwise") {
                        scanLibrary()
                    }

                    Button("Analyze All", systemImage: "chart.bar") {
                        analyzeAll()
                    }

                    Divider()

                    if selectionMode == .selection {
                        Button("Select All", systemImage: "checkmark.circle") {
                            selectAll()
                        }

                        Button("Deselect All", systemImage: "circle") {
                            selectedAssets.removeAll()
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
    }

    private func handleAssetTap(_ asset: MediaAsset) {
        previewAsset = asset
        showingPreview = true
    }

    // MARK: - Sorted Assets

    private var sortedAssets: [MediaAsset] {
        sortAssets(assets)
    }

    private var sortedManualReviewAssets: [MediaAsset] {
        sortAssets(manualReviewAssets)
    }

    private func sortAssets(_ assets: [MediaAsset]) -> [MediaAsset] {
        switch sortOption {
        case .dateOldest:
            return assets.sorted { ($0.creationDate ?? .distantPast) < ($1.creationDate ?? .distantPast) }
        case .dateNewest:
            return assets.sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
        case .sizeLargest:
            return assets.sorted { $0.fileSize > $1.fileSize }
        case .sizeSmallest:
            return assets.sorted { $0.fileSize < $1.fileSize }
        }
    }

    private func formattedTotalSize(_ assets: [MediaAsset]) -> String {
        let total = assets.reduce(0) { $0 + $1.fileSize }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }

    // MARK: - Actions

    private func scanLibrary() {
        isScanning = true
        scanProgress = ScanProgress(phase: .scanning, found: 0, processed: 0)

        Task {
            do {
                let photosService = PhotosService()
                let store = OptimizedAssetStore(modelContainer: modelContext.container)
                let optimizedIdentifiers = try await store.getOptimizedIdentifiers()

                // Streaming fetch with progress
                let optimizable = try await photosService.fetchOptimizableAssetsWithProgress(
                    settings: appState.settings,
                    optimizedIdentifiers: optimizedIdentifiers
                ) { found, processed in
                    Task { @MainActor in
                        scanProgress = ScanProgress(phase: .scanning, found: found, processed: processed)
                    }
                }

                await MainActor.run {
                    scanProgress = ScanProgress(phase: .loadingManualReview, found: optimizable.count, processed: optimizable.count)
                }

                let manualReview = try await photosService.fetchAssetsForManualReview(
                    settings: appState.settings,
                    optimizedIdentifiers: optimizedIdentifiers
                )

                await MainActor.run {
                    self.assets = optimizable
                    self.manualReviewAssets = manualReview
                    self.isScanning = false
                    self.scanProgress = nil
                }
            } catch {
                await MainActor.run {
                    appState.showError(error.localizedDescription)
                    self.isScanning = false
                    self.scanProgress = nil
                }
            }
        }
    }

    private func selectAll() {
        selectedAssets = Set(assets.map { $0.id })
    }

    private func analyzeAll() {
        selectedAssets = Set(assets.map { $0.id })
        analyzeSelected()
    }

    private func analyzeSelected() {
        guard !selectedAssets.isEmpty else { return }

        let selectedAssetList = assets.filter { selectedAssets.contains($0.id) }
        appState.isAnalyzing = true

        Task {
            // Quick estimation using ratios (no actual optimization)
            var totalCurrentSize: Int64 = 0
            var totalEstimatedSize: Int64 = 0
            var byType: [MediaResourceType: [MediaAsset]] = [:]

            for asset in selectedAssetList {
                totalCurrentSize += asset.fileSize
                byType[asset.resourceType, default: []].append(asset)

                // Quick estimation using compression ratios
                let ratio = estimatedCompressionRatio(for: asset.resourceType)
                totalEstimatedSize += Int64(Double(asset.fileSize) * ratio)
            }

            let typeAnalyses = byType.map { type, assets in
                let currentSize = assets.reduce(0) { $0 + $1.fileSize }
                let ratio = estimatedCompressionRatio(for: type)
                let estimatedSize = Int64(Double(currentSize) * ratio)

                return TypeAnalysis(
                    name: type.rawValue,
                    icon: type.icon,
                    count: assets.count,
                    currentSize: currentSize,
                    estimatedSize: estimatedSize,
                    assets: assets
                )
            }.sorted { $0.currentSize > $1.currentSize }

            await MainActor.run {
                appState.analysisResults = AnalysisResults(
                    totalCount: selectedAssetList.count,
                    currentSize: totalCurrentSize,
                    estimatedSize: totalEstimatedSize,
                    byType: typeAnalyses
                )
                appState.isAnalyzing = false
                showingAnalysis = true
            }
        }
    }

    private func optimizeSelected() {
        // Selected assets will be optimized via the active task's runner
    }

    private func previewAsset(_ asset: MediaAsset) {
        previewAsset = asset
        showingPreview = true
    }

    private func estimatedCompressionRatio(for type: MediaResourceType) -> Double {
        switch type {
        case .raw: return 0.15
        case .jpeg: return 0.7
        case .png: return 0.4
        case .gif: return 0.6
        case .webp: return 0.8
        case .video: return 0.5
        default: return 1.0
        }
    }
}

// MARK: - Scan Progress

struct ScanProgress {
    enum Phase {
        case scanning
        case loadingManualReview
    }

    var phase: Phase
    var found: Int
    var processed: Int
}

// MARK: - Supporting Views

struct AuthorizationRequiredView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        ContentUnavailableView {
            Label("Photo Library Access Required", systemImage: "photo.on.rectangle.angled")
        } description: {
            Text("Sami needs access to your photo library to find and optimize large media files.")
        } actions: {
            Button("Grant Access") {
                Task {
                    await appState.requestPhotoLibraryAccess()
                }
            }
            .buttonStyle(.borderedProminent)

            #if os(iOS)
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            #endif
        }
    }
}

struct ScanningProgressView: View {
    let progress: ScanProgress?

    var body: some View {
        VStack(spacing: 20) {
            ProgressView()
                .scaleEffect(1.5)
                .padding(.bottom, 8)

            VStack(spacing: 8) {
                Text(phaseText)
                    .font(.headline)

                if let progress {
                    Text("\(progress.found) items found")
                        .font(.title2.monospacedDigit().bold())
                        .foregroundStyle(.blue)

                    if progress.processed > 0 {
                        Text("Processed \(progress.processed) assets")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Text("Scanning for large photos and videos that can be optimized...")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
        }
    }

    private var phaseText: String {
        switch progress?.phase {
        case .scanning:
            return String(localized: "Scanning Library...")
        case .loadingManualReview:
            return String(localized: "Loading Manual Review Items...")
        case nil:
            return String(localized: "Starting Scan...")
        }
    }
}

struct EmptyLibraryView: View {
    let onScan: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("No Assets Found", systemImage: "photo.stack")
        } description: {
            Text("Scan your library to find large photos and videos that can be optimized.")
        } actions: {
            Button("Scan Library", systemImage: "magnifyingglass") {
                onScan()
            }
            .buttonStyle(.borderedProminent)
        }
    }
}

// MARK: - Preview

#Preview {
    LibraryView()
        .environment(AppState())
}
