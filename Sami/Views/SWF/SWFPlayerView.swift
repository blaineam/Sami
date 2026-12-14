import LatheSWF
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Flash movies, played and recorded.
///
/// The movie fills the window and can be played — clicked, typed into, got
/// through — while a bar underneath starts, pauses and stops a recording.
/// Settings that change the recording sit in the same bar, so the size of
/// the file is visible before it is made. When a recording ends it is offered
/// to Sami's converters rather than converted here: the choice of format is
/// the same one Sami makes for any other video.
struct SWFPlayerView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    @State private var session = SWFPlayerSession()
    @State private var studio = SWFStudio()
    @State private var importing = false
    @State private var sharing: [URL] = []
    @State private var extracting = false
    @State private var dropTargeted = false
    @State private var thumbnailMovies: [URL] = []
    @State private var showingThumbnails = false

    /// Miller Suite: a power tool, so a person without the unlock sees the lock panel instead.
    var body: some View {
        ungatedBody.requiresSamiPro(.swfStudio)
    }

    @ViewBuilder private var ungatedBody: some View {
        NavigationStack {
            VStack(spacing: 0) {
                stage
                if let recording = session.recording, !session.isRecording {
                    recordingBar(recording)
                }
                if session.webView != nil { controls }
            }
            .background(Color.black)
            .navigationTitle(session.movieName ?? String(localized: "Flash Player"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { toolbar }
            .fileImporter(
                isPresented: $importing,
                allowedContentTypes: [SWFConversion.contentType]
            ) { result in
                if case .success(let url) = result {
                    Task { await session.open(url) }
                }
            }
            .sheet(isPresented: Binding(
                get: { !sharing.isEmpty },
                set: { if !$0 { sharing = [] } }
            )) {
                #if os(iOS)
                ShareSheet(items: sharing)
                #else
                FileExportView(files: sharing, onDismiss: { sharing = [] })
                #endif
            }
            .alert("Flash Player", isPresented: Binding(
                get: { session.notice != nil },
                set: { if !$0 { session.notice = nil } }
            )) {
                Button("OK") { session.notice = nil }
            } message: {
                Text(session.notice ?? "")
            }
            .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
                open(providers)
            }
            .sheet(isPresented: $showingThumbnails) {
                SWFThumbnailView(initialMovies: thumbnailMovies)
            }
            .onDisappear {
                session.discard()
                studio.discard()
            }
            .task(id: appState.flashPlayerMovie) {
                // A movie dropped on the main window and sent here to play;
                // keyed so a player window that is already open picks it up.
                if let movie = appState.flashPlayerMovie {
                    appState.flashPlayerMovie = nil
                    await session.open(movie)
                }
            }
            #if DEBUG
            .task {
                // A UI test asks for the fixture movie to be open already:
                // the system file picker is not something a test can drive.
                if SamiUITestMode.isActive,
                   ProcessInfo.processInfo.arguments.contains("-UITestLoadSWF"),
                   session.phase == .empty {
                    await session.open(SamiUITestMode.Fixtures.swfMovie)
                }
            }
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 640, minHeight: 520)
        #endif
    }

    // MARK: - Stage

    @ViewBuilder
    private var stage: some View {
        ZStack {
            Color.black
            if let webView = session.webView {
                PlayerWebView(webView: webView)
            }
            switch session.phase {
            case .empty:
                emptyState
            case .loading:
                ProgressView("Opening…").tint(.white).foregroundStyle(.white)
            case .failed(let text):
                failure(text)
            case .finishing:
                ProgressView("Finishing the recording…")
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            default:
                EmptyView()
            }
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [8]))
                    .padding(8)
            }
        }
        .overlay(alignment: .topLeading) {
            if session.isRecording { recordingBadge.padding(12) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Open a Flash Movie", systemImage: "play.rectangle.on.rectangle")
        } description: {
            Text("Play a .swf file here, then record it — picture and sound — at up to 4K. Afterwards, turn the recording into any format Sami makes.")
        } actions: {
            Button("Open Movie…") { importing = true }
                .buttonStyle(.borderedProminent)
        }
        .foregroundStyle(.white)
    }

    private func failure(_ text: String) -> some View {
        ContentUnavailableView {
            Label("Couldn't Play This Movie", systemImage: "exclamationmark.triangle")
        } description: {
            Text(text)
        } actions: {
            Button("Open Another…") { importing = true }
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding()
    }

    private var recordingBadge: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(session.phase == .paused ? Color.orange : Color.red)
                .frame(width: 10, height: 10)
            Text(session.phase == .paused ? String(localized: "Paused") : String(localized: "Recording"))
                .font(.caption.weight(.semibold))
            Text(Self.clock(session.elapsed))
                .font(.caption.monospacedDigit())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
    }

    // MARK: - Controls

    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                transport
                Spacer(minLength: 8)
                settings
            }
            VStack(spacing: 10) {
                transport
                settings
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var transport: some View {
        HStack(spacing: 10) {
            switch session.phase {
            case .recording:
                Button { session.pause() } label: {
                    Label("Pause", systemImage: "pause.fill")
                }
                stopButton
            case .paused:
                Button { session.resume() } label: {
                    Label("Resume", systemImage: "record.circle")
                }
                .tint(.red)
                stopButton
            default:
                Button { session.record() } label: {
                    Label("Record", systemImage: "record.circle")
                }
                .tint(.red)
                .disabled(session.phase != .playing)
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Button { session.restart() } label: {
                    Label("Restart Movie", systemImage: "arrow.counterclockwise")
                }
                .disabled(session.phase != .playing)
            }
            if session.isRecording {
                Text(Self.clock(session.elapsed))
                    .font(.body.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    private var stopButton: some View {
        Button { session.stop() } label: {
            Label("Stop", systemImage: "stop.fill")
        }
        .keyboardShortcut(".", modifiers: .command)
    }

    private var settings: some View {
        HStack(spacing: 12) {
            Picker("Resolution", selection: $session.resolution) {
                ForEach(SWFPlayerSession.Resolution.allCases) { option in
                    Text(sizeLabel(option)).tag(option)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("swf.resolution")
            .fixedSize()
            .help("How large the movie is drawn for the recording. Flash is vector art, so larger sizes stay sharp.")

            Picker("Frame Rate", selection: $session.framesPerSecond) {
                Text("30 fps").tag(30)
                Text("60 fps").tag(60)
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("swf.fps")
            .fixedSize()

            Toggle(isOn: $session.speakersOn) {
                Label(session.speakersOn ? String(localized: "Sound On") : String(localized: "Sound Muted"),
                      systemImage: session.speakersOn ? "speaker.wave.2.fill" : "speaker.slash.fill")
            }
            .toggleStyle(.button)
            .help("Mutes the movie here. The recording keeps its sound either way.")
        }
        .labelsHidden()
        .disabled(session.isRecording)
    }

    private func sizeLabel(_ option: SWFPlayerSession.Resolution) -> String {
        guard let header = session.header else { return option.title }
        let size = option.pixelSize(forStageWidth: header.stageWidthInPixels,
                                    height: header.stageHeightInPixels)
        return "\(option.title) — \(size.width)×\(size.height)"
    }

    // MARK: - After recording

    private func recordingBar(_ recording: SWFPlayerSession.Recording) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "film.stack")
                .font(.title2)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text("Recording ready")
                    .font(.headline)
                Text(summary(recording))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(role: .destructive) {
                session.deleteRecording()
            } label: {
                Label("Delete", systemImage: "trash")
            }
            Button {
                sharing = [recording.url]
            } label: {
                Label("Save…", systemImage: "square.and.arrow.down")
            }
            Button {
                convert(recording)
            } label: {
                Label("Convert…", systemImage: "wand.and.stars")
            }
            .buttonStyle(.borderedProminent)
        }
        .buttonStyle(.bordered)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial)
    }

    private func summary(_ recording: SWFPlayerSession.Recording) -> String {
        var parts = [
            Self.clock(recording.seconds),
            "\(recording.pixelWidth)×\(recording.pixelHeight)",
            ByteCountFormatter.string(fromByteCount: recording.bytes, countStyle: .file),
        ]
        parts.append(recording.hasAudio ? "with sound" : "no sound")
        return parts.joined(separator: " · ")
    }

    /// Hands the recording to the quick-task panel — the same one a dropped
    /// video opens — where it can become HEVC, AV1, a GIF, WebP, frames or
    /// just its audio.
    private func convert(_ recording: SWFPlayerSession.Recording) {
        guard appState.beginQuickTask(copying: [recording.url], named: String(localized: "Flash Capture")) else { return }
        #if os(macOS)
        NSApp.activate(ignoringOtherApps: true)
        if let main = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }) {
            main.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
        #else
        dismiss()
        #endif
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        #if os(iOS)
        ToolbarItem(placement: .cancellationAction) {
            Button("Done") { dismiss() }
        }
        #endif
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                importing = true
            } label: {
                Label("Open Movie…", systemImage: "folder")
            }
            .disabled(session.isRecording)

            Button {
                thumbnailMovies = session.stagedMovie.map { [$0] } ?? []
                showingThumbnails = true
            } label: {
                Label("Thumbnails…", systemImage: "photo.on.rectangle")
            }
            .disabled(session.isRecording)
            .help("Cuts still thumbnails from one or many Flash movies, as WebP or another format.")

            Button {
                extract()
            } label: {
                Label("Extract Embedded Media…", systemImage: "square.and.arrow.up.on.square")
            }
            .disabled(session.header == nil || extracting)
            .help("Copies out the pictures and sounds stored inside the movie, as the original files.")
        }
    }

    private func extract() {
        guard let movie = session.stagedMovie else { return }
        extracting = true
        Task {
            studio.clearResults()
            await studio.add([movie])
            await studio.runExtraction()
            extracting = false
            if studio.results.isEmpty {
                let reason = studio.messages.first?.text ?? String(localized: "Nothing could be extracted.")
                session.report(reason)
            } else {
                sharing = studio.results
            }
        }
    }

    private func open(_ providers: [NSItemProvider]) -> Bool {
        guard !session.isRecording, let provider = providers.first else { return false }
        // More than one movie is a batch: it goes to the thumbnail sheet
        // rather than the single-movie player.
        if providers.count > 1 {
            Task {
                let movies = await SWFConversion.movies(in: providers)
                guard !movies.isEmpty else { return }
                thumbnailMovies = movies
                showingThumbnails = true
            }
            return true
        }
        _ = provider.loadInPlaceFileRepresentation(forTypeIdentifier: UTType.item.identifier) { url, _, _ in
            guard let url, SWFConversion.isMovie(url) else { return }
            // Copied before the callback returns: an in-place URL is only
            // promised for its duration.
            let copy = FileManager.default.temporaryDirectory
                .appendingPathComponent("sami-flash-drop-\(UUID().uuidString)-\(url.lastPathComponent)")
            try? FileManager.default.copyItem(at: url, to: copy)
            Task { @MainActor in await session.open(copy) }
        }
        return true
    }

    static func clock(_ seconds: Double) -> String {
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - The web view

#if os(macOS)
private struct PlayerWebView: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#else
private struct PlayerWebView: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#endif
