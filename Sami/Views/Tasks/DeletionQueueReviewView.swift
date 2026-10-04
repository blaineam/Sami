import SwiftUI
import SwiftData
import Photos

/// Originals that a compressed copy has replaced, waiting to be deleted.
///
/// Nothing is freed in the library — or in iCloud — until they are, and the
/// system asks before any app deletes a photo. Originals whose backup was
/// verified carry a badge, and can all be deleted with one button.
struct DeletionQueueReviewView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @State private var assets: [MediaAsset] = []
    @State private var verifiedIDs: Set<String> = []
    @State private var isLoading = true
    @State private var selectedAssets: Set<String> = []
    @State private var showingDeleteConfirmation = false
    @State private var showingKeepConfirmation = false
    @State private var isProcessing = false
    @State private var thumbnails: [String: Image] = [:]
    @State private var showingBackupBrowser = false

    private let photosService = PhotosService()

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("Loading deletion queue...")
                } else if assets.isEmpty {
                    ContentUnavailableView(
                        "Queue Empty",
                        systemImage: "checkmark.circle",
                        description: Text("No original files pending review. After optimization, replaced originals appear here for batch deletion.")
                    )
                } else {
                    queueContent
                }
            }
            .navigationTitle("Deletion Queue")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }

                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        if !assets.isEmpty {
                            Button {
                                selectedAssets = Set(assets.map { $0.id })
                            } label: {
                                Label("Select All", systemImage: "checkmark.circle")
                            }

                            Button {
                                selectedAssets = Set(assets.map(\.id)).intersection(verifiedIDs)
                            } label: {
                                Label("Select Backed Up", systemImage: "checkmark.shield")
                            }

                            Button {
                                selectedAssets.removeAll()
                            } label: {
                                Label("Deselect All", systemImage: "circle")
                            }

                            Divider()
                        }

                        Button {
                            showingBackupBrowser = true
                        } label: {
                            Label("Browse Backups", systemImage: "externaldrive")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .alert("Delete Originals", isPresented: $showingDeleteConfirmation) {
                Button("Delete \(selectedAssets.count) Items", role: .destructive) {
                    deleteSelectedAssets()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(deleteMessage)
            }
            .alert("Keep Originals", isPresented: $showingKeepConfirmation) {
                Button("Keep \(selectedAssets.count) Originals") {
                    keepSelectedOriginals()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Take \(selectedAssets.count) originals out of the queue and keep them in your library? Their compressed copies are deleted instead, and Sami won't compress them again.")
            }
            .sheet(isPresented: $showingBackupBrowser) {
                BackupBrowserView()
                    #if os(macOS)
                    .frame(minWidth: 720, minHeight: 520)
                    #endif
            }
            .task {
                await loadAssets()
            }
        }
    }

    private var deleteMessage: String {
        let selected = assets.filter { selectedAssets.contains($0.id) }
        let unverified = selected.filter { !verifiedIDs.contains($0.id) }.count
        if unverified == 0 {
            return String(localized: "Delete \(selected.count) originals from your library? Each one has a verified backup. Your device moves them to Recently Deleted, where they stay for 30 days.")
        }
        return String(localized: "Delete \(selected.count) originals from your library? \(unverified) of them have no verified backup, so their compressed copy is all that will be left once Recently Deleted is emptied.")
    }

    // MARK: - Queue Content

    private var backedUpInQueue: [MediaAsset] {
        assets.filter { verifiedIDs.contains($0.id) }
    }

    private var queueContent: some View {
        VStack(spacing: 0) {
            // Header stats
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(assets.count) originals pending review")
                            .font(.headline)
                        Text(Self.formatted(assets))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if !selectedAssets.isEmpty {
                        Text("\(selectedAssets.count) selected")
                            .font(.caption)
                            .foregroundStyle(.blue)
                    }
                }

                if selectedAssets.isEmpty, !backedUpInQueue.isEmpty {
                    Button(role: .destructive) {
                        selectedAssets = Set(backedUpInQueue.map(\.id))
                        showingDeleteConfirmation = true
                    } label: {
                        Label(
                            "Delete \(backedUpInQueue.count) Backed-Up Originals (\(Self.formatted(backedUpInQueue)))",
                            systemImage: "checkmark.shield")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.small)
                    .disabled(isProcessing)
                }

                if !selectedAssets.isEmpty {
                    HStack(spacing: 12) {
                        Button(role: .destructive) {
                            showingDeleteConfirmation = true
                        } label: {
                            Label("Delete Selected", systemImage: "trash")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .controlSize(.small)
                        .disabled(isProcessing)

                        Button {
                            showingKeepConfirmation = true
                        } label: {
                            Label("Keep Originals", systemImage: "arrow.uturn.backward")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isProcessing)

                        Spacer()
                    }
                }
            }
            .padding()
            .background(.bar)

            // Asset grid
            ScrollView {
                LazyVGrid(columns: [
                    GridItem(.adaptive(minimum: 100, maximum: 150), spacing: 4)
                ], spacing: 4) {
                    ForEach(assets) { asset in
                        DeletionQueueAssetCell(
                            asset: asset,
                            thumbnail: thumbnails[asset.id],
                            isSelected: selectedAssets.contains(asset.id),
                            isBackedUp: verifiedIDs.contains(asset.id),
                            onTap: {
                                toggleSelection(asset.id)
                            }
                        )
                        .task {
                            await loadThumbnail(for: asset)
                        }
                    }
                }
                .padding(4)
            }

            if isProcessing {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Processing...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding()
                .frame(maxWidth: .infinity)
                .background(.bar)
            }
        }
    }

    // MARK: - Helpers

    private static func formatted(_ assets: [MediaAsset]) -> String {
        let total = assets.reduce(Int64(0)) { $0 + $1.fileSize }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }

    private func toggleSelection(_ id: String) {
        if selectedAssets.contains(id) {
            selectedAssets.remove(id)
        } else {
            selectedAssets.insert(id)
        }
    }

    private func loadAssets() async {
        let fetched = await photosService.fetchDeletionQueueAssets()
        let store = OptimizedAssetStore(modelContainer: modelContext.container)
        let verified = (try? await store.verifiedBackupIdentifiers()) ?? []
        assets = fetched
        verifiedIDs = verified
        isLoading = false
    }

    private func loadThumbnail(for asset: MediaAsset) async {
        guard thumbnails[asset.id] == nil else { return }
        if let platformImage = await photosService.requestThumbnail(for: asset.phAsset, size: CGSize(width: 200, height: 200)) {
            #if os(iOS)
            thumbnails[asset.id] = Image(uiImage: platformImage)
            #else
            thumbnails[asset.id] = Image(nsImage: platformImage)
            #endif
        }
    }

    private func deleteSelectedAssets() {
        let toDelete = assets.filter { selectedAssets.contains($0.id) }.map { $0.phAsset }
        isProcessing = true

        Task {
            do {
                try await photosService.permanentlyDeleteAssets(toDelete)
                assets.removeAll { selectedAssets.contains($0.id) }
                selectedAssets.removeAll()
            } catch {
                // Declined at the system prompt: they stay in the queue.
            }
            isProcessing = false
        }
    }

    /// The original stays; the compressed copy that replaced it goes.
    private func keepSelectedOriginals() {
        let toKeep = assets.filter { selectedAssets.contains($0.id) }
        isProcessing = true

        Task {
            let store = OptimizedAssetStore(modelContainer: modelContext.container)
            var copies: [String] = []
            for asset in toKeep {
                if let copy = (try? await store.getOptimizationRecord(for: asset.id))?
                    .replacementLocalIdentifier {
                    copies.append(copy)
                }
            }

            do {
                try await photosService.removeAssetsFromDeletionQueue(toKeep.map(\.phAsset))
            } catch {
                isProcessing = false
                return
            }

            for asset in toKeep {
                try? await store.markHandled(assetIdentifier: asset.id, size: asset.fileSize)
            }

            // One prompt for every copy. Declining it leaves both versions in
            // the library, which loses nothing.
            let copyAssets = PhotosService.assets(withIdentifiers: copies)
            if !copyAssets.isEmpty {
                try? await photosService.permanentlyDeleteAssets(copyAssets)
            }

            assets.removeAll { selectedAssets.contains($0.id) }
            selectedAssets.removeAll()
            isProcessing = false
        }
    }
}

// MARK: - Deletion Queue Asset Cell

private struct DeletionQueueAssetCell: View {
    let asset: MediaAsset
    let thumbnail: Image?
    let isSelected: Bool
    let isBackedUp: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            ZStack(alignment: .topTrailing) {
                // Thumbnail
                Group {
                    if let thumbnail {
                        thumbnail
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    } else {
                        Rectangle()
                            .fill(.quaternary)
                            .overlay {
                                Image(systemName: asset.resourceType.icon)
                                    .foregroundStyle(.secondary)
                            }
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 100, maxHeight: 100)
                .clipped()

                // Selection indicator
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? .blue : .white)
                    .shadow(color: .black.opacity(0.5), radius: 2)
                    .padding(6)

                // File size and backup state
                VStack {
                    Spacer()
                    HStack(spacing: 4) {
                        Text(asset.formattedFileSize)
                            .font(.caption2)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                        Spacer()
                        if isBackedUp {
                            Image(systemName: "checkmark.shield.fill")
                                .font(.caption)
                                .foregroundStyle(.white, .green)
                                .padding(3)
                                .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                                .accessibilityLabel("Backed up and verified")
                        }
                    }
                    .padding(4)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(isSelected ? .blue : .clear, lineWidth: 2)
            )
        }
        .buttonStyle(.plain)
    }
}
