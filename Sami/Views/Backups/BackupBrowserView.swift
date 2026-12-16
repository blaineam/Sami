import SwiftUI
import SwiftData
import Photos
import AVKit

/// Browse a backup destination by picture and put an original back in Photos.
///
/// The destination is one a task backs up to, or any folder chosen here — a
/// NAS share, an external drive, a folder synced from elsewhere. Sami's own
/// backups show their original date, place and albums; plain photos and
/// videos (older backups, a folder task's backups) show up too.
struct BackupBrowserView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var model = BackupBrowserModel()
    @State private var showingFolderPicker = false
    @State private var selectedItem: ArchiveItem?

    /// Miller Suite: a power tool, so a person without the unlock sees the lock panel instead.
    var body: some View {
        ungatedBody.requiresSamiPro(.backupBrowser)
    }

    @ViewBuilder private var ungatedBody: some View {
        NavigationStack {
            content
                .navigationTitle(model.rootName ?? String(localized: "Backups"))
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        destinationMenu
                    }
                }
                .searchable(text: $model.searchText, prompt: Text("File name"))
                .navigationDestination(item: $selectedItem) { item in
                    BackupItemDetailView(item: item, model: model)
                }
        }
        #if os(iOS)
        .sheet(isPresented: $showingFolderPicker) {
            FolderPickerView { url in
                model.open(url, scoped: true)
            }
        }
        #endif
        .onAppear {
            model.destinations = BackupDestination.all(in: appState.taskDefinitions)
            if model.root == nil, let first = model.destinations.first {
                model.open(first)
            }
        }
        .onDisappear { model.close() }
    }

    @ViewBuilder
    private var content: some View {
        if model.root == nil {
            ContentUnavailableView {
                Label("Choose a Backup", systemImage: "externaldrive")
            } description: {
                Text("Pick a task's backup destination, or any folder — a network share, an external drive — to browse the originals in it.")
            } actions: {
                Button("Choose Folder…") { chooseFolder() }
                    .buttonStyle(.borderedProminent)
            }
        } else if let error = model.errorMessage {
            ContentUnavailableView {
                Label("Can't Open Backup", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Try Again") { model.rescan() }
            }
        } else if model.isScanning {
            VStack(spacing: 12) {
                ProgressView()
                Text("Looking through \(model.scannedCount) files…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        } else if model.items.isEmpty {
            ContentUnavailableView(
                "Nothing Backed Up Here",
                systemImage: "photo.on.rectangle.angled",
                description: Text("This folder has no photos or videos in it yet."))
        } else {
            grid
        }
    }

    private var grid: some View {
        ScrollView {
            Picker("Show", selection: $model.filter) {
                ForEach(BackupBrowserModel.Filter.allCases) { filter in
                    Text(filter.title).tag(filter)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.top, 8)
            .accessibilityIdentifier("backups.filter")

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 96, maximum: 160), spacing: 3)],
                spacing: 3,
                pinnedViews: [.sectionHeaders]
            ) {
                ForEach(model.sections) { section in
                    Section {
                        ForEach(section.items) { item in
                            Button {
                                selectedItem = item
                            } label: {
                                BackupThumbnailCell(item: item, model: model)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text(verbatim: item.displayName))
                            .accessibilityIdentifier("backups.item.\(item.displayName)")
                        }
                    } header: {
                        Text(section.title)
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(.bar)
                    }
                }
            }
            .padding(.horizontal, 3)

            Text("\(model.filteredCount) of \(model.items.count) items")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("backups.count")
                .padding()
        }
    }

    private var destinationMenu: some View {
        Menu {
            ForEach(model.destinations) { destination in
                Button {
                    model.open(destination)
                } label: {
                    if destination.url == model.root {
                        Label(destination.title, systemImage: "checkmark")
                    } else {
                        Text(destination.title)
                    }
                }
            }
            if !model.destinations.isEmpty { Divider() }
            Button {
                chooseFolder()
            } label: {
                Label("Choose Folder…", systemImage: "folder")
            }
            if model.root != nil {
                Button {
                    model.rescan()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }
        } label: {
            Label("Backup", systemImage: "externaldrive")
        }
        .accessibilityIdentifier("backups.destinations")
    }

    private func chooseFolder() {
        #if os(macOS)
        Task {
            if let url = try? await BackupService.pickFolder() {
                model.open(url, scoped: true)
            }
        }
        #else
        showingFolderPicker = true
        #endif
    }
}

// MARK: - Destinations

/// A folder some task backs up to.
struct BackupDestination: Identifiable, Hashable {
    let id: String
    let title: String
    let url: URL

    /// Every task's backup folder, once each.
    static func all(in tasks: [TaskDefinition]) -> [BackupDestination] {
        var seen = Set<String>()
        var result: [BackupDestination] = []
        for task in tasks where task.optimizationConfig.createBackup {
            guard let keyData = task.optimizationConfig.backupFolderBookmark,
                  let key = String(data: keyData, encoding: .utf8),
                  let bookmark = FolderService.loadBookmarkFromKeychain(forKey: key) else { continue }
            var isStale = false
            #if os(macOS)
            let options: URL.BookmarkResolutionOptions = .withSecurityScope
            #else
            let options: URL.BookmarkResolutionOptions = []
            #endif
            guard let url = try? URL(
                resolvingBookmarkData: bookmark, options: options,
                relativeTo: nil, bookmarkDataIsStale: &isStale),
                  seen.insert(url.standardizedFileURL.path).inserted else { continue }
            result.append(BackupDestination(
                id: url.path, title: "\(url.lastPathComponent) — \(task.name)", url: url))
        }
        return result
    }
}

// MARK: - Model

@MainActor
@Observable
final class BackupBrowserModel {
    enum Filter: String, CaseIterable, Identifiable {
        case all, photos, livePhotos, videos, raw

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: return String(localized: "All")
            case .photos: return String(localized: "Photos")
            case .livePhotos: return String(localized: "Live")
            case .videos: return String(localized: "Videos")
            case .raw: return String(localized: "RAW")
            }
        }

        func matches(_ item: ArchiveItem) -> Bool {
            switch self {
            case .all: return true
            case .photos: return item.kind == .photo
            case .livePhotos: return item.kind == .livePhoto
            case .videos: return item.kind == .video
            case .raw: return item.isRAW
            }
        }
    }

    struct MonthSection: Identifiable {
        let id: String
        let title: String
        let items: [ArchiveItem]
    }

    var destinations: [BackupDestination] = []
    private(set) var root: URL?
    private(set) var items: [ArchiveItem] = []
    private(set) var isScanning = false
    private(set) var scannedCount = 0
    private(set) var errorMessage: String?
    var searchText = ""
    var filter: Filter = .all

    @ObservationIgnored private var scopedRoot: URL?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var thumbnailCache: [String: Image] = [:]

    var rootName: String? { root?.lastPathComponent }

    private var filtered: [ArchiveItem] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        return items.filter { item in
            filter.matches(item)
                && (query.isEmpty || item.displayName.lowercased().contains(query))
        }
    }

    var filteredCount: Int { filtered.count }

    var sections: [MonthSection] {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMM yyyy")
        var order: [String] = []
        var grouped: [String: (String, [ArchiveItem])] = [:]
        for item in filtered {
            let key: String
            let title: String
            if let date = item.date {
                let parts = Calendar.current.dateComponents([.year, .month], from: date)
                key = String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
                title = formatter.string(from: date)
            } else {
                key = "undated"
                title = String(localized: "No Date")
            }
            if grouped[key] == nil {
                order.append(key)
                grouped[key] = (title, [])
            }
            grouped[key]?.1.append(item)
        }
        return order.compactMap { key in
            grouped[key].map { MonthSection(id: key, title: $0.0, items: $0.1) }
        }
    }

    func open(_ destination: BackupDestination) {
        open(destination.url, scoped: true)
    }

    /// Opens `url` for browsing, holding its security scope until another
    /// folder is opened or the browser closes.
    func open(_ url: URL, scoped: Bool) {
        close()
        if scoped, url.startAccessingSecurityScopedResource() {
            scopedRoot = url
        }
        root = url
        rescan()
    }

    func rescan() {
        guard let root else { return }
        scanTask?.cancel()
        items = []
        errorMessage = nil
        isScanning = true
        scannedCount = 0
        // Held strongly for the length of a scan; a model is cheap to keep.
        let model = self
        scanTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    try ArchiveCatalog.scan(root: root) { count in
                        Task { @MainActor in model.scannedCount = count }
                    }
                }
            }.value
            guard let self, !Task.isCancelled else { return }
            switch result {
            case .success(let found):
                self.items = found
            case .failure(let error):
                self.errorMessage = error.localizedDescription
            }
            self.isScanning = false
        }
    }

    func close() {
        scanTask?.cancel()
        scopedRoot?.stopAccessingSecurityScopedResource()
        scopedRoot = nil
        thumbnailCache.removeAll()
    }

    func thumbnail(for item: ArchiveItem, maxPixel: Int = 320) async -> Image? {
        let key = "\(item.id)#\(maxPixel)"
        if let cached = thumbnailCache[key] { return cached }
        let url = maxPixel > 512 ? item.primaryURL : item.thumbnailURL
        guard let image = await Task.detached(priority: .utility, operation: {
            await Thumbnailer.cgImage(from: url, maxPixel: maxPixel)
        }).value else { return nil }
        let rendered = Image(decorative: image, scale: 1)
        thumbnailCache[key] = rendered
        return rendered
    }
}

// MARK: - Grid cell

private struct BackupThumbnailCell: View {
    let item: ArchiveItem
    let model: BackupBrowserModel
    @State private var image: Image?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Rectangle()
                .fill(.quaternary)
                .overlay {
                    if let image {
                        image.resizable().scaledToFill()
                    } else {
                        Image(systemName: icon).foregroundStyle(.secondary)
                    }
                }
                .clipped()
                .aspectRatio(1, contentMode: .fit)

            HStack(spacing: 4) {
                if item.kind == .livePhoto {
                    Image(systemName: "livephoto")
                }
                if item.kind == .video {
                    Image(systemName: "video.fill")
                }
                if item.isRAW {
                    Text("RAW").font(.system(size: 9, weight: .bold))
                }
                if item.hasEdits {
                    Image(systemName: "slider.horizontal.3")
                }
            }
            .font(.caption2)
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.7), radius: 2)
            .padding(4)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.displayName)
        .task(id: item.id) {
            image = await model.thumbnail(for: item)
        }
    }

    private var icon: String {
        switch item.kind {
        case .photo: return "photo"
        case .livePhoto: return "livephoto"
        case .video: return "video"
        }
    }
}

// MARK: - Detail

struct BackupItemDetailView: View {
    let item: ArchiveItem
    let model: BackupBrowserModel

    @Environment(\.modelContext) private var modelContext

    @State private var image: Image?
    @State private var player: AVPlayer?
    @State private var includeEdits = true
    @State private var deleteCopy = true
    @State private var originalInLibrary: PHAsset?
    @State private var replacementInLibrary: PHAsset?
    /// Set once this screen has put the original back, so it says so and
    /// can't be tapped into a second copy.
    @State private var restoredIdentifier: String?
    @State private var isWorking = false
    @State private var resultMessage: String?
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                preview

                VStack(alignment: .leading, spacing: 4) {
                    Text(item.displayName)
                        .font(.headline)
                    if let date = item.date {
                        Text(date, format: .dateTime.year().month().day().hour().minute())
                            .foregroundStyle(.secondary)
                    }
                }

                details

                actions
            }
            .padding()
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(item.displayName)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            image = await model.thumbnail(for: item, maxPixel: 1600)
            refreshLibraryState()
        }
        .onDisappear { player?.pause() }
        .alert("Restored", isPresented: .constant(resultMessage != nil)) {
            Button("OK") { resultMessage = nil }
        } message: {
            Text(resultMessage ?? "")
        }
        .alert("Couldn't Restore", isPresented: .constant(errorMessage != nil)) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    @ViewBuilder
    private var preview: some View {
        ZStack {
            if let player {
                VideoPlayer(player: player)
                    .aspectRatio(aspectRatio, contentMode: .fit)
            } else if let image {
                image.resizable().scaledToFit()
            } else {
                Rectangle().fill(.quaternary)
                    .aspectRatio(aspectRatio, contentMode: .fit)
                    .overlay { ProgressView() }
            }
        }
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .bottomTrailing) {
            if let video = item.videoURL {
                Button {
                    if player == nil {
                        let newPlayer = AVPlayer(url: video)
                        player = newPlayer
                        newPlayer.play()
                    } else {
                        player?.pause()
                        player = nil
                    }
                } label: {
                    Label(
                        player == nil
                            ? (item.kind == .livePhoto ? String(localized: "Play Motion") : String(localized: "Play"))
                            : String(localized: "Show Photo"),
                        systemImage: player == nil ? "play.fill" : "photo")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .padding(8)
            }
        }
    }

    private var aspectRatio: CGFloat {
        guard let manifest = item.manifest, manifest.pixelWidth > 0, manifest.pixelHeight > 0 else {
            return 4.0 / 3.0
        }
        return CGFloat(manifest.pixelWidth) / CGFloat(manifest.pixelHeight)
    }

    @ViewBuilder
    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            detailRow("Size", ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file), id: "Size")
            if let manifest = item.manifest {
                if manifest.pixelWidth > 0 {
                    detailRow("Dimensions", "\(manifest.pixelWidth) × \(manifest.pixelHeight)", id: "Dimensions")
                }
                if let location = manifest.location {
                    detailRow("Location", String(format: "%.5f, %.5f", location.latitude, location.longitude), id: "Location")
                }
                if manifest.isFavorite {
                    detailRow("Favorite", String(localized: "Yes"), id: "Favorite")
                }
                if !manifest.albums.isEmpty {
                    detailRow("Albums", manifest.albums.compactMap(\.title).joined(separator: ", "), id: "Albums")
                }
                detailRow("Backed Up", manifest.archivedAt.formatted(date: .abbreviated, time: .shortened), id: "Backed Up")
                detailRow("In Library", libraryStateText, id: "In Library")

                VStack(alignment: .leading, spacing: 4) {
                    Text("Files")
                        .font(.subheadline.weight(.semibold))
                    ForEach(manifest.files, id: \.name) { file in
                        HStack {
                            Text(file.name)
                                .font(.caption.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Text(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.top, 4)
            } else {
                Text("Not backed up by a Photos task, so it has no saved date, place or albums. Photos reads what is inside the file.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
    }

    private var libraryStateText: String {
        if restoredIdentifier != nil {
            return String(localized: "Restored to your library")
        }
        if originalInLibrary != nil {
            return String(localized: "Original still in your library")
        }
        if replacementInLibrary != nil {
            return String(localized: "Compressed copy")
        }
        return String(localized: "Not in your library")
    }

    private func detailRow(_ label: LocalizedStringKey, _ value: String, id: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .multilineTextAlignment(.trailing)
                .accessibilityIdentifier("backups.detail.\(id)")
        }
        .font(.callout)
    }

    @ViewBuilder
    private var actions: some View {
        VStack(alignment: .leading, spacing: 12) {
            if restoredIdentifier != nil {
                EmptyView()
            } else if originalInLibrary != nil {
                Text("The original hasn't been deleted yet — it's in the Deletion Queue. Keeping it takes it out of the queue; nothing has to be copied back.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button {
                    keepOriginalInLibrary()
                } label: {
                    Label("Keep Original", systemImage: "arrow.uturn.backward")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isWorking)
            } else {
                if item.hasEdits {
                    Toggle("Restore with Edits", isOn: $includeEdits)
                }
                if replacementInLibrary != nil {
                    Toggle("Delete the Compressed Copy", isOn: $deleteCopy)
                }
                Button {
                    restore()
                } label: {
                    Label("Restore to Photos", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isWorking)
            }

            if isWorking {
                ProgressView()
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func refreshLibraryState() {
        originalInLibrary = ArchiveRestorer.originalInLibrary(for: item)
        replacementInLibrary = ArchiveRestorer.replacementInLibrary(for: item)
    }

    private func restore() {
        isWorking = true
        let removeCopy = deleteCopy ? replacementInLibrary : nil
        Task {
            defer { isWorking = false }
            do {
                let result = try await ArchiveRestorer.restore(item, includeEdits: includeEdits)
                // Restored on purpose: never compress it again.
                let store = OptimizedAssetStore(modelContainer: modelContext.container)
                try? await store.markHandled(assetIdentifier: result.localIdentifier, size: item.size)
                restoredIdentifier = result.localIdentifier

                var message = String(localized: "\(item.displayName) is back in your library, with its original date, place and albums.")
                if result.editsDropped {
                    message += " " + String(localized: "Its edits couldn't be restored, so it came back as shot.")
                }
                if let removeCopy {
                    do {
                        try await PhotosService().permanentlyDeleteAssets([removeCopy])
                        message += " " + String(localized: "The compressed copy was deleted.")
                    } catch {
                        message += " " + String(localized: "The compressed copy is still there.")
                    }
                }
                refreshLibraryState()
                resultMessage = message
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func keepOriginalInLibrary() {
        guard let original = originalInLibrary else { return }
        isWorking = true
        let copy = replacementInLibrary
        Task {
            defer { isWorking = false }
            let photos = PhotosService()
            do {
                try await photos.removeAssetsFromDeletionQueue([original])
                let store = OptimizedAssetStore(modelContainer: modelContext.container)
                try? await store.markHandled(assetIdentifier: original.localIdentifier, size: item.size)
                var message = String(localized: "The original stays in your library.")
                if let copy {
                    do {
                        try await photos.permanentlyDeleteAssets([copy])
                        message += " " + String(localized: "The compressed copy was deleted.")
                    } catch {
                        message += " " + String(localized: "The compressed copy is still there.")
                    }
                }
                refreshLibraryState()
                resultMessage = message
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
