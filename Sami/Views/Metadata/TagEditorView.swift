import SwiftUI
import UniformTypeIdentifiers
import Lathe
import LatheLookup
import LatheMeta

#if os(macOS)
import AppKit
#endif

/// The tagging workspace.
///
/// A grid of files on the left, grouped the way they will end up in a library —
/// each series together, films in their own pile — and an inspector on the
/// right for whatever is selected. The grouping comes from the filenames, which
/// is what there is to go on: the reason to be in this screen is that the files
/// have no tags yet.
///
/// Everything is a batch. Look tags up for the whole pile, correct the two the
/// parser got wrong, then write once. Nothing touches a file until the write,
/// and the write is where it is decided whether the originals are changed, a
/// copy is made, or the files are converted on the way.
struct TagEditorView: View {
    @Environment(AppState.self) private var appState

    @State private var batch = TagBatch()
    @State private var isImportingFiles = false
    @State private var isImportingTagSource = false
    @State private var isDropTargeted = false
    @State private var apiKeyDraft = ""
    @State private var showingWrite = false
    @State private var showingInspector = true

    private static let taggableTypes: [UTType] = [
        .movie, .video, .mpeg4Movie, .quickTimeMovie, .audio, .mp3, .mpeg4Audio,
        .image, .jpeg, .png, .heic, .tiff, .pdf
    ]

    private static let columns = [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 16)]

    /// Miller Suite: a power tool, so a person without the unlock sees the lock panel instead.
    var body: some View {
        ungatedBody.requiresSamiPro(.tagEditor)
    }

    @ViewBuilder private var ungatedBody: some View {
        // Two panes on a Mac, one on a phone. A 300pt inspector beside a grid
        // does not fit a phone at all, so iOS gets the grid and brings the
        // inspector up over it for whatever is selected.
        //
        // The Mac uses the system inspector rather than `HSplitView`. The
        // split view sized itself to its content and was centred in the
        // window, so both panes sat in a band across the middle with empty
        // space above and below; the inspector column always runs the full
        // height, and is the pane Finder and Xcode use for this job.
        #if os(macOS)
        grid
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            .inspector(isPresented: $showingInspector) {
                inspector
                    .frame(maxHeight: .infinity)
                    .inspectorColumnWidth(min: 300, ideal: 340, max: 460)
            }
        .toolbar { toolbarContent }
        .navigationTitle("Tag Editor")
        .fileImporter(
            isPresented: $isImportingTagSource,
            allowedContentTypes: Self.taggableTypes
        ) { result in
            guard case .success(let url) = result else { return }
            Task { await batch.importTags(from: url) }
        }
        .sheet(isPresented: $showingWrite) {
            WriteOptionsSheet(batch: batch, settings: appState.settings)
        }
        .task { await seedLaunchFiles() }
        #else
        grid
            .toolbar { toolbarContent }
            .navigationTitle("Tag Editor")
            .fileImporter(
                isPresented: $isImportingFiles,
                allowedContentTypes: Self.taggableTypes,
                allowsMultipleSelection: true
            ) { result in
                guard case .success(let urls) = result else { return }
                Task { await batch.add(urls) }
            }
            .fileImporter(
                isPresented: $isImportingTagSource,
                allowedContentTypes: Self.taggableTypes
            ) { result in
                guard case .success(let url) = result else { return }
                Task { await batch.importTags(from: url) }
            }
            .sheet(isPresented: $showingWrite) {
                WriteOptionsSheet(batch: batch, settings: appState.settings)
            }
            .sheet(isPresented: Binding(
                get: { !batch.selection.isEmpty },
                set: { if !$0 { batch.selection.removeAll() } }
            )) {
                NavigationStack {
                    inspector
                        .navigationTitle("Tags")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { batch.selection.removeAll() }
                            }
                        }
                }
            }
            .task { await seedLaunchFiles() }
        #endif
    }

    /// Asks for files to tag — or, on a Mac, a folder to tag everything in.
    ///
    /// An open panel of AppKit's own rather than `fileImporter`: with
    /// `.folder` among its types the SwiftUI importer did not present at all
    /// on macOS, and the panel is where the folder choice belongs anyway.
    /// The panel's URLs come with their access already granted, and
    /// `TagBatch` keeps a folder's grant for as long as it holds the files.
    private func presentAddFiles() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        // `.folder` must be listed too: without it the panel only ever
        // navigates into a folder, and the Add button never enables on one.
        panel.allowedContentTypes = Self.taggableTypes + [.folder]
        panel.message = String(localized: "Choose files, or a folder to tag everything inside it.")
        panel.prompt = String(localized: "Add")
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { await batch.add(urls) }
        #else
        isImportingFiles = true
        #endif
    }

    /// App Store screenshots: the editor with files in it, from the media the
    /// capture leaves in the container before launching. A UI-test launch
    /// gets its own fixture clip and song.
    private func seedLaunchFiles() async {
        guard batch.items.isEmpty else { return }
        if SamiScreenshotMode.isActive {
            await batch.add(SamiScreenshotMode.demoTagFiles)
        }
        #if DEBUG
        if SamiUITestMode.isActive {
            await SamiUITestMode.timedFixtures?.value
            await batch.add(SamiUITestMode.Fixtures.tagFiles)
        }
        #endif
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup {
            Button {
                presentAddFiles()
            } label: {
                Label("Add Files", systemImage: "plus")
            }
            .accessibilityIdentifier("tags.add")

            Button {
                Task { await batch.findTags() }
            } label: {
                Label("Find Tags", systemImage: "sparkle.magnifyingglass")
            }
            .accessibilityIdentifier("tags.find")
            .disabled(batch.items.isEmpty || batch.isWorking || !batch.hasAPIKey)

            // `square.and.arrow.down` and `square.and.arrow.down.on.square`
            // are all but indistinguishable at toolbar size, and these two do
            // opposite things — one reads tags from another file, the other
            // writes tags into these ones. Different symbols, and the titles
            // stay visible rather than hiding behind a hover.
            Button {
                isImportingTagSource = true
            } label: {
                Label("Copy From File…", systemImage: "arrow.down.doc")
            }
            .disabled(batch.items.isEmpty || batch.isWorking)
            .help("Copies the descriptive tags out of another file into these.")

            // On iOS these two live in a card's context menu only: seven
            // toolbar items overflow an iPhone's navigation bar into a menu,
            // and Write Tags is the one action that must stay on the bar.
            #if os(macOS)
            // One well-tagged file as the baseline for the rest: copy from
            // the selected item, paste onto a selection. Title, season and
            // episode are left alone on paste; the rest comes across.
            Button {
                batch.copyTags()
            } label: {
                Label("Copy Tags", systemImage: "doc.on.doc")
            }
            .accessibilityIdentifier("tags.copy")
            .disabled(!batch.canCopyTags || batch.isWorking)
            .help("Keeps the selected file's tags, to paste onto others.")

            Button {
                batch.pasteTags()
            } label: {
                Label("Paste Tags", systemImage: "doc.on.clipboard")
            }
            .accessibilityIdentifier("tags.paste")
            .disabled(!batch.canPasteTags)
            .help("Puts the copied tags onto the selected files, leaving each one's title, season and episode as they are.")
            #endif

            Button {
                showingWrite = true
            } label: {
                Label("Write Tags…", systemImage: "tray.and.arrow.down.fill")
            }
            .accessibilityIdentifier("tags.write")
            .disabled(batch.items.isEmpty || batch.isWorking)
            .help("Writes the edited tags into the files.")

            // Removing takes files OUT OF THE LIST. It never deletes anything
            // from disk, which is why it is not styled as destructive — a red
            // button here would suggest it does.
            Button {
                removeSelection()
            } label: {
                Label(
                    batch.selection.isEmpty ? String(localized: "Clear List") : String(localized: "Remove"),
                    systemImage: batch.selection.isEmpty ? "xmark.circle" : "minus.circle")
            }
            .disabled(batch.items.isEmpty || batch.isWorking)
            .help("Takes files out of this list. Nothing on disk is touched.")
        }

        #if os(macOS)
        ToolbarItem {
            Button {
                showingInspector.toggle()
            } label: {
                Label("Inspector", systemImage: "sidebar.trailing")
            }
            .help(showingInspector ? String(localized: "Hides the tag inspector.") : String(localized: "Shows the tag inspector."))
        }
        #endif
    }

    // MARK: - Grid

    private var grid: some View {
        VStack(spacing: 0) {
            if !batch.hasAPIKey { apiKeyBanner }
            if batch.isWorking { progressBar }

            if batch.items.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24, pinnedViews: [.sectionHeaders]) {
                        ForEach(batch.groups) { group in
                            Section {
                                LazyVGrid(columns: Self.columns, spacing: 16) {
                                    ForEach(group.items) { item in
                                        TagItemCard(
                                            item: item,
                                            isSelected: batch.selection.contains(item.id)
                                        )
                                        .onTapGesture { select(item) }
                                        .accessibilityElement(children: .combine)
                                        .accessibilityAddTraits(.isButton)
                                        .accessibilityIdentifier("tags.item.\(item.displayName)")
                                        .contextMenu {
                                            Button("Write Tags to This File") {
                                                Task { await item.save() }
                                            }
                                            .disabled(!item.hasChanges)
                                            Divider()
                                            Button("Copy Tags") {
                                                batch.selection = [item.id]
                                                batch.copyTags()
                                            }
                                            Button("Paste Tags") {
                                                if !batch.selection.contains(item.id) {
                                                    batch.selection = [item.id]
                                                }
                                                batch.pasteTags()
                                            }
                                            .disabled(batch.copiedTags == nil)
                                            Divider()
                                            Button("Remove from List") { remove(item) }
                                            #if os(macOS)
                                            if let url = item.url {
                                                Button("Reveal in Finder") {
                                                    NSWorkspace.shared
                                                        .activateFileViewerSelecting([url])
                                                }
                                            }
                                            #endif
                                        }
                                    }
                                }
                                .padding(.horizontal)
                            } header: {
                                groupHeader(group)
                            }
                        }
                    }
                    .padding(.vertical)
                    // Content hugs the top. Without this the grid is laid out
                    // at its natural height and then centred in whatever space
                    // it was given, so a handful of files float in the middle
                    // of an empty window.
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if !batch.report.isEmpty { reportFooter }
        }
        // The whole pane, not just as much of it as the content needs. A VStack
        // sizes to its content and is then centred by its parent, which is why
        // the grid appeared squashed into a band until selecting something
        // forced a re-layout.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            addDropped(providers)
        }
        // The Delete key as a menu command is a Mac idea; iOS has no such
        // command and refuses to compile the modifier.
        #if os(macOS)
        .onDeleteCommand { removeSelection() }
        #endif
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [8]))
                    .padding(8)
            }
        }
    }

    private func groupHeader(_ group: TagBatch.Group) -> some View {
        HStack(spacing: 8) {
            Image(systemName: group.isFilms ? "film" : "tv")
                .foregroundStyle(.secondary)
            // The films pile is keyed by an English constant; a series is
            // named by its files and is shown as it is.
            Text(group.isFilms ? String(localized: "Films") : group.name)
                .font(.headline)
            Text("\(group.items.count)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.quaternary, in: Capsule())
            Spacer(minLength: 0)
            Button("Select") {
                batch.selection = Set(group.items.map(\.id))
            }
            // `.link` is macOS-only; `.borderless` reads the same on both and
            // is the one style that exists everywhere.
            .buttonStyle(.borderless)
            .font(.caption)
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
        .background(.bar)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Files", systemImage: "tag")
        } description: {
            Text("Add videos, songs, images or PDFs — or drop a folder's worth here. Files that look like episodes are grouped by series automatically.")
        } actions: {
            Button("Add Files…") { presentAddFiles() }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var apiKeyBanner: some View {
        // Settable here rather than only in Settings: needing one is discovered
        // in this window, and sending someone out of it to fix that loses the
        // pile of files they just assembled.
        VStack(alignment: .leading, spacing: 8) {
            Label("Add a TMDb API key to look tags up", systemImage: "key")
                .font(.callout.weight(.medium))
            Text("Free, and yours — Sami does not ship one. Tags can still be typed without it.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                SecureField("API key or read access token", text: $apiKeyDraft)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 320)
                Button("Save") {
                    LatheMetadata.apiKey = apiKeyDraft.trimmingCharacters(
                        in: .whitespacesAndNewlines)
                    apiKeyDraft = ""
                }
                .disabled(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Link("Get one", destination: URL(
                    string: "https://www.themoviedb.org/settings/api")!)
                    .font(.caption)
                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .background(.yellow.opacity(0.12))
    }

    private var progressBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(activityText)
                    .font(.caption)
                Spacer(minLength: 0)
                if batch.total > 0 {
                    Text("\(batch.completed) of \(batch.total)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Button("Cancel") { batch.cancel() }
                    .controlSize(.small)
                    .disabled(batch.cancelRequested)
                    .accessibilityIdentifier("tags.cancel")
            }
            ProgressView(
                value: min(batch.progressValue, Double(max(batch.total, 1))),
                total: Double(max(batch.total, 1)))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    /// The batch's activity, with the phase and percentage of the file in
    /// flight when one is being written.
    private var activityText: String {
        guard let item = batch.writing, let stage = item.saveProgress else {
            return batch.activity ?? String(localized: "Working…")
        }
        let name = item.displayName
        switch stage {
        case .writingInPlace(let fraction):
            return String(localized: "Writing tags into \(name) — \(Int(fraction * 100))%")
        case .fetching(let fraction):
            return String(localized: "Fetching \(name) — \(Int(fraction * 100))%")
        case .rewriting(let fraction):
            return String(localized: "Rewriting \(name) — \(Int(fraction * 100))%")
        case .copyingBack(let fraction):
            return String(localized: "Copying \(name) back — \(Int(fraction * 100))%")
        }
    }

    private var reportFooter: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(batch.report.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(8)
        }
        .frame(maxHeight: 110)
        .background(.quinary)
    }

    // MARK: - Inspector

    @ViewBuilder
    private var inspector: some View {
        if batch.selectedItems.count == 1, let item = batch.selectedItems.first {
            TagInspector(item: item)
        } else if batch.selectedItems.count > 1 {
            MultipleSelectionInspector(items: batch.selectedItems)
        } else {
            ContentUnavailableView(
                "Nothing Selected",
                systemImage: "sidebar.right",
                description: Text("Select a file to edit its tags, or several to edit them together."))
        }
    }

    // MARK: - Actions

    private func remove(_ item: TagItem) {
        batch.remove([item.id])
    }

    /// Removes the selection, or empties the list when nothing is selected.
    ///
    /// Same rule as every other action in this window: no selection means all
    /// of them. Nothing is deleted from disk either way.
    private func removeSelection() {
        if batch.selection.isEmpty {
            batch.removeAll()
        } else {
            batch.remove(batch.selection)
        }
    }

    private func select(_ item: TagItem) {
        #if os(macOS)
        if NSEvent.modifierFlags.contains(.command) {
            if batch.selection.contains(item.id) {
                batch.selection.remove(item.id)
            } else {
                batch.selection.insert(item.id)
            }
            return
        }
        #endif
        batch.selection = [item.id]
        #if os(macOS)
        showingInspector = true
        #endif
    }

    private func addDropped(_ providers: [NSItemProvider]) -> Bool {
        // In place, not the temporary copy: these files are going to be
        // written to, and a copy would be tagged and then discarded.
        let group = DispatchGroup()
        let collected = URLBox()
        for provider in providers {
            group.enter()
            _ = provider.loadInPlaceFileRepresentation(
                forTypeIdentifier: UTType.item.identifier
            ) { url, isInPlace, _ in
                defer { group.leave() }
                guard let url, isInPlace else { return }
                collected.add(url)
            }
        }
        group.notify(queue: .main) {
            Task { await batch.add(collected.all) }
        }
        return true
    }

    /// Somewhere for the drop callbacks to put their URLs. They arrive on
    /// arbitrary threads, so the array needs a lock rather than hope.
    private final class URLBox: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: [URL] = []
        func add(_ url: URL) {
            lock.lock(); defer { lock.unlock() }
            // A folder expands to what is inside it: dropping a season's
            // directory is the whole point. The batch does the listing, the
            // same way as for a folder chosen in the open panel.
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            urls.append(url)
        }
        var all: [URL] {
            lock.lock(); defer { lock.unlock() }
            return urls
        }
    }
}

