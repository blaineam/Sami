import SwiftUI
import SwiftData
import Photos

/// Preview view for a task - shows matching assets in a grid with tap-to-compare
struct TaskPreviewView: View {
    let task: TaskDefinition
    let onRun: () -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var assets: [MediaAsset] = []
    @State private var isScanning = true
    @State private var scanCount = 0
    @State private var thumbnails: [String: Image] = [:]
    @State private var selectedAsset: MediaAsset?
    @State private var editingTask = false
    @State private var estimatedSavings: (percentage: Double, bytes: Int64)?
    @State private var cursorPosition: CGPoint = .zero
    @State private var isCursorInWindow = false

    private let columns = [
        GridItem(.adaptive(minimum: 120, maximum: 200), spacing: 4)
    ]

    var body: some View {
        ZStack {
            // Ocean gradient background
            LinearGradient(
                colors: [
                    Color(red: 0.02, green: 0.06, blue: 0.15),
                    Color(red: 0.03, green: 0.12, blue: 0.25),
                    Color(red: 0.05, green: 0.18, blue: 0.32)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            // Shark animation
            SharkAnimationView(
                externalCursorPosition: $cursorPosition,
                externalCursorInWindow: $isCursorInWindow
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)

            VStack(spacing: 0) {
            if isScanning {
                Spacer()
                VStack(spacing: 16) {
                    ProgressView()
                        .controlSize(.large)
                    Text("Scanning...")
                        .font(.headline)
                    Text("\(scanCount) matching assets found")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            } else if assets.isEmpty {
                Spacer()
                ContentUnavailableView(
                    "No Matching Assets",
                    systemImage: "photo.on.rectangle",
                    description: Text("No media matches this task's filter rules. Try adjusting the targeting settings.")
                )
                Spacer()
            } else {
                // Asset count header
                VStack(spacing: 8) {
                    HStack {
                        Label("\(assets.count) assets", systemImage: "photo.stack")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)

                        Spacer()

                        let totalSize = assets.reduce(Int64(0)) { $0 + $1.fileSize }
                        Text(ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    if let savings = estimatedSavings {
                        HStack {
                            Text("Estimated Savings:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(Int(savings.percentage))% • \(formattedBytes(savings.bytes))")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.green)
                        }
                        .padding(.top, 4)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                // Asset grid
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 3) {
                        ForEach(assets) { asset in
                            PreviewAssetCell(
                                asset: asset,
                                thumbnail: thumbnails[asset.id]
                            )
                            .onTapGesture {
                                selectedAsset = asset
                            }
                            .task {
                                await loadThumbnail(for: asset)
                            }
                        }
                    }
                    .padding(.horizontal, 3)
                }
            }

                // Bottom bar
                bottomBar
            }
        }
        .navigationTitle(task.name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    editingTask = true
                } label: {
                    Label("Settings", systemImage: "slider.horizontal.3")
                }
            }
        }
        #if os(macOS)
        .onChange(of: selectedAsset) { _, newAsset in
            if let asset = newAsset {
                openComparisonWindow(for: asset)
                selectedAsset = nil
            }
        }
        #else
        .fullScreenCover(item: $selectedAsset) { asset in
            AssetComparisonView(asset: asset, config: task.optimizationConfig)
        }
        #endif
        .sheet(isPresented: $editingTask) {
            TaskEditorView(task: task) { updatedTask in
                appState.saveTask(updatedTask)
            }
        }
        .task {
            await scanForAssets()
        }
        #if os(iOS)
        .simultaneousGesture(
            SpatialTapGesture(coordinateSpace: .global)
                .onEnded { event in
                    let location = event.location
                    Task { @MainActor in
                        cursorPosition = location
                        isCursorInWindow = true
                        #if DEBUG
                        print("🎯 Preview tap at: \(location)")
                        #endif

                        try? await Task.sleep(for: .seconds(2.5))
                        isCursorInWindow = false
                    }
                }
        )
        #endif
    }

    private var bottomBar: some View {
        HStack(spacing: 16) {
            // Settings summary
            VStack(alignment: .leading, spacing: 2) {
                let types = [
                    task.mediaTypeFilter.includePhotos ? "Photos" : nil,
                    task.mediaTypeFilter.includeVideos ? "Videos" : nil,
                    task.mediaTypeFilter.includePDFs ? "PDFs" : nil,
                ].compactMap { $0 }
                Text(types.joined(separator: ", "))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if task.mediaTypeFilter.includePhotos {
                    Text("Quality: \(Int(task.optimizationConfig.imageQuality * 100))%")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            Button {
                onRun()
                dismiss()
            } label: {
                Label("Run Task", systemImage: "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled(isScanning || assets.isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }

    // MARK: - Asset Scanning

    private func scanForAssets() async {
        let photosService = PhotosService()
        let store = OptimizedAssetStore(modelContainer: modelContext.container)

        do {
            let optimizedIdentifiers = try await store.getOptimizedIdentifiers()
            let settings = task.optimizationConfig.toOptimizationSettings()

            let allAssets = try await photosService.fetchOptimizableAssetsWithProgress(
                settings: settings,
                optimizedIdentifiers: optimizedIdentifiers,
                progressCallback: { found, _ in
                    Task { @MainActor in
                        scanCount = found
                    }
                }
            )

            let filtered = allAssets.filter { task.mediaTypeFilter.matches($0) }

            await MainActor.run {
                assets = filtered
                estimatedSavings = calculateEstimatedSavings(for: filtered)
                isScanning = false
            }
        } catch {
            await MainActor.run {
                isScanning = false
            }
        }
    }

    private func calculateEstimatedSavings(for assets: [MediaAsset]) -> (percentage: Double, bytes: Int64)? {
        guard !assets.isEmpty else { return nil }

        let totalSize = assets.reduce(Int64(0)) { $0 + $1.fileSize }

        // Estimate compression based on media type and settings
        var estimatedRatio: Double = 0.0
        var photoCount = 0
        var videoCount = 0

        for asset in assets {
            if asset.isImage {
                photoCount += 1
                // Image compression typically achieves 20-40% size reduction
                estimatedRatio += 0.30
            } else if asset.isVideo {
                videoCount += 1
                // Video compression varies by codec
                let codecRatio: Double = task.optimizationConfig.videoCodec == .hevc ? 0.55 : 0.35
                estimatedRatio += codecRatio
            }
        }

        let avgRatio = estimatedRatio / Double(assets.count)
        let savedBytes = Int64(Double(totalSize) * avgRatio)
        let percentage = avgRatio * 100

        return (percentage: percentage, bytes: savedBytes)
    }

    private func formattedBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useAll]
        formatter.countStyle = .file
        formatter.includesUnit = true
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: bytes)
    }

    private func loadThumbnail(for asset: MediaAsset) async {
        guard thumbnails[asset.id] == nil else { return }
        let photosService = PhotosService()
        if let platformImage = await photosService.requestThumbnail(
            for: asset.phAsset, size: CGSize(width: 200, height: 200)
        ) {
            await MainActor.run {
                #if os(iOS)
                thumbnails[asset.id] = Image(uiImage: platformImage)
                #else
                thumbnails[asset.id] = Image(nsImage: platformImage)
                #endif
            }
        }
    }

    #if os(macOS)
    private func openComparisonWindow(for asset: MediaAsset) {
        let comparisonView = AssetComparisonView(asset: asset, config: task.optimizationConfig)
        let hostingController = NSHostingController(rootView: comparisonView)

        let window = NSWindow(contentViewController: hostingController)
        window.title = "Compare - \(asset.fileName)"
        window.setContentSize(NSSize(width: 1200, height: 800))
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.isReleasedWhenClosed = false

        // Enable native fullscreen
        window.collectionBehavior = [.fullScreenPrimary]
    }
    #endif
}

// MARK: - Preview Asset Cell

private struct PreviewAssetCell: View {
    let asset: MediaAsset
    let thumbnail: Image?

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomLeading) {
                Group {
                    if let thumbnail {
                        thumbnail
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: geo.size.width, height: geo.size.width)
                    } else {
                        Rectangle()
                            .fill(.quaternary)
                            .frame(width: geo.size.width, height: geo.size.width)
                            .overlay {
                                ProgressView()
                                    .controlSize(.small)
                            }
                    }
                }
                .clipped()

                // Info overlay
                HStack(spacing: 4) {
                    if asset.isVideo {
                        Image(systemName: "video.fill")
                            .font(.system(size: 8))
                    }
                    Text(asset.formattedFileSize)
                        .font(.system(size: 9, weight: .medium))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 3))
                .padding(4)

                // Tap indicator
                VStack {
                    HStack {
                        Spacer()
                        Image(systemName: "arrow.left.and.right.square")
                            .font(.system(size: 10))
                            .foregroundStyle(.white)
                            .padding(4)
                            .background(.black.opacity(0.4), in: Circle())
                            .padding(4)
                    }
                    Spacer()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

#Preview {
    NavigationStack {
        TaskPreviewView(
            task: TaskDefinition(name: "Test Task"),
            onRun: {}
        )
        .environment(AppState())
    }
}
