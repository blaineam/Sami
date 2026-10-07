import SwiftUI
import SwiftData
import Photos
import ImageIO

/// Items that were previewed for a task run. Passed to the executor so it runs on exactly
/// what the user saw — no silent re-scans that pull in newly-matched media.
enum TaskPreviewSelection {
    case photos([MediaAsset])
    case files([FileAsset])

    var count: Int {
        switch self {
        case .photos(let assets): return assets.count
        case .files(let files): return files.count
        }
    }
}

/// Preview view for a task: shows matching assets in a grid. The user can either run every
/// previewed item or enter selection mode and run a subset.
struct TaskPreviewView: View {
    let task: TaskDefinition
    let onRun: (TaskPreviewSelection) -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var photoAssets: [MediaAsset] = []
    @State private var fileAssets: [FileAsset] = []
    @State private var comparingFile: FileAsset?
    @State private var isScanning = true
    @State private var scanCount = 0
    @State private var thumbnails: [String: Image] = [:]
    /// Pictures of the files in a folder task, keyed by path. A folder has no
    /// Photos thumbnail to ask for, so these are read from the files.
    @State private var fileThumbnails: [String: Image] = [:]
    /// The task's folder, resolved by the scan and kept so the thumbnails can
    /// reach inside it after the scan has let go of it.
    @State private var scannedFolder: URL?
    @State private var selectedAsset: MediaAsset?
    @State private var editingTask = false
    @State private var estimatedSavings: (percentage: Double, bytes: Int64)?
    @State private var cursorPosition: CGPoint = .zero
    @State private var isCursorInWindow = false

    // Selection state — lets the user choose which previewed items to optimize.
    @State private var selectionMode = false
    @State private var selectedIDs: Set<String> = []

    private let columns = [
        GridItem(.adaptive(minimum: 120, maximum: 200), spacing: 4)
    ]

    private var isFolderTask: Bool {
        if case .localFolder = task.sourceType { return true }
        return false
    }

    private var totalCount: Int {
        isFolderTask ? fileAssets.count : photoAssets.count
    }

    private var totalSize: Int64 {
        if isFolderTask {
            return fileAssets.reduce(Int64(0)) { $0 + $1.fileSize }
        }
        return photoAssets.reduce(Int64(0)) { $0 + $1.fileSize }
    }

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
                        // "files"/"assets" is a noun, not a value: passing it as
                        // an argument printed an English word in every other
                        // language, and forced ja/ko to reorder the two bare
                        // placeholders — which swapped which one read the count.
                        Text(isFolderTask
                             ? "\(scanCount) matching files found"
                             : "\(scanCount) matching assets found")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                } else if totalCount == 0 {
                    Spacer()
                    ContentUnavailableView(
                        "No Matching Assets",
                        systemImage: "photo.on.rectangle",
                        description: Text("No media matches this task's filter rules. Try adjusting the targeting settings.")
                    )
                    Spacer()
                } else {
                    headerRow
                    assetGrid
                }

                bottomBar
            }
            // The ocean behind this screen is dark in either appearance, so
            // its text is drawn for a dark background. In Light mode it came
            // out black on navy and could hardly be read.
            .environment(\.colorScheme, .dark)
        }
        .navigationTitle(task.name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        #endif
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if totalCount > 0 {
                    Button {
                        toggleSelectionMode()
                    } label: {
                        Label(selectionMode ? "Cancel" : "Select", systemImage: selectionMode ? "xmark.circle" : "checkmark.circle")
                    }
                    .accessibilityIdentifier("preview.select")

                    if selectionMode {
                        Menu {
                            Button("Select All") { selectAll() }
                            Button("Deselect All") { selectedIDs.removeAll() }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel(Text("Selection"))
                        .accessibilityIdentifier("preview.selectionMenu")
                    }
                }

                Button {
                    editingTask = true
                } label: {
                    Label("Settings", systemImage: "slider.horizontal.3")
                }
                .accessibilityIdentifier("preview.settings")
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
        .sheet(item: $comparingFile) { file in
            FileComparisonView(asset: file, config: task.optimizationConfig)
            #if os(macOS)
                // A sheet on the Mac is as small as its content allows, and a
                // before/after the size of a postage stamp shows nothing.
                .frame(minWidth: 880, minHeight: 620)
            #endif
        }
        .sheet(isPresented: $editingTask) {
            TaskEditorView(task: task) { updatedTask in
                appState.saveTask(updatedTask)
            }
        }
        .task {
            await scanForAssets()
            // App Store screenshots: the comparison scene wants the slider
            // over a real asset, so open the first one the scan matched.
            if SamiScreenshotMode.isActive, SamiScreenshotMode.scene == "compare" {
                try? await Task.sleep(for: .seconds(1.5))
                if let first = photoAssets.first {
                    selectedAsset = first
                } else {
                    let pictures = fileAssets.filter {
                        $0.resourceType != .video && $0.resourceType != .pdf
                    }
                    // The largest picture: the one with the most to save,
                    // and never Earthrise, the smallest of the samples and
                    // nearly all black sky. Chosen by size rather than by
                    // name, because the capture names the samples in each
                    // listing's language.
                    comparingFile = pictures.max { $0.fileSize < $1.fileSize }
                }
            }
        }
        #if os(iOS)
        .simultaneousGesture(
            SpatialTapGesture(coordinateSpace: .global)
                .onEnded { event in
                    let location = event.location
                    Task { @MainActor in
                        cursorPosition = location
                        isCursorInWindow = true
                        try? await Task.sleep(for: .seconds(2.5))
                        isCursorInWindow = false
                    }
                }
        )
        #endif
    }

    // MARK: - Header

    private var headerRow: some View {
        VStack(spacing: 8) {
            HStack {
                Label(isFolderTask ? "\(totalCount) files" : "\(totalCount) assets",
                      systemImage: "photo.stack")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("preview.count")

                Spacer()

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

            if selectionMode {
                HStack {
                    Text("\(selectedIDs.count) selected")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.blue)
                    Spacer()
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - Asset grid

    @ViewBuilder
    private var assetGrid: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 3) {
                if isFolderTask {
                    ForEach(fileAssets) { file in
                        FilePreviewCell(
                            asset: file,
                            thumbnail: fileThumbnails[file.url.path],
                            isSelected: selectedIDs.contains(file.url.path),
                            selectionMode: selectionMode
                        )
                        .task {
                            await loadThumbnail(for: file)
                        }
                        .onTapGesture {
                            handleTap(id: file.url.path, openAction: {
                                guard file.resourceType != .video, file.resourceType != .pdf else { return }
                                comparingFile = file
                            })
                        }
                    }
                } else {
                    ForEach(photoAssets) { asset in
                        PreviewAssetCell(
                            asset: asset,
                            thumbnail: thumbnails[asset.id],
                            isSelected: selectedIDs.contains(asset.id),
                            selectionMode: selectionMode
                        )
                        .onTapGesture {
                            handleTap(id: asset.id, openAction: { selectedAsset = asset })
                        }
                        .task {
                            await loadThumbnail(for: asset)
                        }
                    }
                }
            }
            .padding(.horizontal, 3)
        }
    }

    private func handleTap(id: String, openAction: (() -> Void)?) {
        if selectionMode {
            if selectedIDs.contains(id) {
                selectedIDs.remove(id)
            } else {
                selectedIDs.insert(id)
            }
        } else {
            openAction?()
        }
    }

    private func toggleSelectionMode() {
        selectionMode.toggle()
        if !selectionMode {
            selectedIDs.removeAll()
        }
    }

    private func selectAll() {
        if isFolderTask {
            selectedIDs = Set(fileAssets.map { $0.url.path })
        } else {
            selectedIDs = Set(photoAssets.map { $0.id })
        }
    }

    // MARK: - Bottom bar

    private var bottomBar: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                let types = [
                    task.mediaTypeFilter.includePhotos ? String(localized: "Photos") : nil,
                    task.mediaTypeFilter.includeVideos ? String(localized: "Videos") : nil,
                    task.mediaTypeFilter.includePDFs ? "PDFs" : nil,
                ].compactMap { $0 }
                Text(types.joined(separator: ", "))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if task.mediaTypeFilter.olderThan.isImmediate {
                    Text("No age filter")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                } else {
                    Text(task.mediaTypeFilter.olderThan.localizedName)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            Button {
                performRun()
            } label: {
                Label(runButtonTitle, systemImage: "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("preview.run")
            .disabled(isScanning || totalCount == 0 || (selectionMode && selectedIDs.isEmpty))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private var runButtonTitle: String {
        if selectionMode {
            return String(localized: "Run \(selectedIDs.count) Selected")
        }
        return String(localized: "Run All (\(totalCount))")
    }

    private func performRun() {
        let selection: TaskPreviewSelection
        if isFolderTask {
            let toRun: [FileAsset]
            if selectionMode && !selectedIDs.isEmpty {
                toRun = fileAssets.filter { selectedIDs.contains($0.url.path) }
            } else {
                toRun = fileAssets
            }
            selection = .files(toRun)
        } else {
            let toRun: [MediaAsset]
            if selectionMode && !selectedIDs.isEmpty {
                toRun = photoAssets.filter { selectedIDs.contains($0.id) }
            } else {
                toRun = photoAssets
            }
            selection = .photos(toRun)
        }
        onRun(selection)
        dismiss()
    }

    // MARK: - Asset Scanning

    private func scanForAssets() async {
        let store = OptimizedAssetStore(modelContainer: modelContext.container)

        if case .localFolder(let bookmarkKeyData, _) = task.sourceType {
            await scanFolder(bookmark: bookmarkKeyData, store: store)
        } else {
            await scanPhotos(store: store)
        }
    }

    private func scanPhotos(store: OptimizedAssetStore) async {
        let photosService = PhotosService()
        do {
            let optimizedIdentifiers = try await store.getOptimizedIdentifiers()
            let settings = task.photosScanSettings

            let allAssets = try await photosService.fetchOptimizableAssetsWithProgress(
                settings: settings,
                optimizedIdentifiers: optimizedIdentifiers,
                includeLivePhotos: task.optimizationConfig.livePhotoHandling != .skip,
                needsAlbumMembership: task.scanNeedsAlbumMembership,
                progressCallback: { found, _ in
                    Task { @MainActor in
                        scanCount = found
                    }
                }
            )

            let filtered = allAssets.filter { task.mediaTypeFilter.matches($0) }

            await MainActor.run {
                photoAssets = filtered
                estimatedSavings = calculatePhotoSavings(for: filtered)
                isScanning = false
            }
        } catch {
            await MainActor.run { isScanning = false }
        }
    }

    private func scanFolder(bookmark: Data?, store: OptimizedAssetStore) async {
        guard let bookmarkKeyData = bookmark,
              let bookmarkKey = String(data: bookmarkKeyData, encoding: .utf8),
              let bookmarkData = FolderService.loadBookmarkFromKeychain(forKey: bookmarkKey) else {
            await MainActor.run { isScanning = false }
            return
        }

        var isStale = false
        let url: URL
        do {
            #if os(macOS)
            url = try URL(
                resolvingBookmarkData: bookmarkData,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            #else
            url = try URL(
                resolvingBookmarkData: bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            #endif
        } catch {
            await MainActor.run { isScanning = false }
            return
        }

        guard url.startAccessingSecurityScopedResource() else {
            await MainActor.run { isScanning = false }
            return
        }
        defer { url.stopAccessingSecurityScopedResource() }

        do {
            let folderService = FolderService()
            let settings = task.folderScanSettings
            let optimizedIdentifiers = try await store.getOptimizedIdentifiers()
            let files = try await folderService.scanFolder(
                at: url,
                settings: settings,
                optimizedPaths: Set(optimizedIdentifiers)
            )

            // Apply task-level age/size filters (matches executor behavior).
            let cutoff = task.mediaTypeFilter.olderThan.date
            let minSize = task.mediaTypeFilter.minFileSize
            let isImmediate = task.mediaTypeFilter.olderThan.isImmediate
            let filtered = files.filter { file in
                if !isImmediate, let creationDate = file.creationDate, creationDate > cutoff {
                    return false
                }
                if file.fileSize < minSize { return false }
                return true
            }

            await MainActor.run {
                scannedFolder = url
                fileAssets = filtered
                estimatedSavings = calculateFileSavings(for: filtered)
                isScanning = false
            }
        } catch {
            await MainActor.run { isScanning = false }
        }
    }

    // MARK: - Savings estimation

    /// The share of a video's size a codec is expected to save. AV1 was
    /// counted as H.264 here while it was hidden; it saves the most of the
    /// three.
    private static func videoSavingRatio(_ codec: VideoCodec, library: Bool) -> Double {
        switch codec {
        case .h264: return library ? 0.35 : 0.25
        case .hevc: return library ? 0.55 : 0.45
        case .av1: return library ? 0.65 : 0.55
        }
    }

    private func calculatePhotoSavings(for assets: [MediaAsset]) -> (percentage: Double, bytes: Int64)? {
        guard !assets.isEmpty else { return nil }
        let total = assets.reduce(Int64(0)) { $0 + $1.fileSize }

        var ratioSum: Double = 0
        for asset in assets {
            if asset.isImage {
                ratioSum += 0.30
            } else if asset.isVideo {
                ratioSum += Self.videoSavingRatio(task.optimizationConfig.videoCodec, library: true)
            }
        }

        let avg = ratioSum / Double(assets.count)
        return (percentage: avg * 100, bytes: Int64(Double(total) * avg))
    }

    private func calculateFileSavings(for files: [FileAsset]) -> (percentage: Double, bytes: Int64)? {
        guard !files.isEmpty else { return nil }
        let total = files.reduce(Int64(0)) { $0 + $1.fileSize }

        var ratioSum: Double = 0
        for file in files {
            switch file.resourceType {
            case .raw: ratioSum += 0.85
            case .jpeg, .png, .heif: ratioSum += 0.30
            case .gif: ratioSum += 0.40
            case .webp: ratioSum += 0.20
            case .video: ratioSum += Self.videoSavingRatio(task.optimizationConfig.videoCodec, library: false)
            case .pdf: ratioSum += 0.40
            default: break
            }
        }

        let avg = ratioSum / Double(files.count)
        return (percentage: avg * 100, bytes: Int64(Double(total) * avg))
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

    /// A picture of an image file in a folder task, read from the file itself.
    ///
    /// Only still images: a video or a PDF keeps its symbol, which says what
    /// it is at a glance.
    private func loadThumbnail(for file: FileAsset) async {
        let key = file.url.path
        guard file.resourceType.isImage, fileThumbnails[key] == nil else { return }
        let folder = scannedFolder
        let url = file.url
        let image = await Task.detached(priority: .utility) { () -> CGImage? in
            let scoped = folder?.startAccessingSecurityScopedResource() ?? false
            defer { if scoped { folder?.stopAccessingSecurityScopedResource() } }
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 400
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }.value
        if let image {
            fileThumbnails[key] = Image(decorative: image, scale: 1)
        }
    }

    #if os(macOS)
    private func openComparisonWindow(for asset: MediaAsset) {
        let comparisonView = AssetComparisonView(asset: asset, config: task.optimizationConfig)
        let hostingController = NSHostingController(rootView: comparisonView)

        let window = NSWindow(contentViewController: hostingController)
        window.title = String(localized: "Compare - \(asset.fileName)")
        window.setContentSize(NSSize(width: 1200, height: 800))
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary]
    }
    #endif
}

// MARK: - Preview Asset Cell (photos)

private struct PreviewAssetCell: View {
    let asset: MediaAsset
    let thumbnail: Image?
    let isSelected: Bool
    let selectionMode: Bool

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

                if selectionMode {
                    VStack {
                        HStack {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(isSelected ? .blue : .white)
                                .shadow(color: .black.opacity(0.6), radius: 2)
                                .padding(6)
                            Spacer()
                        }
                        Spacer()
                    }
                } else {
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
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(isSelected ? .blue : .clear, lineWidth: 2)
            )
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

// MARK: - File Preview Cell (folder tasks)

private struct FilePreviewCell: View {
    let asset: FileAsset
    let thumbnail: Image?
    let isSelected: Bool
    let selectionMode: Bool

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomLeading) {
                if let thumbnail {
                    thumbnail
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.width)
                        .clipped()
                } else {
                    Rectangle()
                        .fill(.quaternary)
                        .frame(width: geo.size.width, height: geo.size.width)
                        .overlay {
                            VStack(spacing: 4) {
                                Image(systemName: asset.resourceType.icon)
                                    .font(.system(size: 28))
                                    .foregroundStyle(.secondary)
                                Text(asset.fileName)
                                    .font(.caption2)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 4)
                            }
                        }
                }

                Text(asset.formattedFileSize)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 3))
                    .padding(4)

                if selectionMode {
                    VStack {
                        HStack {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(isSelected ? .blue : .white)
                                .shadow(color: .black.opacity(0.6), radius: 2)
                                .padding(6)
                            Spacer()
                        }
                        Spacer()
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(isSelected ? .blue : .clear, lineWidth: 2)
            )
        }
        .aspectRatio(1, contentMode: .fit)
        // One element per file, named and tappable, rather than a picture
        // and a size label nobody can tell belong together.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(asset.fileName), \(asset.formattedFileSize)"))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("preview.cell.\(asset.fileName)")
    }
}

#Preview {
    NavigationStack {
        TaskPreviewView(
            task: TaskDefinition(name: "Test Task"),
            onRun: { _ in }
        )
        .environment(AppState())
    }
}
