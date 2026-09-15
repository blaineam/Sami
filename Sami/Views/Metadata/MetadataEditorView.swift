import SwiftUI
import UniformTypeIdentifiers
import Lathe
import LatheLookup
import LatheMeta

#if os(macOS)
import AppKit
#endif

/// Editing the tags a media file carries.
///
/// Two ways in, because there are two situations. Either the file is nearly
/// right and a field needs correcting — type it — or the file is a download
/// named `Show.S02E04.1080p.WEB-DL` and everything has to come from somewhere
/// else — look it up. The lookup fills the same form the typing does, so the
/// second case ends in the first: whatever a provider returned is visible and
/// editable before anything is written.
///
/// Nothing reaches the file until Save. That matters more here than in most
/// screens, because a tag write rewrites the container, and undoing one means
/// knowing what it said before.
struct MetadataEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    @State private var model = MetadataEditorModel()
    @State private var isImportingFile = false
    @State private var isImportingArtwork = false
    @State private var isDropTargeted = false

    /// A file to open as soon as the sheet appears, when something else
    /// already knows which one.
    var initialFile: URL?

    /// What a tag store can hold. Everything Lathe can write metadata into:
    /// iTunes-style atoms, ID3, image properties, PDF attributes.
    private static let taggableTypes: [UTType] = [
        .movie, .video, .mpeg4Movie, .quickTimeMovie, .audio, .mp3, .mpeg4Audio,
        .image, .jpeg, .png, .heic, .tiff, .pdf
    ]

    var body: some View {
        NavigationStack {
            Group {
                if model.url == nil {
                    chooseFile
                } else {
                    editor
                }
            }
            .navigationTitle("Edit Tags")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { toolbarContent }
            .fileImporter(
                isPresented: $isImportingFile,
                allowedContentTypes: Self.taggableTypes
            ) { result in
                if case .success(let url) = result { openFile(url) }
            }
            .fileImporter(
                isPresented: $isImportingArtwork,
                allowedContentTypes: [.image]
            ) { result in
                guard case .success(let url) = result else { return }
                // The picker's grant covers this URL only, and only while it
                // is held — the bytes have to be read now, not later.
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) { model.setArtwork(from: data) }
            }
            .task {
                if let initialFile, model.url == nil { await model.open(initialFile) }
            }
        }
        #if os(macOS)
        .frame(minWidth: 620, minHeight: 560)
        #endif
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Done") { dismiss() }
        }
        if model.url != nil {
            ToolbarItem(placement: .primaryAction) {
                Button("Save Tags") {
                    Task { await model.save() }
                }
                .disabled(!model.hasChanges || model.isSaving)
            }
        }
    }

    // MARK: - Empty state

    private var chooseFile: some View {
        VStack(spacing: 16) {
            ContentUnavailableView {
                Label("No File Chosen", systemImage: "tag")
            } description: {
                Text("Open a video, song, image or PDF to see and edit the tags it carries.")
            } actions: {
                Button("Choose File…") { isImportingFile = true }
                    .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(.rect)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            loadDroppedFile(from: providers)
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [8]))
                    .padding()
            }
        }
    }

    // MARK: - Editor

    private var editor: some View {
        Form {
            fileSection
            if let problem = model.problem { problemSection(problem) }
            lookupSection
            if !model.candidates.isEmpty { candidatesSection }
            fieldsSection
            artworkSection
        }
        .formStyle(.grouped)
        .disabled(model.isSaving)
        .overlay {
            if model.isSaving {
                ProgressView("Writing tags…")
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private var fileSection: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "doc")
                    .font(.title2)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.url?.lastPathComponent ?? "")
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let store = model.store {
                        // Named because it explains the gaps: a PDF has no
                        // season number and an MP3 has no `stik`.
                        Text("Tags stored as \(store.description)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if model.saved && !model.hasChanges {
                    Label("Saved", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.caption)
                }
            }

            HStack {
                Button("Choose Another…") { isImportingFile = true }
                if model.hasChanges {
                    Button("Revert") { model.revert() }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func problemSection(_ problem: String) -> some View {
        Section {
            Label {
                Text(problem)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        }
    }

    private var lookupSection: some View {
        Section("Look Up") {
            if model.hasAPIKey {
                TextField("Title to search for", text: $model.searchText)
                    .onSubmit { Task { await model.lookUp(kind: .unknown) } }

                HStack {
                    Button("Search") {
                        Task { await model.lookUp(kind: .unknown) }
                    }
                    .disabled(model.isSearching)

                    Button("From Filename") {
                        Task { await model.lookUpFromFilename() }
                    }
                    .disabled(model.isSearching)

                    if model.isSearching { ProgressView().controlSize(.small) }
                    Spacer(minLength: 0)
                }
            } else {
                // Not an error state: typing the fields works perfectly well
                // without a key, and the key is the user's to obtain.
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Add a TMDb API key in Settings to search for titles, episodes and artwork.")
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("The fields below can be edited without one.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "key")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var candidatesSection: some View {
        Section("Matches") {
            ForEach(model.candidates) { match in
                Button {
                    Task { await model.choose(match) }
                } label: {
                    candidateRow(match)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func candidateRow(_ match: MetadataMatch) -> some View {
        HStack(spacing: 12) {
            Group {
                if let data = model.thumbnails[match.id], let image = platformImage(data) {
                    image.resizable().aspectRatio(contentMode: .fill)
                } else {
                    RoundedRectangle(cornerRadius: 4).fill(.quaternary)
                        .overlay { Image(systemName: "photo").foregroundStyle(.tertiary) }
                }
            }
            .frame(width: 40, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 4))

            VStack(alignment: .leading, spacing: 2) {
                Text(match.title).font(.headline).lineLimit(1)
                HStack(spacing: 6) {
                    if let year = match.year {
                        Text(String(year)).font(.caption).foregroundStyle(.secondary)
                    }
                    if let kind = match.kind {
                        Text(kind.displayName).font(.caption).foregroundStyle(.secondary)
                    }
                    if let season = match.season, let episode = match.episode {
                        Text(String(format: "S%02dE%02d", season, episode))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                if let overview = match.overview, !overview.isEmpty {
                    Text(overview).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }

            Spacer(minLength: 0)

            if model.selectedCandidate?.id == match.id {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
            }
        }
        .contentShape(.rect)
    }

    private var fieldsSection: some View {
        Section("Tags") {
            LabeledContent("Title") {
                TextField("Title", text: $model.title).labelsHidden()
            }

            Picker("Kind", selection: $model.kind) {
                // The one field with real consequences beyond display: `stik`
                // is what decides whether a player files something under
                // Movies or TV Shows.
                Text("Not set").tag(MediaKind?.none)
                ForEach(MediaKind.allCases, id: \.rawValue) { kind in
                    Text(kind.displayName).tag(MediaKind?.some(kind))
                }
            }

            LabeledContent("Series") {
                TextField("Series name", text: $model.seriesName).labelsHidden()
            }

            HStack {
                LabeledContent("Season") {
                    TextField("—", text: $model.season)
                        .labelsHidden()
                        .frame(maxWidth: 70)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                }
                Spacer(minLength: 16)
                LabeledContent("Episode") {
                    TextField("—", text: $model.episode)
                        .labelsHidden()
                        .frame(maxWidth: 70)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                }
            }

            LabeledContent("Genre") {
                TextField("Genre", text: $model.genre).labelsHidden()
            }

            LabeledContent("Creators") {
                TextField("Comma separated", text: $model.creators).labelsHidden()
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Summary").font(.caption).foregroundStyle(.secondary)
                TextField("One line", text: $model.summary, axis: .vertical)
                    .lineLimit(1...3)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Description").font(.caption).foregroundStyle(.secondary)
                TextField("The long one", text: $model.longDescription, axis: .vertical)
                    .lineLimit(3...8)
            }
        }
    }

    private var artworkSection: some View {
        Section("Artwork") {
            HStack(spacing: 16) {
                Group {
                    if let artwork = model.artwork, let image = platformImage(artwork.data) {
                        image.resizable().aspectRatio(contentMode: .fit)
                    } else {
                        RoundedRectangle(cornerRadius: 6).fill(.quaternary)
                            .overlay { Image(systemName: "photo").foregroundStyle(.tertiary) }
                    }
                }
                .frame(width: 80, height: 120)
                .clipShape(RoundedRectangle(cornerRadius: 6))

                VStack(alignment: .leading, spacing: 8) {
                    if let artwork = model.artwork {
                        Text("\(artwork.format.rawValue.uppercased()) · \(byteCount(artwork.data.count))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("No artwork").font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("Choose Image…") { isImportingArtwork = true }
                        if model.artwork != nil {
                            Button("Remove", role: .destructive) { model.removeArtwork() }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Helpers

    private func openFile(_ url: URL) {
        Task {
            // Held for the duration of the read. The editor keeps the URL
            // afterwards for the eventual save, which re-opens the scope then.
            let scoped = url.startAccessingSecurityScopedResource()
            await model.open(url)
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
    }

    /// Takes a dropped file **in place**.
    ///
    /// `loadFileRepresentation`, which the rest of the app uses, hands back a
    /// temporary copy — right for optimizing into a new file, wrong here,
    /// where the whole job is to change the file the person dragged in. The
    /// in-place variant returns the original and says whether it managed to.
    private func loadDroppedFile(from providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        _ = provider.loadInPlaceFileRepresentation(
            forTypeIdentifier: UTType.item.identifier
        ) { url, isInPlace, _ in
            guard let url else { return }
            Task { @MainActor in
                guard isInPlace else {
                    // A copy would be tagged and then thrown away, which looks
                    // exactly like a save that did nothing.
                    model.reportDropNotInPlace()
                    return
                }
                openFile(url)
            }
        }
        return true
    }

    private func platformImage(_ data: Data) -> Image? {
        #if os(macOS)
        guard let image = NSImage(data: data) else { return nil }
        return Image(nsImage: image)
        #else
        guard let image = UIImage(data: data) else { return nil }
        return Image(uiImage: image)
        #endif
    }

    private func byteCount(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
    }
}
