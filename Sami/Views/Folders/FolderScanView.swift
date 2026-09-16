import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// View for scanning and optimizing files in user-selected folders
struct FolderScanView: View {
    @Environment(AppState.self) private var appState

    @State private var selectedFolderURL: URL?
    @State private var scannedAssets: [FileAsset] = []
    @State private var selectedAssets: Set<UUID> = []
    @State private var isScanning = false
    @State private var isOptimizing = false
    @State private var optimizationProgress: Double = 0
    @State private var showingFolderPicker = false
    @State private var folderAnalysis: AnalysisResults?
    @State private var showingAnalysis = false
    /// Folders the last scan was refused by macOS. Surfaced so a declined prompt is recoverable.
    @State private var deniedFolders: [URL] = []

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !deniedFolders.isEmpty {
                    DeniedFoldersBanner(folders: deniedFolders, onGrant: grantAccess(to:))
                }
            Group {
                if selectedFolderURL == nil {
                    NoFolderSelectedView(onSelectFolder: selectFolder)
                } else if isScanning {
                    ScanningFolderView(url: selectedFolderURL!)
                } else if scannedAssets.isEmpty {
                    EmptyFolderView(
                        url: selectedFolderURL!,
                        onRescan: scanFolder,
                        onChangeFolder: selectFolder
                    )
                } else {
                    FolderAssetListView(
                        folderURL: selectedFolderURL!,
                        assets: scannedAssets,
                        selectedAssets: $selectedAssets,
                        isOptimizing: isOptimizing,
                        progress: optimizationProgress,
                        onAnalyze: analyzeSelected,
                        onOptimize: optimizeSelected,
                        onSelectAll: selectAll,
                        onDeselectAll: { selectedAssets.removeAll() }
                    )
                }
            }
            }
            .navigationTitle("Folders")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Select Folder", systemImage: "folder") {
                            selectFolder()
                        }

                        if selectedFolderURL != nil {
                            Button("Rescan", systemImage: "arrow.clockwise") {
                                scanFolder()
                            }
                        }

                        Divider()

                        Button("Clear Folder", systemImage: "xmark.circle", role: .destructive) {
                            clearFolder()
                        }
                        .disabled(selectedFolderURL == nil)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .sheet(isPresented: $showingAnalysis) {
                if let analysis = folderAnalysis {
                    FolderAnalysisView(
                        results: analysis,
                        onOptimize: optimizeAll
                    )
                }
            }
            #if os(iOS)
            .sheet(isPresented: $showingFolderPicker) {
                FolderPickerView { url in
                    handleSelectedFolder(url)
                }
            }
            #endif
        }
    }

    // MARK: - Actions

    private func selectFolder() {
        #if os(macOS)
        Task {
            await selectFolderMacOS()
        }
        #else
        showingFolderPicker = true
        #endif
    }

    #if os(macOS)
    @MainActor
    private func selectFolderMacOS() async {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.title = String(localized: "Select Folder to Optimize")
        panel.message = String(localized: "Choose a folder containing media files to compress")
        panel.prompt = String(localized: "Select")

        let response = await panel.begin()

        if response == .OK, let url = panel.url {
            handleSelectedFolder(url)
        }
    }
    #endif

    private func handleSelectedFolder(_ url: URL) {
        #if os(iOS)
        // On iOS, start accessing security-scoped resource before creating bookmark
        guard url.startAccessingSecurityScopedResource() else {
            appState.showError("Failed to access folder. Please try again.")
            return
        }

        defer {
            url.stopAccessingSecurityScopedResource()
        }
        #endif

        do {
            try FolderService.saveBookmark(for: url, key: BookmarkKeys.compressionFolder)
            selectedFolderURL = url
            scanFolder()
        } catch {
            appState.showError("Failed to save folder access: \(error.localizedDescription)")
        }
    }

    private func scanFolder() {
        guard let url = selectedFolderURL else { return }

        isScanning = true
        scannedAssets.removeAll()
        deniedFolders.removeAll()

        Task {
            do {
                let service = FolderService()
                let assets = try await service.scanFolder(
                    at: url,
                    settings: appState.settings,
                    optimizedPaths: []
                )
                // Folders macOS refused during this walk. Declining a prompt would otherwise be
                // indistinguishable from an empty folder — and macOS remembers the answer, so the
                // folder would stay missing from every future scan with nothing to explain it.
                let denied = await service.lastScanPermissionDenied

                await MainActor.run {
                    scannedAssets = assets
                    deniedFolders = denied
                    isScanning = false
                }
            } catch {
                await MainActor.run {
                    appState.showError(error.localizedDescription)
                    isScanning = false
                }
            }
        }
    }

    /// Re-ask for a folder the person previously declined.
    ///
    /// Deliberately an **open panel** rather than a link to System Settings. Choosing a folder in
    /// the panel IS the consent — powerbox hands back a sandbox extension for exactly that path, so
    /// this grants access without another TCC dialog and without asking anyone to go hunting
    /// through Privacy settings for a checkbox. The panel opens already pointed at the folder that
    /// was refused, so it is one click.
    private func grantAccess(to folder: URL) {
        #if os(macOS)
        Task { @MainActor in
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = false
            panel.canCreateDirectories = false
            panel.directoryURL = folder
            panel.title = String(localized: "Allow Access")
            panel.message = String(localized: "Choose this folder to let Sami scan it for media to optimize.")
            panel.prompt = String(localized: "Allow")

            guard await panel.begin() == .OK, let chosen = panel.url else { return }
            deniedFolders.removeAll { $0 == folder }
            // Scanning the granted folder directly is the honest result of the request — the person
            // asked for THIS folder, so show them what is in it rather than silently re-walking the
            // original root and hoping the grant took.
            handleSelectedFolder(chosen)
        }
        #else
        showingFolderPicker = true
        #endif
    }

    private func selectAll() {
        selectedAssets = Set(scannedAssets.map { $0.id })
    }

    private func analyzeSelected() {
        guard !selectedAssets.isEmpty else { return }

        let selected = scannedAssets.filter { selectedAssets.contains($0.id) }

        var totalCurrent: Int64 = 0
        var totalEstimated: Int64 = 0
        var byType: [MediaResourceType: [FileAsset]] = [:]

        for asset in selected {
            totalCurrent += asset.fileSize
            byType[asset.resourceType, default: []].append(asset)

            // Estimate
            let estimated = estimateOptimizedSize(for: asset)
            totalEstimated += estimated
        }

        let typeAnalyses = byType.map { type, assets -> TypeAnalysis in
            let currentSize = assets.reduce(0) { $0 + $1.fileSize }
            let estimatedSize = assets.reduce(0) { $0 + estimateOptimizedSize(for: $1) }

            return TypeAnalysis(
                name: type.rawValue,
                icon: type.icon,
                count: assets.count,
                currentSize: currentSize,
                estimatedSize: estimatedSize,
                assets: []
            )
        }.sorted { $0.currentSize > $1.currentSize }

        folderAnalysis = AnalysisResults(
            totalCount: selected.count,
            currentSize: totalCurrent,
            estimatedSize: totalEstimated,
            byType: typeAnalyses
        )
        showingAnalysis = true
    }

    private func optimizeSelected() {
        guard !selectedAssets.isEmpty else { return }

        let selected = scannedAssets.filter { selectedAssets.contains($0.id) }
        optimizeFiles(selected)
    }

    private func optimizeAll() {
        showingAnalysis = false
        let selected = scannedAssets.filter { selectedAssets.contains($0.id) }
        optimizeFiles(selected)
    }

    private func optimizeFiles(_ files: [FileAsset]) {
        isOptimizing = true
        optimizationProgress = 0

        Task {
            let service = FolderService()
            let imageOptimizer = ImageOptimizer()
            let videoOptimizer = VideoOptimizer()
            let pdfOptimizer = PDFOptimizer()
            // Backup is now per-task; this ad-hoc folder scan flow doesn't belong to
            // any task and therefore can't opt in. Always nil here — users who want
            // backup should create a task instead.
            let backupService: BackupService? = nil

            let total = files.count
            var completed = 0

            for file in files {
                do {
                    _ = try await service.optimizeFileInPlace(
                        at: file.url,
                        settings: appState.settings,
                        imageOptimizer: imageOptimizer,
                        videoOptimizer: videoOptimizer,
                        pdfOptimizer: pdfOptimizer,
                        backupService: backupService
                    )
                } catch {
                    #if DEBUG
                    print("Failed to optimize \(file.fileName): \(error)")
                    #endif
                }

                completed += 1
                await MainActor.run {
                    optimizationProgress = Double(completed) / Double(total)
                }
            }

            await MainActor.run {
                isOptimizing = false
                // Rescan to update file sizes
                scanFolder()
            }
        }
    }

    private func clearFolder() {
        FolderService.deleteBookmark(for: BookmarkKeys.compressionFolder)
        selectedFolderURL = nil
        scannedAssets.removeAll()
        selectedAssets.removeAll()
    }

    private func estimateOptimizedSize(for asset: FileAsset) -> Int64 {
        switch asset.resourceType {
        case .raw: return Int64(Double(asset.fileSize) * 0.15)
        case .jpeg: return Int64(Double(asset.fileSize) * 0.7)
        case .png: return Int64(Double(asset.fileSize) * 0.4)
        case .gif: return Int64(Double(asset.fileSize) * 0.6)
        case .webp: return Int64(Double(asset.fileSize) * 0.8)
        case .video: return Int64(Double(asset.fileSize) * 0.5)
        case .pdf: return Int64(Double(asset.fileSize) * 0.6)
        default: return asset.fileSize
        }
    }
}

// MARK: - Supporting Views

struct NoFolderSelectedView: View {
    let onSelectFolder: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("No Folder Selected", systemImage: "folder")
        } description: {
            Text("Select a folder to scan for media files that can be optimized in place.")
        } actions: {
            Button("Select Folder", systemImage: "folder.badge.plus") {
                onSelectFolder()
            }
            .buttonStyle(.borderedProminent)
        }
    }
}

struct ScanningFolderView: View {
    let url: URL

    var body: some View {
        VStack(spacing: 16) {
            ProgressView()
                .scaleEffect(1.5)

            Text("Scanning...")
                .font(.headline)

            Text(url.lastPathComponent)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}

struct EmptyFolderView: View {
    let url: URL
    let onRescan: () -> Void
    let onChangeFolder: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("No Optimizable Files", systemImage: "doc.questionmark")
        } description: {
            Text("No media files found in '\(url.lastPathComponent)' that can be optimized.")
        } actions: {
            Button("Rescan", systemImage: "arrow.clockwise") {
                onRescan()
            }

            Button("Change Folder", systemImage: "folder") {
                onChangeFolder()
            }
        }
    }
}

struct FolderAssetListView: View {
    let folderURL: URL
    let assets: [FileAsset]
    @Binding var selectedAssets: Set<UUID>
    let isOptimizing: Bool
    let progress: Double
    let onAnalyze: () -> Void
    let onOptimize: () -> Void
    let onSelectAll: () -> Void
    let onDeselectAll: () -> Void

    private var totalSize: Int64 {
        assets.reduce(0) { $0 + $1.fileSize }
    }

    var body: some View {
        List {
            // Header
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(.blue)
                        Text(folderURL.lastPathComponent)
                            .font(.headline)
                    }

                    Text("\(assets.count) files • \(totalSize.formatted(.byteCount(style: .file)))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    if isOptimizing {
                        ProgressView(value: progress)
                            .progressViewStyle(.linear)
                        Text("Optimizing... \(Int(progress * 100))%")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // Selection actions
            Section {
                HStack {
                    Button("Select All") { onSelectAll() }
                    Spacer()
                    Button("Deselect All") { onDeselectAll() }
                }
                .font(.subheadline)
            }

            // Files
            Section("Files") {
                ForEach(assets) { asset in
                    FileAssetRow(
                        asset: asset,
                        isSelected: selectedAssets.contains(asset.id)
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        toggleSelection(asset.id)
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !selectedAssets.isEmpty && !isOptimizing {
                HStack(spacing: 12) {
                    Button("Analyze") {
                        onAnalyze()
                    }
                    .buttonStyle(.bordered)

                    Button("Optimize \(selectedAssets.count)") {
                        onOptimize()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding()
                #if os(iOS)
                .glassEffect(.regular)
                #else
                .background(.regularMaterial)
                #endif
            }
        }
    }

    private func toggleSelection(_ id: UUID) {
        if selectedAssets.contains(id) {
            selectedAssets.remove(id)
        } else {
            selectedAssets.insert(id)
        }
    }
}

struct FileAssetRow: View {
    let asset: FileAsset
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isSelected ? .blue : .secondary)

            Image(systemName: asset.resourceType.icon)
                .foregroundStyle(.secondary)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(asset.fileName)
                    .font(.subheadline)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(asset.resourceType.rawValue)
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())

                    Text(asset.formattedFileSize)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()
        }
    }
}

// MARK: - Folder Picker (iOS)

#if os(iOS)
struct FolderPickerView: UIViewControllerRepresentable {
    let onSelect: (URL) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelect: onSelect)
    }

    class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onSelect: (URL) -> Void

        init(onSelect: @escaping (URL) -> Void) {
            self.onSelect = onSelect
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            onSelect(url)
        }
    }
}
#endif

// MARK: - Folder Analysis View

struct FolderAnalysisView: View {
    let results: AnalysisResults
    let onOptimize: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            AnalysisResultsView(results: results)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            dismiss()
                        }
                    }

                    ToolbarItem(placement: .primaryAction) {
                        Button("Optimize") {
                            onOptimize()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
        }
    }
}

// MARK: - Preview

#Preview {
    FolderScanView()
        .environment(AppState())
}


/// "Sami couldn't read these folders" — shown after a scan that macOS refused part of.
///
/// This exists because a declined permission prompt is otherwise invisible: the subtree is dropped,
/// the scan reports fewer files, and macOS remembers the refusal, so the folder stays missing from
/// every future scan with nothing to explain why. Declining should narrow what Sami does, not
/// quietly break it — and it must stay reversible without a trip to System Settings.
struct DeniedFoldersBanner: View {
    let folders: [URL]
    let onGrant: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text("Some folders were skipped")
                    .font(.subheadline.weight(.semibold))
            } icon: {
                Image(systemName: "lock.fill")
                    .foregroundStyle(.secondary)
            }

            Text("Sami doesn't have permission to read these, so nothing in them was scanned.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(folders, id: \.self) { folder in
                HStack(spacing: 8) {
                    Text(folder.lastPathComponent)
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Button("Allow…") { onGrant(folder) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5))
        .accessibilityElement(children: .contain)
    }
}
