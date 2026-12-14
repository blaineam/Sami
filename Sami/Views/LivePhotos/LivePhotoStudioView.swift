import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Live Photos, in both directions, without needing to know about drag and drop.
///
/// The quick task still takes dropped animations and videos. This is the
/// screen that says what is possible: pick Live Photos from the library and
/// take them apart, or pick the parts and put a Live Photo together.
struct LivePhotoStudioView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var studio = LivePhotoStudio()
    @State private var pickerItems: [PhotosPickerItem] = []

    @State private var importing: ImportTarget?
    @State private var showingShare = false
    @State private var tab: Tab = .library

    /// One job per tab. They share nothing but the results list, and all four
    /// on one scrolling page read as a single form to fill in top to bottom.
    enum Tab: String, CaseIterable, Identifiable {
        case library, halves, animation, video
        var id: Self { self }

        var title: String {
            switch self {
            case .library: String(localized: "Take Apart")
            case .halves: String(localized: "Combine")
            case .animation: String(localized: "Make Live")
            case .video: String(localized: "Make Animation")
            }
        }
    }

    private enum ImportTarget: Identifiable {
        case still, video, animation, videosToAnimate
        var id: Self { self }

        var types: [UTType] {
            switch self {
            case .still: return [.heic, .jpeg, .image]
            case .video, .videosToAnimate: return [.quickTimeMovie, .mpeg4Movie, .movie]
            case .animation: return [.gif, .png, .webP, .heics, .image]
            }
        }
    }

    /// Miller Suite: a power tool, so a person without the unlock sees the lock panel instead.
    var body: some View {
        ungatedBody.requiresSamiPro(.livePhotoStudio)
    }

    @ViewBuilder private var ungatedBody: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Action", selection: $tab) {
                    ForEach(Tab.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("live.action")
                // Short titles, and a control no wider than they need: the
                // longer ones ran past both edges of the sheet.
                .fixedSize()
                .frame(maxWidth: .infinity)
                .padding(.horizontal)
                .padding(.top, 12)
                .disabled(studio.isWorking)

                Form {
                    switch tab {
                    case .library: fromLibrary
                    case .halves: intoLibrary
                    case .animation: fromAnimation
                    case .video: videoFiles
                    }
                    if !studio.messages.isEmpty || studio.isWorking { status }
                }
                .formStyle(.grouped)
                .disabled(studio.isWorking)
            }
            .navigationTitle("Live Photos")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                if !studio.results.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            showingShare = true
                        } label: {
                            Label("Save \(studio.results.count) File\(studio.results.count == 1 ? "" : "s")…",
                                  systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
            .fileImporter(
                isPresented: Binding(
                    get: { importing != nil },
                    set: { if !$0 { importing = nil } }),
                allowedContentTypes: importing?.types ?? [.item],
                allowsMultipleSelection: importing == .videosToAnimate
            ) { result in
                let target = importing
                importing = nil
                handleImport(result, for: target)
            }
            .sheet(isPresented: $showingShare) { shareSheet }
            .onChange(of: pickerItems) { _, items in
                guard !items.isEmpty else { return }
                let identifiers = items.map(\.itemIdentifier)
                pickerItems = []
                Task { await studio.export(identifiers: identifiers) }
            }
            .onDisappear { studio.discard() }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 620)
        #endif
    }

    // MARK: - Sections

    private var fromLibrary: some View {
        Section {
            Picker("Export as", selection: $studio.output) {
                ForEach(LivePhotoStudio.Output.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("live.exportAs")

            Text(studio.output.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if studio.output == .animated { animationSettings }


            // `.shared()` so each item comes back with its library identifier,
            // which is what reaches the original still and video. Without it
            // the picker hands over only a rendered copy of the photo.
            PhotosPicker(
                selection: $pickerItems,
                maxSelectionCount: 50,
                matching: .livePhotos,
                photoLibrary: .shared()
            ) {
                Label("Choose Live Photos…", systemImage: "livephoto")
            }
        } header: {
            Text("Take Live Photos Apart")
        } footer: {
            Text("Choose Live Photos from your library and save their still, their video, "
                 + "both, or an animation made from the video.")
        }
    }

    private var intoLibrary: some View {
        Section {
            fileRow("Photo", file: studio.pendingStill, target: .still)
            fileRow("Video", file: studio.pendingVideo, target: .video)
            Button {
                Task { await studio.makeFromHalves() }
            } label: {
                Label("Save as Live Photo", systemImage: "livephoto.badge.automatic")
            }
            .disabled(!studio.canMakeFromHalves)
        } header: {
            Text("Combine a Photo and a Video into a Live Photo")
        } footer: {
            Text("The two are given a shared identifier and saved to your library as one "
                 + "Live Photo. The video should be a few seconds long.")
        }
    }

    private var fromAnimation: some View {
        Section {
            fileRow("Animation", file: studio.pendingAnimation, target: .animation)
            if studio.pendingFrameCount > 1 {
                Stepper(
                    "Still from frame \(studio.stillFrameIndex + 1) of \(studio.pendingFrameCount)",
                    value: $studio.stillFrameIndex,
                    in: 0...(studio.pendingFrameCount - 1))
            }
            Button {
                Task { await studio.makeFromAnimation() }
            } label: {
                Label("Save as Live Photo", systemImage: "livephoto.badge.automatic")
            }
            .disabled(!studio.canMakeFromAnimation)
        } header: {
            Text("Make a Live Photo from an Animation")
        } footer: {
            Text("A GIF, animated PNG, animated WebP or HEIC sequence. The first frame is "
                 + "often a blank or a fade — pick the one that should show at rest.")
        }
    }

    private var videoFiles: some View {
        Section {
            animationSettings
            Button {
                importing = .videosToAnimate
            } label: {
                Label("Choose Videos…", systemImage: "film.stack")
            }
        } header: {
            Text("Make an Animation from a Live Photo's Video")
        } footer: {
            Text("For a Live Photo's .mov that is already in Files. For ones still in your "
                 + "library, use Take Apart and export as Animation.")
        }
    }

    private var animationSettings: some View {
        Group {
            Picker("Format", selection: $studio.animatedFormat) {
                ForEach(AnimatedImage.Format.allCases) { Text($0.label).tag($0) }
            }
            .accessibilityIdentifier("live.format")
            HStack {
                Text("Longest edge")
                Slider(value: $studio.longestEdge, in: 120...1080, step: 40)
                Text("\(Int(studio.longestEdge)) px")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 60, alignment: .trailing)
            }
        }
    }

    private var status: some View {
        Section {
            if let activity = studio.activity {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(activity).font(.caption)
                }
            }
            ForEach(studio.messages) { message in
                Label {
                    Text(message.text)
                        .font(.caption)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: message.isFailure
                          ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(message.isFailure ? .orange : .green)
                }
            }
            if !studio.messages.isEmpty, !studio.isWorking {
                Button("Clear") { studio.clearResults() }
                    .buttonStyle(.borderless)
            }
        } header: {
            Text("Results")
        }
    }

    private func fileRow(_ label: String, file: URL?, target: ImportTarget) -> some View {
        LabeledContent(label) {
            HStack {
                Text(file?.lastPathComponent ?? String(localized: "None"))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(file == nil ? .secondary : .primary)
                Button("Choose…") { importing = target }
            }
        }
    }

    @ViewBuilder
    private var shareSheet: some View {
        #if os(iOS)
        ShareSheet(items: studio.results)
        #else
        FileExportView(files: studio.results, onDismiss: { showingShare = false })
        #endif
    }

    // MARK: - Imports

    private func handleImport(_ result: Result<[URL], Error>, for target: ImportTarget?) {
        switch result {
        case .failure(let error):
            studio.reportProblem("The file couldn't be opened: \(error.localizedDescription)")
        case .success(let urls):
            guard let target, let first = urls.first else { return }
            Task {
                switch target {
                case .still: await studio.chooseStill(first)
                case .video: await studio.chooseVideo(first)
                case .animation: await studio.chooseAnimation(first)
                case .videosToAnimate: await studio.animate(urls)
                }
            }
        }
    }
}
