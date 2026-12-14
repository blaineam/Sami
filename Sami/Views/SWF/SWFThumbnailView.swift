import LatheImage
import SwiftUI
import UniformTypeIdentifiers

/// Thumbnails for a batch of Flash movies.
///
/// Movies arrive by drag and drop (or the Add button), the person picks a
/// format, a size and how far into each movie to look, and Ruffle cuts one
/// picture per movie. Pictures stay in staging until they are saved or the
/// sheet closes.
struct SWFThumbnailView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var studio = SWFStudio()
    @State private var importing = false
    @State private var sharing: [URL] = []
    @State private var dropTargeted = false

    /// Movies already in hand when the sheet opens — the ones that were
    /// dropped on the main window.
    let initialMovies: [URL]

    /// Miller Suite: a power tool, so a person without the unlock sees the lock panel instead.
    var body: some View {
        ungatedBody.requiresSamiPro(.swfStudio)
    }

    @ViewBuilder private var ungatedBody: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if studio.movies.isEmpty && !studio.isWorking {
                    emptyState
                } else {
                    form
                }
                actionBar
            }
            .navigationTitle("Flash Thumbnails")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { importing = true } label: { Label("Add Movies…", systemImage: "plus") }
                        .disabled(studio.isWorking)
                }
            }
            .fileImporter(
                isPresented: $importing,
                allowedContentTypes: [SWFConversion.contentType],
                allowsMultipleSelection: true
            ) { result in
                if case .success(let urls) = result { Task { await studio.add(urls) } }
            }
            .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
                Task { await studio.add(await SWFConversion.movies(in: providers)) }
                return true
            }
            .overlay {
                if dropTargeted {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [8]))
                        .padding(8)
                        .allowsHitTesting(false)
                }
            }
            .sheet(isPresented: Binding(get: { !sharing.isEmpty }, set: { if !$0 { sharing = [] } })) {
                #if os(iOS)
                ShareSheet(items: sharing)
                #else
                FileExportView(files: sharing, onDismiss: { sharing = [] })
                #endif
            }
            .task {
                if !initialMovies.isEmpty && studio.movies.isEmpty {
                    await studio.add(initialMovies)
                }
            }
            .onDisappear { studio.discard() }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 560)
        #endif
    }

    // MARK: - Content

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Drop Flash Movies", systemImage: "photo.stack")
        } description: {
            Text("Drop .swf files here to cut a thumbnail from each, as WebP or another format.")
        } actions: {
            Button("Add Movies…") { importing = true }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var form: some View {
        @Bindable var studio = studio
        return Form {
            Section("Movies") {
                ForEach(studio.movies) { movie in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(movie.name).lineLimit(1)
                                .accessibilityIdentifier("swf.thumbnail.movie.\(movie.name)")
                            if let header = movie.header {
                                Text(SWFConversion.headerSummary(header))
                                    .font(.caption).foregroundStyle(.secondary)
                            } else if let problem = movie.problem {
                                Text(problem).font(.caption).foregroundStyle(.red)
                            }
                        }
                        Spacer()
                        Button(role: .destructive) { studio.remove(movie) } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.borderless)
                        .disabled(studio.isWorking)
                        .accessibilityLabel("Remove \(movie.name)")
                    }
                }
            }

            Section("Thumbnail") {
                Picker("Format", selection: $studio.thumbnailSettings.format) {
                    ForEach(SWFConversion.thumbnailFormats, id: \.self) { format in
                        Text(format.description.uppercased()).tag(format)
                    }
                }
                .accessibilityIdentifier("swf.thumbnail.format")

                Picker("Take it", selection: $studio.thumbnailSettings.position) {
                    ForEach(SWFConversion.ThumbnailPosition.allCases) { position in
                        Text(position.label).tag(position)
                    }
                }

                Picker("Size", selection: Binding(
                    get: { studio.thumbnailSettings.longestSide ?? 0 },
                    set: { studio.thumbnailSettings.longestSide = $0 == 0 ? nil : $0 }
                )) {
                    Text("256 px").tag(256)
                    Text("640 px").tag(640)
                    Text("1280 px").tag(1280)
                    Text("Movie's own size").tag(0)
                }

                Toggle("Skip plain frames", isOn: $studio.thumbnailSettings.skipPlainFrames)
                    .accessibilityIdentifier("swf.thumbnail.skipPlain")
                    .help("Keeps looking past that point until a frame isn't mostly one color.")
                if studio.thumbnailSettings.skipPlainFrames {
                    Picker("Look for up to", selection: $studio.thumbnailSettings.searchSeconds) {
                        Text("5 seconds").tag(5.0)
                        Text("10 seconds").tag(10.0)
                        Text("30 seconds").tag(30.0)
                    }
                    .accessibilityIdentifier("swf.thumbnail.search")
                }

                if studio.thumbnailSettings.format.isLossyByDefault {
                    HStack {
                        Text("Quality")
                        Slider(value: $studio.thumbnailSettings.quality, in: 0.5...1)
                    }
                }
                if studio.thumbnailSettings.format.supportsAlpha {
                    Toggle("Keep transparent background", isOn: $studio.thumbnailSettings.transparentBackground)
                }
            }

            if !studio.messages.isEmpty {
                Section("Results") {
                    ForEach(studio.messages) { message in
                        Label(message.text, systemImage: message.isFailure
                              ? "exclamationmark.triangle" : "checkmark.circle")
                            .foregroundStyle(message.isFailure ? Color.orange : Color.primary)
                            .font(.callout)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .disabled(studio.isWorking)
    }

    // MARK: - Action bar

    private var actionBar: some View {
        HStack(spacing: 12) {
            if let activity = studio.activity {
                ProgressView()
                    .controlSize(.small)
                Text(status(for: activity)).font(.callout).lineLimit(1)
                Spacer()
                Button("Cancel") { studio.cancel() }
            } else {
                Text(estimate).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if !studio.results.isEmpty {
                    Button { sharing = studio.results } label: {
                        Label("Save…", systemImage: "square.and.arrow.down")
                    }
                }
                Button {
                    studio.clearResults()
                    studio.thumbnailAll()
                } label: {
                    Label("Make Thumbnails", systemImage: "photo.on.rectangle")
                }
                .buttonStyle(.borderedProminent)
                .disabled(studio.movies.isEmpty)
                .accessibilityIdentifier("swf.thumbnail.make")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var estimate: String {
        let count = studio.movies.filter { $0.header != nil }.count
        guard count > 0 else { return "" }
        let seconds = SWFConversion.thumbnailSeconds(count: count, settings: studio.thumbnailSettings)
        return String(localized: "About \(SWFConversion.formatDuration(seconds)) for \(count) movies")
    }

    private func status(for activity: SWFStudio.Activity) -> String {
        switch activity {
        case .reading(let name): String(localized: "Reading \(name)…")
        case .extracting(let name): String(localized: "Extracting \(name)…")
        case let .thumbnailing(name, movie, movies):
            String(localized: "\(name) — \(movie) of \(movies)")
        case let .capturing(name, movie, movies, _):
            String(localized: "\(name) — \(movie) of \(movies)")
        }
    }
}
