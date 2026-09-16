import SwiftUI
import UniformTypeIdentifiers

/// Flash movies: take out what is inside them, or record them playing.
///
/// Two buttons, because they are two different answers. Extract is quick and
/// gives back the original files; Capture takes as long as the movie does and
/// gives back what it looks like. The screen says which is which before either
/// runs, and says plainly when Extract finds nothing to take.
struct SWFStudioView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var studio = SWFStudio()
    @State private var importing = false
    @State private var showingShare = false

    var body: some View {
        NavigationStack {
            Form {
                moviesSection
                extractSection
                captureSection
                if studio.isWorking { progressSection }
                if !studio.messages.isEmpty { resultsSection }
            }
            .formStyle(.grouped)
            .navigationTitle("Flash Movies")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                if !studio.results.isEmpty, !studio.isWorking {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            showingShare = true
                        } label: {
                            Label("Save \(studio.results.count) Item\(studio.results.count == 1 ? "" : "s")…",
                                  systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
            .fileImporter(
                isPresented: $importing,
                allowedContentTypes: [SWFConversion.contentType],
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .failure(let error):
                    studio.reportProblem("The file couldn't be opened: \(error.localizedDescription)")
                case .success(let urls):
                    Task { await studio.add(urls) }
                }
            }
            .sheet(isPresented: $showingShare) { shareSheet }
            .onDisappear { studio.discard() }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 640)
        #endif
    }

    // MARK: - Sections

    private var moviesSection: some View {
        Section {
            ForEach(studio.movies) { movie in
                VStack(alignment: .leading, spacing: 2) {
                    Text(movie.name).lineLimit(1).truncationMode(.middle)
                    Text(movie.header.map(SWFConversion.headerSummary)
                         ?? movie.problem ?? "Unreadable")
                        .font(.caption)
                        .foregroundStyle(movie.header == nil ? .orange : .secondary)
                }
                .swipeActions {
                    Button("Remove", role: .destructive) { studio.remove(movie) }
                }
                .contextMenu {
                    Button("Remove", role: .destructive) { studio.remove(movie) }
                }
            }
            Button {
                importing = true
            } label: {
                Label(studio.movies.isEmpty ? "Choose .swf Files…" : "Add .swf Files…",
                      systemImage: "doc.badge.plus")
            }
            .disabled(studio.isWorking)
        } header: {
            Text("Movies")
        }
    }

    private var extractSection: some View {
        Section {
            Button {
                studio.extractAll()
            } label: {
                Label("Extract Media", systemImage: "tray.and.arrow.up")
            }
            .disabled(studio.movies.isEmpty || studio.isWorking)
        } header: {
            Text("Extract")
        } footer: {
            Text("Copies out the pictures and sounds stored inside each movie — JPEG, PNG, "
                 + "MP3, WAV — as the original files, into a folder per movie. Nothing is "
                 + "played. A movie drawn entirely in vector shapes has nothing stored to "
                 + "copy; Capture is the way to get those.")
        }
    }

    private var captureSection: some View {
        Section {
            Picker("Save as", selection: $studio.settings.output) {
                ForEach(SWFConversion.Output.available) { Text($0.label).tag($0) }
            }

            Picker("Length", selection: lengthChoice) {
                Text("One loop of the movie").tag(LengthChoice.timeline)
                Text("Set length").tag(LengthChoice.custom)
            }
            if case .seconds(let seconds) = studio.settings.length {
                Stepper(value: secondsBinding(default: seconds), in: 1...600, step: 1) {
                    LabeledContent("Seconds", value: "\(Int(seconds))")
                }
            }

            Picker("Frame rate", selection: $studio.settings.framesPerSecond) {
                Text("Movie's own").tag(Double?.none)
                ForEach([8.0, 12, 15, 24, 30], id: \.self) { rate in
                    Text("\(Int(rate)) fps").tag(Double?.some(rate))
                }
            }

            Picker("Size", selection: $studio.settings.longestEdge) {
                Text("Movie's own").tag(Int?.none)
                ForEach([240, 320, 480, 640, 800, 1080, 1440], id: \.self) { edge in
                    Text("\(edge) px longest side").tag(Int?.some(edge))
                }
            }

            Button {
                studio.captureAll()
            } label: {
                Label("Capture", systemImage: "record.circle")
            }
            .disabled(studio.movies.allSatisfy { $0.header == nil } || studio.isWorking)
        } header: {
            Text("Capture")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                // One literal, so the bold is Markdown rather than asterisks.
                Text("Plays each movie and records what it draws — vector art, animation and all. **It plays in real time**: a 30-second movie takes about 30 seconds to capture, however fast this device is.")
                if studio.plannedFrames > 0 {
                    Text("With these settings: about \(SWFConversion.formatDuration(studio.plannedSeconds)), "
                         + "\(studio.plannedFrames) frames\(studio.settings.output.isDocument ? " — one page each" : "").")
                }
                Text("Flash movies can contain script. Sami plays them with Ruffle in a hidden web "
                     + "view that is given only the movie, with the player's networking and "
                     + "links turned off.")
                if let problem = studio.renderingProblem {
                    Text(problem).foregroundStyle(.orange)
                }
            }
        }
    }

    private var progressSection: some View {
        Section {
            switch studio.activity {
            case .reading(let name):
                activityRow("Reading \(name)")
            case .extracting(let name):
                activityRow("Extracting from \(name)")
            case let .capturing(name, movie, movies, phase):
                captureProgress(name: name, movie: movie, movies: movies, phase: phase)
            case nil:
                EmptyView()
            }
            if studio.canCancel {
                Button("Cancel", role: .cancel) { studio.cancel() }
            }
        } header: {
            Text("Working")
        }
    }

    @ViewBuilder
    private func captureProgress(
        name: String, movie: Int, movies: Int, phase: SWFConversion.CaptureProgress.Phase
    ) -> some View {
        let prefix = movies > 1 ? "\(movie) of \(movies): " : ""
        switch phase {
        case .starting:
            activityRow("\(prefix)Starting the player for \(name)")
        case let .playing(captured, total):
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: Double(captured), total: Double(max(total, 1)))
                Text("\(prefix)Recording \(name) — frame \(captured) of \(total)")
                    .font(.caption)
                    .monospacedDigit()
            }
        case .checking:
            activityRow("\(prefix)Checking the frames of \(name)")
        case .writing(let fraction):
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: fraction)
                Text("\(prefix)Writing \(name) as \(studio.settings.output.label)")
                    .font(.caption)
            }
        }
    }

    private func activityRow(_ text: String) -> some View {
        HStack {
            ProgressView().controlSize(.small)
            Text(text).font(.caption)
        }
    }

    private var resultsSection: some View {
        Section {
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
            if !studio.isWorking {
                Button("Clear") { studio.clearResults() }
                    .buttonStyle(.borderless)
            }
        } header: {
            Text("Results")
        }
    }

    // MARK: - Length

    private enum LengthChoice: Hashable { case timeline, custom }

    private var lengthChoice: Binding<LengthChoice> {
        Binding(
            get: { studio.settings.length == .timeline ? .timeline : .custom },
            set: { choice in
                switch choice {
                case .timeline: studio.settings.length = .timeline
                case .custom:
                    if studio.settings.length == .timeline { studio.settings.length = .seconds(10) }
                }
            })
    }

    private func secondsBinding(default seconds: Double) -> Binding<Double> {
        Binding(
            get: {
                if case .seconds(let value) = studio.settings.length { return value }
                return seconds
            },
            set: { studio.settings.length = .seconds($0) })
    }

    // MARK: - Sharing

    @ViewBuilder
    private var shareSheet: some View {
        #if os(iOS)
        ShareSheet(items: studio.results)
        #else
        FileExportView(files: studio.results, onDismiss: { showingShare = false })
        #endif
    }
}
