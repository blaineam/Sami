import SwiftUI
import UniformTypeIdentifiers
import Lathe
import LatheLookup
import LatheMeta

#if os(macOS)
import AppKit
#endif

// MARK: - One file in the grid

/// A file as a card: its artwork if it has any, what it will be called, and
/// where it is in the process.
struct TagItemCard: View {
    @Bindable var item: TagItem
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                // A fixed box the picture is drawn INTO. A fill-mode image
                // asks for the width its aspect ratio implies — about 267pt
                // for a 16:9 frame at this height — and a frame around it
                // passes that on, so each card came out wider than its
                // column and the grid overlapped and ran off the pane. As an
                // overlay the image cannot change the box's size.
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: 150)
                    .overlay {
                        if let thumbnail = item.artworkThumbnail {
                            Image(thumbnail, scale: 1, label: Text(item.displayName))
                                .resizable().scaledToFill()
                        } else {
                            Rectangle()
                                .fill(.quaternary)
                                .overlay {
                                    Image(systemName: "film")
                                        .font(.largeTitle)
                                        .foregroundStyle(.tertiary)
                                }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6))

                statusBadge
                    .padding(6)
            }

            // The title it will be written with, falling back to the filename
            // — which is what it currently is.
            Text(item.title.isEmpty ? item.displayName : item.title)
                .font(.callout.weight(.medium))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let episode = episodeLabel {
                Text(episode)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Text(item.displayName)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Every label is pinned to the cell's width. A Text left to size
        // itself takes its natural width, which for a long episode title is
        // wider than the column — and it then overflows on BOTH sides,
        // colliding with the cards either side of it.
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isSelected ? AnyShapeStyle(.selection) : AnyShapeStyle(.clear)))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear),
                              lineWidth: 2))
        .contentShape(.rect)
    }

    private var episodeLabel: String? {
        guard let season = Int(item.season), let episode = Int(item.episode) else { return nil }
        return String(format: "S%02dE%02d", season, episode)
    }

    @ViewBuilder
    private var statusBadge: some View {
        if item.isSaving {
            // The phase's own fraction, the same number the progress bar's
            // text shows; an overall figure here beside a per-phase one
            // there read as two different answers.
            ProgressView(value: item.saveProgress?.phaseFraction ?? 0)
                .progressViewStyle(.circular)
                .controlSize(.small)
                .padding(4)
                .background(.ultraThinMaterial, in: Circle())
        } else {
            statusSymbol
        }
    }

    @ViewBuilder
    private var statusSymbol: some View {
        switch item.status {
        case .untagged:
            EmptyView()
        case .edited:
            badge("pencil.circle.fill", .orange)
        case .written:
            badge("checkmark.circle.fill", .green)
        case .failed:
            badge("exclamationmark.triangle.fill", .red)
        }
    }

    private func badge(_ symbol: String, _ color: Color) -> some View {
        Image(systemName: symbol)
            .font(.title3)
            .foregroundStyle(.white, color)
            .shadow(radius: 2)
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
}

// MARK: - One file's tags

/// The inspector for a single file: what it says, what it will say, and the
/// candidates if a lookup has run.
struct TagInspector: View {
    @Bindable var item: TagItem

    var body: some View {
        Form {
            Section {
                Text(item.displayName)
                    .font(.headline)
                    .lineLimit(2)
                    .truncationMode(.middle)
                if let store = item.store {
                    Text("Tags stored as \(store.description)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let written = item.writtenTo {
                    Label("Written to \(written.lastPathComponent)", systemImage: "checkmark.circle")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            }

            if let problem = item.problem {
                Section {
                    Label {
                        Text(problem).font(.caption).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                }
            }

            Section("Look Up") {
                TextField("Search for", text: $item.searchText)
                    .onSubmit { Task { await item.lookUp(kind: .unknown) } }
                HStack {
                    Button("Search") { Task { await item.lookUp(kind: .unknown) } }
                        .disabled(item.isSearching || !item.hasAPIKey)
                    if item.isSearching { ProgressView().controlSize(.small) }
                    Spacer(minLength: 0)
                }
            }

            if !item.candidates.isEmpty {
                Section("Matches") {
                    ForEach(item.candidates) { match in
                        Button {
                            Task { await item.choose(match) }
                        } label: {
                            CandidateRow(
                                match: match,
                                thumbnail: item.thumbnails[match.id],
                                isChosen: item.selectedCandidate?.id == match.id)
                        }
                        .buttonStyle(.plain)
                        .task(id: match.id) { await item.loadThumbnail(for: match) }
                    }
                }
            }

            TagFields(item: item)
            ArtworkSection(item: item)
            ChapterSection(item: item)

            Section {
                HStack {
                    if item.hasChanges {
                        Button("Revert") { item.revert() }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// The cover.
///
/// Its own section because it is the one tag that is a file rather than a
/// string: it comes from a lookup, from another image on disk, or from a frame
/// of the video itself — and that last one is the option people actually want
/// for something with no poster anywhere.
struct ArtworkSection: View {
    @Bindable var item: TagItem
    @State private var isImporting = false
    @State private var isGrabbingFrame = false

    var body: some View {
        Section("Artwork") {
            HStack(alignment: .top, spacing: 16) {
                Group {
                    if let thumbnail = item.artworkThumbnail {
                        Image(thumbnail, scale: 1, label: Text(item.displayName))
                            .resizable().aspectRatio(contentMode: .fit)
                    } else {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(.quaternary)
                            .overlay {
                                Image(systemName: "photo").foregroundStyle(.tertiary)
                            }
                    }
                }
                .frame(width: 84, height: 126)
                .clipShape(RoundedRectangle(cornerRadius: 6))

                VStack(alignment: .leading, spacing: 8) {
                    if let artwork = item.artwork {
                        Text("\(artwork.format.rawValue.uppercased()) · \(byteCount(artwork.data.count))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("No artwork").font(.caption).foregroundStyle(.secondary)
                    }

                    Button("Choose Image…") { isImporting = true }

                    if item.canGrabFrame {
                        Button {
                            isGrabbingFrame = true
                            Task {
                                await item.useFrameAsArtwork()
                                isGrabbingFrame = false
                            }
                        } label: {
                            if isGrabbingFrame {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("Use a Frame")
                            }
                        }
                        .disabled(isGrabbingFrame)
                    }

                    if item.artwork != nil {
                        Button("Remove", role: .destructive) { item.removeArtwork() }
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            // The picker's grant covers this URL while it is held, so the
            // bytes have to be read now rather than remembered as a path.
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url) { item.setArtwork(from: data) }
        }
    }

    private func byteCount(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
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
}

/// The editable fields, shared by the single-file inspector and anywhere else
/// that edits one file's tags.
struct TagFields: View {
    @Bindable var item: TagItem

    var body: some View {
        Section("Tags") {
            LabeledContent("Title") {
                TextField("Title", text: $item.title).labelsHidden()
                    .accessibilityIdentifier("tags.field.title")
            }

            Picker("Kind", selection: $item.kind) {
                // The field with consequences beyond display: `stik` decides
                // whether a player files this under Movies or TV Shows.
                Text("Not set").tag(MediaKind?.none)
                ForEach(MediaKind.allCases, id: \.rawValue) { kind in
                    Text(kind.displayName).tag(MediaKind?.some(kind))
                }
            }

            LabeledContent("Series") {
                TextField("Series name", text: $item.seriesName).labelsHidden()
            }

            HStack {
                LabeledContent("Season") {
                    TextField("—", text: $item.season).labelsHidden().frame(maxWidth: 60)
                }
                Spacer(minLength: 12)
                LabeledContent("Episode") {
                    TextField("—", text: $item.episode).labelsHidden().frame(maxWidth: 60)
                }
            }

            LabeledContent("Genre") {
                TextField("Genre", text: $item.genre).labelsHidden()
            }

            LabeledContent("Creators") {
                TextField("Comma separated", text: $item.creators).labelsHidden()
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Summary").font(.caption).foregroundStyle(.secondary)
                TextField("One line", text: $item.summary, axis: .vertical).lineLimit(1...3)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Description").font(.caption).foregroundStyle(.secondary)
                TextField("The long one", text: $item.longDescription, axis: .vertical)
                    .lineLimit(2...6)
            }
        }
    }
}

struct CandidateRow: View {
    let match: MetadataMatch
    let thumbnail: Data?
    let isChosen: Bool

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let thumbnail, let image = platformImage(thumbnail) {
                    image.resizable().aspectRatio(contentMode: .fill)
                } else {
                    RoundedRectangle(cornerRadius: 3).fill(.quaternary)
                }
            }
            .frame(width: 32, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 3))

            VStack(alignment: .leading, spacing: 2) {
                Text(match.title).font(.callout.weight(.medium)).lineLimit(1)
                HStack(spacing: 6) {
                    if let year = match.year {
                        Text(String(year)).font(.caption2).foregroundStyle(.secondary)
                    }
                    if let kind = match.kind {
                        Text(kind.displayName).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
            if isChosen { Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint) }
        }
        .contentShape(.rect)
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
}

// MARK: - Several files at once

/// Editing a selection.
///
/// Only the fields that are sensible to share: a season's worth of episodes
/// usually wants one genre and one series name, and never wants one episode
/// number. Each field is applied on demand rather than continuously, so
/// selecting several files does not immediately overwrite anything.
struct MultipleSelectionInspector: View {
    let items: [TagItem]

    @State private var seriesName = ""
    @State private var genre = ""
    @State private var creators = ""
    @State private var kind: MediaKind?
    @State private var chapterMinutes = 5

    var body: some View {
        Form {
            Section {
                Text("\(items.count) files selected")
                    .font(.headline)
                    .accessibilityIdentifier("tags.multiple.count")
                Text("Set a field for all of them. Titles, season and episode numbers stay per-file — they are what tells these files apart.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Apply To All") {
                applyRow("Series", text: $seriesName) { $0.seriesName = seriesName }
                applyRow("Genre", text: $genre) { $0.genre = genre }
                applyRow("Creators", text: $creators) { $0.creators = creators }

                HStack {
                    Picker("Kind", selection: $kind) {
                        Text("Not set").tag(MediaKind?.none)
                        ForEach(MediaKind.allCases, id: \.rawValue) { value in
                            Text(value.displayName).tag(MediaKind?.some(value))
                        }
                    }
                    Button("Apply") {
                        for item in items { item.kind = kind }
                    }
                }
            }

            Section("Numbering") {
                Button("Number Episodes In Order") {
                    // What a folder of correctly-ordered but unnumbered files
                    // needs, and the one bulk edit that is per-file by nature.
                    for (offset, item) in items.enumerated() where item.episode.isEmpty {
                        item.episode = String(offset + 1)
                    }
                }
                Text("Fills empty episode numbers in the order shown.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Section("Chapters") {
                let chapterable = items.filter(\.canEditChapters)
                HStack {
                    Stepper("Every \(chapterMinutes) min", value: $chapterMinutes, in: 1...120)
                    Button("Apply") {
                        for item in chapterable {
                            item.fillChapters(everyMinutes: Double(chapterMinutes))
                        }
                    }
                    .disabled(chapterable.isEmpty)
                }
                // Per file, because every file is a different length.
                Text(chapterable.count == items.count
                     ? String(localized: "Replaces each file's chapters with evenly spaced ones, across its own length.")
                     : "\(chapterable.count) of \(items.count) files can have chapters — only MP4, M4V, MOV and M4A files can.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }

    private func applyRow(
        _ label: String, text: Binding<String>, apply: @escaping (TagItem) -> Void
    ) -> some View {
        HStack {
            LabeledContent(label) {
                TextField(label, text: text).labelsHidden()
            }
            Button("Apply") { for item in items { apply(item) } }
                .disabled(text.wrappedValue.isEmpty)
        }
    }
}

// MARK: - Writing

/// What the write is going to do, decided before it happens.
struct WriteOptionsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let batch: TagBatch
    let settings: OptimizationSettings

    @State private var overwriteOriginals = true
    @State private var destination: URL?
    @State private var convert = false
    @State private var renameToTitle = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Write Tags")
                .font(.title3.weight(.semibold))

            Text("\(batch.targets.count) file\(batch.targets.count == 1 ? "" : "s") — \(batch.selection.isEmpty ? "everything, since nothing is selected" : "the current selection").")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Picker("", selection: $overwriteOriginals) {
                Text("Change the original files").tag(true)
                Text("Write copies to another folder").tag(false)
            }
            // A radio group is macOS-only. Inline is the closest thing on a
            // phone: both show the options and the choice at once, which is
            // the point — this decides whether files are overwritten.
            #if os(macOS)
            .pickerStyle(.radioGroup)
            #else
            .pickerStyle(.inline)
            #endif
            .labelsHidden()

            if !overwriteOriginals {
                HStack {
                    Text(destination?.path ?? String(localized: "No folder chosen"))
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(destination == nil ? .secondary : .primary)
                    Spacer(minLength: 0)
                    Button("Choose…") { chooseFolder() }
                }
            }

            Divider()

            Toggle("Convert with Sami's settings first", isOn: $convert)
            Text("Tags go into the converted file. The other order would lose them — an encode rebuilds the container and does not carry arbitrary tags across.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if convert && overwriteOriginals {
                Label {
                    Text("Converted files are written beside the originals, which are left alone. A conversion is a new file, not an edit.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "info.circle").foregroundStyle(.secondary)
                }
            }

            Divider()

            Toggle("Rename files to their titles", isOn: $renameToTitle)
            Text("After a successful write, a film becomes “Title.ext” and an episode “Series - S01E02 - Title.ext”. A file whose name already matches, or whose new name is taken, is left as it is.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Write") {
                    let target: TagBatch.Destination = overwriteOriginals
                        ? .inPlace
                        : .folder(destination ?? FileManager.default.temporaryDirectory)
                    dismiss()
                    Task {
                        await batch.write(
                            to: target, convert: convert, settings: settings,
                            renameToTitle: renameToTitle)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!overwriteOriginals && destination == nil)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func chooseFolder() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Choose")
        if panel.runModal() == .OK { destination = panel.url }
        #endif
    }
}
