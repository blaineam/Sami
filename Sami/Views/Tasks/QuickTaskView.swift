// `LatheAudio` by name as well as the umbrella: referring to one of its
// enum cases needs the defining module imported, and Sami has an
// `AudioCodec` of its own that an unqualified reference would collide with.
import Lathe
import LatheAudio
// Named because this file compares `PHAuthorizationStatus` cases, and
// member-import visibility needs the module that defines them.
import Photos
import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// Quick task view for drag & drop / open with scenarios
/// Shows dropped/opened files with compact settings and run button
struct QuickTaskView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext

    @State private var isProcessing = false
    // What an optimize run is doing, and what it could not do. A video
    // encode can take minutes — AV1 especially — and a disabled button with
    // nothing else on screen reads as a click that did nothing.
    @State private var optimizeActivity: String?
    @State private var optimizeFile: String?
    @State private var optimizeNote: String?
    @State private var optimizeProgress = CombineProgress()
    @State private var failures: [String] = []
    @State private var skipNotes: [String] = []
    @State private var completedFiles: [URL] = []
    @State private var skippedFiles: [URL] = []
    @State private var totalSavings: Int64 = 0
    @State private var showingExport = false

    // Quality settings
    @State private var imageQuality: Double = 0.85
    @State private var visuallyLosslessImages = false
    @State private var videoCodec: VideoCodec = .hevc
    @State private var maxVideoResolution: VideoResolution = .fhd1080
    @State private var videoQuality: Double = 0.7
    @State private var visuallyLosslessVideo = false
    @State private var pdfQuality: Double = 0.8

    // What to do with the files. Extraction is a different *kind* of
    // operation from optimization — it produces a different sort of file
    // rather than a smaller one — so it is a mode rather than a setting.
    @State private var mode: QuickMode = .optimize
    @State private var frameCount: Double = 12
    @State private var extracted: [URL] = []
    @State private var audioFormat: AudioConversion.Format = .aac
    @State private var audioFidelity: AudioConversion.Fidelity = .high
    @State private var animatedFormat: AnimatedImage.Format = .gif
    @State private var animatedLongestEdge: Double = Double(AnimatedImage.defaultLongestEdge)
    @State private var livePhotoSaved = 0

    // Combine: many images in, one file out.
    @State private var combineOptions = FrameComposition.Options()
    @State private var combineOrder: [URL] = []
    @State private var combineProblem: String?
    @State private var combineProgress = CombineProgress()
    @State private var showingImageImporter = false

    /// What the quick task is going to do.
    enum QuickMode: String, CaseIterable, Identifiable {
        case optimize
        case frames
        case audio
        /// Format-to-format audio conversion.
        ///
        /// Separate from ``audio`` rather than a setting on it, because the two
        /// answer different questions and accept different inputs. Extraction
        /// takes a *video* and gives back its soundtrack unchanged in kind;
        /// conversion takes anything with sound in it — an audio file included
        /// — and gives back a chosen format at a chosen bitrate. Folding them
        /// together would mean a mode whose file list changes meaning depending
        /// on a picker further down the sheet.
        case convertAudio
        /// An animated image becomes a Live Photo in the library.
        case livePhoto
        /// A video — a Live Photo's own paired video included — becomes an
        /// animated image.
        case animate
        /// Several images become one file: an animation, a video, a PDF or a
        /// comic archive. The reverse of ``frames``.
        case combine

        var id: String { rawValue }

        var label: String {
            switch self {
            case .optimize: return String(localized: "Optimize")
            case .frames: return String(localized: "Frames")
            case .audio: return String(localized: "Extract")
            case .convertAudio: return String(localized: "Convert")
            case .livePhoto: return String(localized: "Live Photo")
            case .animate: return String(localized: "Animate")
            case .combine: return String(localized: "Combine")
            }
        }

        var action: String {
            switch self {
            case .optimize: return String(localized: "Optimize")
            case .frames: return String(localized: "Extract Frames")
            case .audio: return String(localized: "Extract Audio")
            case .convertAudio: return String(localized: "Convert Audio")
            case .livePhoto: return String(localized: "Make Live Photos")
            case .animate: return String(localized: "Make Animation")
            case .combine: return String(localized: "Combine")
            }
        }
    }

    /// Only videos can be taken apart, so the choice only appears for them.
    private var videoFiles: [URL] {
        appState.temporaryFiles.filter(MediaTypes.isVideo)
    }

    /// Stills and animations, in the order they arrived.
    private var imageFiles: [URL] {
        appState.temporaryFiles.filter(MediaTypes.isImage)
    }

    /// Files that are already sound rather than pictures.
    ///
    /// By extension, like every other test in this view, and for the same
    /// reason: the sheet is drawn before anything has been opened, and asking
    /// AVFoundation what each dropped file really contains would mean a picker
    /// that appears a moment after the files do. ``AudioConversion/convert``
    /// asks the file properly before it does any work, so a `.m4a` that turns
    /// out to be empty is refused there rather than mis-sorted here.
    private var audioFiles: [URL] {
        appState.temporaryFiles.filter(MediaTypes.isAudio)
    }

    /// Everything a conversion could take: a video's soundtrack counts.
    private var convertibleFiles: [URL] { videoFiles + audioFiles }

    /// Files that might hold an animation.
    ///
    /// *Might*, because only the bytes can say: a `.png` is an APNG or a still
    /// depending on chunks past the header, and a `.webp` likewise. Asking
    /// ImageIO here would mean reading every dropped file on the main actor
    /// just to decide which segment titles to draw — the freeze
    /// ``LatheMetadata`` documents at length. So the list is generous, and
    /// ``LivePhotoService/makePair(fromAnimated:into:stillFrameIndex:longestEdge:identifier:)``
    /// refuses a file with only one frame in it, which is where a still PNG
    /// lands.
    private var animatedFiles: [URL] {
        appState.temporaryFiles.filter(MediaTypes.mayAnimate)
    }

    /// Combining needs two images — or one animation, which is then taken
    /// apart and written in another container (animated WebP → GIF).
    private var canCombine: Bool {
        imageFiles.count > 1 || (imageFiles.count == 1 && animatedFiles.count == 1)
    }

    /// The modes that make sense for what was actually dropped.
    ///
    /// A picker offering "Frames" for a folder of MP3s is a control that is
    /// always wrong, and one offering "Convert" for a folder of JPEGs is the
    /// same mistake in the other direction.
    private var availableModes: [QuickMode] {
        QuickMode.allCases.filter { mode in
            switch mode {
            case .optimize: return true
            case .frames, .audio: return !videoFiles.isEmpty
            case .convertAudio: return !convertibleFiles.isEmpty
            case .livePhoto: return !animatedFiles.isEmpty
            case .animate: return !videoFiles.isEmpty
            case .combine: return canCombine
            }
        }
    }

    // Detect file types
    /// The stills the Optimize mode handles itself.
    private static let optimizableImageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "webp",
    ]

    private var hasImages: Bool {
        appState.temporaryFiles.contains {
            Self.optimizableImageExtensions.contains($0.pathExtension.lowercased())
        }
    }

    private var hasVideos: Bool {
        appState.temporaryFiles.contains { url in
            ["mov", "mp4", "m4v"].contains(url.pathExtension.lowercased())
        }
    }

    private var hasPDFs: Bool {
        appState.temporaryFiles.contains { url in
            url.pathExtension.lowercased() == "pdf"
        }
    }

    /// Segments while they fit; a wrapping row of buttons once they would
    /// not. Seven modes with translated labels ran off the edge of the
    /// 500pt sheet as a segmented control, which cannot wrap.
    ///
    /// Only the Mac wraps. On an iPhone the wrapped buttons take two or three
    /// rows and squeeze the file list below them to a single visible row, so
    /// the segmented control stays there, as it always was.
    @ViewBuilder
    private var modePicker: some View {
        #if os(macOS)
        let wraps = availableModes.count > 4
        #else
        let wraps = false
        #endif
        if !wraps {
            Picker("", selection: $mode) {
                ForEach(availableModes) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
        } else {
            FlowLayout(spacing: 6) {
                ForEach(availableModes) { candidate in
                    let selected = candidate == mode
                    Button {
                        mode = candidate
                    } label: {
                        Text(candidate.label)
                            .font(.callout)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(selected ? Color.white : Color.primary)
                    .background(selected ? Color.accentColor : Color.secondary.opacity(0.15), in: Capsule())
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .accessibilityElement(children: .contain)
        }
    }

    var body: some View {
        VStack(spacing: 20) {
            // Header
            HStack {
                // The task's own name when it has one, so work that arrived
                // from somewhere says so. A hand-off from Lathe carries what
                // was asked for and which preset; showing "Quick Optimization"
                // over it throws that away at the last step.
                Text(appState.temporaryTask?.name ?? String(localized: "Quick Optimization"))
                    .font(.headline)
                    .lineLimit(1)
                    .accessibilityIdentifier("quick.title")

                Spacer()

                Button {
                    appState.showingQuickTask = false
                    appState.temporaryTask = nil
                    appState.temporaryFiles.removeAll()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                // An icon alone: without a label it was read out as "xmark".
                .accessibilityLabel(Text("Close"))
                .accessibilityIdentifier("quick.close")
            }

            // Offered only when there is something to use it on. See
            // ``availableModes``.
            if availableModes.count > 1 {
                modePicker
                .accessibilityIdentifier("quick.mode")
                // A mode can stop being available when the file list changes
                // underneath it — drop a video, then remove it — and a
                // selection pointing at a missing tag draws an empty picker.
                .onChange(of: availableModes) { _, modes in
                    if !modes.contains(mode) { mode = .optimize }
                }
            }

            // Several images arrived and nothing says what for: offer the
            // thing that is easy to miss in a segmented control.
            if mode == .optimize, imageFiles.count > 1, videoFiles.isEmpty {
                Button {
                    mode = .combine
                } label: {
                    Label("Combine these \(imageFiles.count) images into one file",
                          systemImage: "square.stack.3d.forward.dottedline")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if mode == .combine {
                ScrollView {
                    CombineFramesPanel(
                        order: $combineOrder,
                        options: $combineOptions,
                        hasAnimatedInput: !animatedFiles.isEmpty,
                        progress: combineProgress.fraction,
                        problem: combineProblem,
                        onAdd: { showingImageImporter = true })
                }
                .frame(maxHeight: 560)
            }

            if mode == .frames {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("How many frames")
                        Spacer()
                        Text("\(Int(frameCount))")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .accessibilityIdentifier("quick.frameCount")
                    }
                    Slider(value: $frameCount, in: 1...60, step: 1)
                    Text("Spread evenly across each video, avoiding the very "
                         + "start and end — which are usually black.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if mode == .audio {
                Text("Writes each video's soundtrack as an .m4a beside it. "
                     + "The picture is never decoded, so this is quick.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if mode == .convertAudio {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Format")
                        Spacer()
                        // `available` rather than `allCases`: MP3 needs LAME
                        // linked, and a picker must never offer a format this
                        // build cannot write. See `AudioConversion.Format`.
                        Picker("", selection: $audioFormat) {
                            ForEach(AudioConversion.Format.available) {
                                Text($0.label).tag($0)
                            }
                        }
                        .labelsHidden()
                        .accessibilityIdentifier("quick.audioFormat")
                        .frame(maxWidth: 200)
                    }

                    // The lossless formats have no bitrate to set, so the
                    // control goes away rather than sitting there being ignored.
                    if audioFormat.honoursFidelity {
                        HStack {
                            Text("Bitrate")
                            Spacer()
                            Picker("", selection: $audioFidelity) {
                                ForEach(AudioConversion.Fidelity.allCases) {
                                    Text($0.label).tag($0)
                                }
                            }
                            .labelsHidden()
                            .accessibilityIdentifier("quick.audioFidelity")
                            .frame(maxWidth: 200)
                        }
                    }

                    Text(audioFormat.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    // Said before the conversion rather than discovered after
                    // it, in a music library, with the titles gone.
                    if !audioFormat.preservesMetadata {
                        Label("Titles and artwork are not carried into this format.",
                              systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding()
                .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
            }

            if mode == .livePhoto {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Each animation becomes a Live Photo in your photo "
                         + "library: its first frame as the still, the rest as "
                         + "the movement.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("A still image with only one frame is skipped — a Live "
                         + "Photo made from one frame does nothing when pressed.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding()
                .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
            }

            if mode == .animate {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Format")
                        Spacer()
                        Picker("", selection: $animatedFormat) {
                            ForEach(AnimatedImage.Format.allCases) {
                                Text($0.label).tag($0)
                            }
                        }
                        .labelsHidden()
                        .accessibilityIdentifier("quick.animatedFormat")
                        .frame(maxWidth: 200)
                    }

                    // The cap is the setting that matters most here, so it is a
                    // control rather than a constant: a full-resolution GIF of
                    // three seconds is hundreds of megabytes.
                    HStack {
                        Text("Longest edge")
                        Spacer()
                        Text("\(Int(animatedLongestEdge)) px")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .accessibilityIdentifier("quick.longestEdge")
                    }
                    Slider(value: $animatedLongestEdge, in: 120...1080, step: 40)

                    Text(animatedFormat.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Text("Frames are taken at the video's own rate, so it plays "
                         + "at the speed it was shot.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding()
                .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
            }

            // Quality Settings - only show relevant settings
            if mode == .optimize, hasImages || hasVideos || hasPDFs {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Quality Settings")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)

                    if hasImages {
                        VStack(alignment: .leading, spacing: 8) {
                            VisuallyLosslessToggle(isOn: $visuallyLosslessImages, kind: .images)
                            Group {
                                HStack {
                                    Text("Image Quality")
                                    Spacer()
                                    Text("\(Int(imageQuality * 100))%")
                                        .foregroundStyle(.secondary)
                                        .accessibilityIdentifier("quick.imageQuality.value")
                                }
                                Slider(value: $imageQuality, in: 0.3...1.0)
                                    .accessibilityIdentifier("quick.imageQuality")
                            }
                            .disabled(visuallyLosslessImages)
                            .opacity(visuallyLosslessImages ? 0.4 : 1)
                        }
                    }

                    if hasVideos {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Video Codec")
                                Spacer()
                                Picker("", selection: $videoCodec) {
                                    ForEach(VideoCodec.availableCases) { codec in
                                        Text(codec.shortLabel).tag(codec)
                                    }
                                }
                                .pickerStyle(.segmented)
                                .frame(maxWidth: 220)
                                .accessibilityIdentifier("quick.codec")
                            }

                            // AV1 is the CPU alone; say so where it is chosen.
                            if videoCodec == .av1 {
                                Text(videoCodec.description)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }

                            HStack {
                                Text("Max Resolution")
                                Spacer()
                                Picker("", selection: $maxVideoResolution) {
                                    Text("4K").tag(VideoResolution.uhd4k)
                                    Text("1080p").tag(VideoResolution.fhd1080)
                                    Text("720p").tag(VideoResolution.hd720)
                                }
                                .pickerStyle(.segmented)
                                .frame(maxWidth: 200)
                                .accessibilityIdentifier("quick.resolution")
                            }

                            VisuallyLosslessToggle(isOn: $visuallyLosslessVideo, kind: .video)
                            Group {
                                HStack {
                                    Text("Video Quality")
                                    Spacer()
                                    Text("\(Int(videoQuality * 100))%")
                                        .foregroundStyle(.secondary)
                                }
                                Slider(value: $videoQuality, in: 0.3...1.0)
                            }
                            .disabled(visuallyLosslessVideo)
                            .opacity(visuallyLosslessVideo ? 0.4 : 1)
                        }
                    }

                    if hasPDFs {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("PDF Quality")
                                Spacer()
                                Text("\(Int(pdfQuality * 100))%")
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $pdfQuality, in: 0.3...1.0)
                        }
                    }
                }
                .padding()
                .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
            }

            // File list. Combine shows its own, in output order.
            if mode == .combine {
                EmptyView()
            } else if !appState.temporaryFiles.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(appState.temporaryFiles, id: \.self) { url in
                            HStack {
                                Image(systemName: "doc")
                                    .foregroundStyle(.secondary)

                                Text(url.lastPathComponent)
                                    .font(.subheadline)
                                    .lineLimit(1)

                                Spacer()
                            }
                            .padding(.horizontal)
                            .padding(.vertical, 8)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
                .frame(maxHeight: 200)
            } else {
                ContentUnavailableView(
                    "No Files",
                    systemImage: "doc.badge.plus",
                    description: Text("Drop files here to optimize them.")
                )
            }

            if mode == .optimize, isProcessing, let activity = optimizeActivity {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(activity)
                            .font(.subheadline.weight(.semibold))
                        Spacer(minLength: 8)
                        if let fraction = optimizeProgress.fraction {
                            Text(fraction, format: .percent.precision(.fractionLength(0)))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let file = optimizeFile {
                        Text(file)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if let fraction = optimizeProgress.fraction {
                        ProgressView(value: fraction)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                    if let note = optimizeNote {
                        Label(note, systemImage: "clock")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(10)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }

            // Action buttons
            HStack {
                Button("Cancel") {
                    appState.showingQuickTask = false
                    appState.temporaryTask = nil
                    appState.temporaryFiles.removeAll()
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("quick.cancel")

                Spacer()

                Button(mode.action) {
                    Task {
                        switch mode {
                        case .optimize: await optimizeFiles()
                        case .frames, .audio: await extractFromVideos()
                        case .convertAudio: await convertAudio()
                        case .livePhoto: await makeLivePhotos()
                        case .animate: await makeAnimations()
                        case .combine: await combineImages()
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("quick.run")
                .disabled(appState.temporaryFiles.isEmpty || isProcessing
                          || (mode == .frames && videoFiles.isEmpty)
                          || (mode == .audio && videoFiles.isEmpty)
                          || (mode == .convertAudio && convertibleFiles.isEmpty)
                          || (mode == .livePhoto && animatedFiles.isEmpty)
                          || (mode == .animate && videoFiles.isEmpty)
                          || (mode == .combine && combineOrder.isEmpty))
            }
        }
        .padding()
        .frame(maxWidth: 500)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding()
        .onAppear {
            syncCombineOrder()
            if appState.quickTaskPrefersCombine, canCombine { mode = .combine }
            appState.quickTaskPrefersCombine = false
        }
        .onChange(of: appState.temporaryFiles) { _, _ in syncCombineOrder() }
        .onChange(of: mode) { _, _ in combineProblem = nil }
        .fileImporter(
            isPresented: $showingImageImporter,
            allowedContentTypes: [.image, .folder],
            allowsMultipleSelection: true
        ) { result in
            guard case .success(let urls) = result else { return }
            Task { await addImages(urls) }
        }
        .sheet(isPresented: $showingExport) {
            ExportCompletionView(
                completedFiles: completedFiles,
                skippedFiles: skippedFiles,
                totalSavings: totalSavings,
                skipNotes: skipNotes,
                failures: failures,
                onDismiss: {
                    showingExport = false
                    appState.showingQuickTask = false
                    appState.temporaryTask = nil
                    appState.temporaryFiles.removeAll()
                    completedFiles.removeAll()
                    skippedFiles.removeAll()
                }
            )
        }
    }

    // MARK: - Optimization

    // MARK: - Extraction

    /// Frames or audio out of the selected videos.
    ///
    /// Deliberately not routed through `optimizeFiles`. That reports bytes
    /// saved against an original, and there is no such comparison here: a
    /// folder of stills is not a smaller version of a video, and the output
    /// being larger than the input is the normal case rather than a failure.
    private func extractFromVideos() async {
        isProcessing = true
        defer { isProcessing = false }

        var produced: [URL] = []
        var failed: [URL] = []

        for video in videoFiles {
            do {
                switch mode {
                case .frames:
                    // Into a folder named after the video, so several videos
                    // do not interleave their stills in one directory.
                    let directory = video.deletingLastPathComponent()
                        .appendingPathComponent(
                            video.deletingPathExtension().lastPathComponent + " frames",
                            isDirectory: true)
                    let files = try await LatheExtraction.frames(
                        from: video, into: directory,
                        product: .frames(count: Int(frameCount)),
                        quality: imageQuality)
                    produced.append(contentsOf: files)

                case .audio:
                    let output = video.deletingPathExtension()
                        .appendingPathExtension(LatheExtraction.fileExtension(for: .aac))
                    produced.append(try await LatheExtraction.audio(from: video, to: output))

                // Neither is reachable: the button routes them elsewhere.
                // Written out rather than defaulted so that a mode added later
                // is a compile error here instead of a silently skipped file.
                case .optimize, .convertAudio, .livePhoto, .animate, .combine:
                    break
                }
            } catch {
                // One video that cannot be taken apart is not a reason to
                // abandon the rest.
                failed.append(video)
            }
        }

        extracted = produced
        completedFiles = produced
        skippedFiles = failed
        // No saving to report: the output is a different kind of file, not a
        // smaller one, and a figure here would be a comparison between a video
        // and a JPEG.
        totalSavings = 0
        showingExport = true
    }

    // MARK: - Conversion

    /// Each selected file's sound, in the chosen format.
    ///
    /// Separate from ``extractFromVideos()`` because it works on a different
    /// set of files — audio files included, which have no frames to take — and
    /// because its failures mean something different. An extraction fails when
    /// a video has no soundtrack; a conversion fails when a *format* cannot be
    /// written, and the file that could not be converted is the useful thing to
    /// report either way.
    ///
    /// Like extraction, this reports no saving. A WAV of an MP3 is many times
    /// the size of what it came from, and that is the correct outcome rather
    /// than a regression to warn about.
    private func convertAudio() async {
        isProcessing = true
        defer { isProcessing = false }

        var produced: [URL] = []
        var failed: [URL] = []

        for file in convertibleFiles {
            let destination = AudioConversion.destination(for: file, format: audioFormat)
            do {
                produced.append(try await AudioConversion.convert(
                    from: file, to: destination,
                    format: audioFormat, fidelity: audioFidelity))
            } catch {
                // One file that cannot be converted is not a reason to abandon
                // the rest — a folder of music with one corrupt track should
                // still come back converted.
                failed.append(file)
            }
        }

        extracted = produced
        completedFiles = produced
        skippedFiles = failed
        totalSavings = 0
        showingExport = true
    }

    // MARK: - Live Photos

    /// Each animated image, as a Live Photo in the library.
    ///
    /// The pair is built into a temporary directory and saved from there. It is
    /// not written beside the original, because a Live Photo is not a file the
    /// user can keep on disk and double-click — it is two files the photo
    /// library pairs by an identifier hidden inside them. Leaving that pair in
    /// the Finder would look like output and behave like litter.
    private func makeLivePhotos() async {
        isProcessing = true
        defer { isProcessing = false }

        // Asked before the work rather than after it: building pairs for a
        // dozen animations and then discovering there is nowhere to put them
        // wastes the one expensive part.
        let status = await PhotosService.requestAuthorization()
        guard status == .authorized || status == .limited else {
            completedFiles = []
            skippedFiles = animatedFiles
            totalSavings = 0
            showingExport = true
            return
        }

        var produced: [URL] = []
        var failed: [URL] = []
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("sami-live-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        for file in animatedFiles {
            do {
                let pair = try await LivePhotoService.makePair(
                    fromAnimated: file, into: staging)
                _ = try await LivePhotoService.saveVerified(pair)
                // The animation that went in is what to report: the pair's own
                // two files are about to be deleted, and naming them would give
                // the user paths that stop existing.
                produced.append(file)
            } catch {
                // A still image among the animations lands here, as does
                // anything the library refuses.
                failed.append(file)
            }
        }

        livePhotoSaved = produced.count
        extracted = produced
        completedFiles = produced
        skippedFiles = failed
        totalSavings = 0
        showingExport = true
    }

    /// Each video, as an animated image beside it.
    ///
    /// Works on a Live Photo's paired video as readily as on anything else,
    /// which is the reverse direction of ``makeLivePhotos()`` — export the
    /// Live Photo's video from Photos, drop it here, and it comes back as a GIF.
    private func makeAnimations() async {
        isProcessing = true
        defer { isProcessing = false }

        var produced: [URL] = []
        var failed: [URL] = []

        for video in videoFiles {
            let destination = video.deletingPathExtension()
                .appendingPathExtension(animatedFormat.fileExtension)
            do {
                produced.append(try await LivePhotoService.animatedImage(
                    fromVideo: video, to: destination,
                    format: animatedFormat,
                    longestEdge: Int(animatedLongestEdge)))
            } catch {
                failed.append(video)
            }
        }

        extracted = produced
        completedFiles = produced
        skippedFiles = failed
        totalSavings = 0
        showingExport = true
    }

    // MARK: - Combine

    /// Keeps the combine order in step with the file list: files that left are
    /// dropped, files that arrived are added in reading order after the ones
    /// already placed — so an order someone arranged survives adding one more.
    private func syncCombineOrder() {
        let available = imageFiles
        let present = Set(available)
        var order = combineOrder.filter(present.contains)
        let placed = Set(order)
        order += FrameComposition.naturalOrder(available.filter { !placed.contains($0) })
        if order != combineOrder { combineOrder = order }
    }

    /// Copies picked images — or the images in a picked folder — into a
    /// session directory of the app's own, as a drop does, and adds them.
    ///
    /// Copied rather than referenced because the grant a picker gives lasts
    /// only while it is held, and a quick task outlives the moment of picking.
    private func addImages(_ picked: [URL]) async {
        let copied = await Self.stageImported(picked)
        guard !copied.isEmpty else { return }
        appState.temporaryFiles.append(contentsOf: copied)
    }

    @concurrent
    nonisolated private static func stageImported(_ picked: [URL]) async -> [URL] {
        let session = FileManager.default.temporaryDirectory
            .appendingPathComponent("sami_open_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)

        var copied: [URL] = []
        for url in picked {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            let sources = isFolder
                ? ((try? FrameComposition.images(inFolder: url)) ?? [])
                : [url]
            for source in sources where MediaTypes.isImage(source) {
                let prefix = isFolder ? "\(url.lastPathComponent) \(String(format: "%05d", copied.count)) " : ""
                let destination = session.appendingPathComponent(prefix + source.lastPathComponent)
                if (try? FileManager.default.copyItem(at: source, to: destination)) != nil {
                    copied.append(destination)
                }
            }
        }
        return copied
    }

    /// A name for the combined file: what the inputs' names have in common,
    /// less trailing numbering, or "Combined".
    nonisolated static func combinedName(for urls: [URL]) -> String {
        let names = urls.map { $0.deletingPathExtension().lastPathComponent }
        guard var prefix = names.first else { return "Combined" }
        for name in names.dropFirst() {
            prefix = String(prefix.commonPrefix(with: name))
        }
        let trimmed = prefix.trimmingCharacters(
            in: CharacterSet.decimalDigits.union(.whitespaces).union(CharacterSet(charactersIn: "-_.(")))
        return trimmed.isEmpty ? "Combined" : trimmed
    }

    /// The selected images, in the order shown, as one file.
    ///
    /// Written into a directory of the app's own and handed to the export
    /// sheet, like every other quick-task output: nothing is created beside
    /// the inputs.
    private func combineImages() async {
        isProcessing = true
        combineProblem = nil
        combineProgress.fraction = 0
        defer {
            isProcessing = false
            combineProgress.fraction = nil
        }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sami-combined-\(UUID().uuidString)", isDirectory: true)
        let progress = combineProgress
        do {
            let outcome = try await FrameComposition.compose(
                combineOrder,
                into: directory,
                name: Self.combinedName(for: combineOrder),
                options: combineOptions,
                progress: { fraction in
                    Task { @MainActor in progress.fraction = fraction }
                })
            completedFiles = [outcome.url]
            skippedFiles = []
            totalSavings = 0
            showingExport = true
        } catch {
            // Shown in place rather than as an empty export sheet: the fix is
            // usually a setting on this panel ("Must Match" with mixed sizes).
            combineProblem = error.localizedDescription
        }
    }

    private func optimizeFiles() async {
        isProcessing = true
        completedFiles.removeAll()
        skippedFiles.removeAll()
        failures.removeAll()
        skipNotes.removeAll()
        totalSavings = 0
        defer {
            optimizeActivity = nil
            optimizeFile = nil
            optimizeNote = nil
            optimizeProgress.fraction = nil
        }

        #if DEBUG
        print("🚀 Starting quick optimization for \(appState.temporaryFiles.count) files")
        #endif

        let imageOptimizer = ImageOptimizer()
        let videoOptimizer = VideoOptimizer()
        let pdfOptimizer = PDFOptimizer()

        // User settings
        var settings = OptimizationSettings()
        settings.imageQuality = imageQuality
        settings.maxVideoResolution = maxVideoResolution
        settings.videoCodec = videoCodec
        settings.videoQuality = videoQuality
        settings.autoVideoQuality = false
        settings.visuallyLosslessImages = visuallyLosslessImages
        settings.visuallyLosslessVideo = visuallyLosslessVideo
        settings.pdfImageQuality = pdfQuality
        settings.createBackup = false

        let files = appState.temporaryFiles
        for (index, fileURL) in files.enumerated() {
            optimizeActivity = files.count > 1
                ? String(localized: "Optimizing \(index + 1) of \(files.count)")
                : String(localized: "Optimizing")
            optimizeFile = fileURL.lastPathComponent
            optimizeNote = nil
            optimizeProgress.fraction = nil
            // Try to access as security-scoped resource (for "Open With" files)
            // Temp files from drag & drop don't need this and will return false
            let needsSecurityScope = fileURL.startAccessingSecurityScopedResource()

            defer {
                if needsSecurityScope {
                    fileURL.stopAccessingSecurityScopedResource()
                }
            }

            do {
                let originalSize = try fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                #if DEBUG
                print("🔄 Optimizing: \(fileURL.lastPathComponent) (\(ByteCountFormatter.string(fromByteCount: Int64(originalSize), countStyle: .file)))")
                #endif

                // Skip files too large to load into memory (2GB cap)
                guard originalSize < 2_000_000_000 else {
                    #if DEBUG
                    print("⚠️ File too large, skipping: \(fileURL.lastPathComponent)")
                    #endif
                    skippedFiles.append(fileURL)
                    continue
                }

                // Determine file type and optimize
                let pathExtension = fileURL.pathExtension.lowercased()

                if Self.optimizableImageExtensions.contains(pathExtension) {
                    let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
                    let resourceType: MediaResourceType
                    switch pathExtension {
                    case "png": resourceType = .png
                    // Stays WebP; an animated one comes back unchanged and is
                    // reported as already optimized below.
                    case "webp": resourceType = .webp
                    default: resourceType = .jpeg
                    }
                    let optimized = try await imageOptimizer.optimize(
                        data: data,
                        sourceType: resourceType,
                        settings: settings
                    )
                    let optimizedData = optimized.data

                    // Only write if smaller than original
                    if optimizedData.count < originalSize {
                        // The bytes are rarely the source's format any more —
                        // a JPEG optimized to HEIF kept a .jpg name before
                        // this, which every other program then believed.
                        let outURL = fileURL.pathExtension.lowercased() == optimized.fileExtension
                            ? fileURL
                            : fileURL.deletingPathExtension()
                                .appendingPathExtension(optimized.fileExtension)
                        try optimizedData.write(to: outURL)
                        if outURL != fileURL {
                            try? FileManager.default.removeItem(at: fileURL)
                        }
                    } else {
                        #if DEBUG
                        print("⚠️ Optimized size (\(ByteCountFormatter.string(fromByteCount: Int64(optimizedData.count), countStyle: .file))) >= original, skipping")
                        #endif
                        skippedFiles.append(fileURL)
                        continue  // Skip - already optimized
                    }

                } else if ["mov", "mp4", "m4v"].contains(pathExtension) {
                    if settings.videoCodec == .av1 {
                        optimizeNote = "AV1 is encoded on the CPU, so this can take several minutes."
                    }
                    let progress = optimizeProgress
                    let outputURL = try await videoOptimizer.optimizeVideo(
                        at: fileURL,
                        settings: settings,
                        outputDirectory: fileURL.deletingLastPathComponent(),
                        progressCallback: { fraction in
                            Task { @MainActor in progress.fraction = min(max(fraction, 0), 1) }
                        }
                    )

                    // Check if optimized version is smaller
                    let optimizedSize = try fileURL.deletingLastPathComponent()
                        .appendingPathComponent(outputURL.lastPathComponent)
                        .resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0

                    if outputURL != fileURL {
                        if optimizedSize < originalSize {
                            try FileManager.default.removeItem(at: fileURL)
                            try FileManager.default.moveItem(at: outputURL, to: fileURL)
                        } else {
                            #if DEBUG
                            print("⚠️ Optimized size (\(ByteCountFormatter.string(fromByteCount: Int64(optimizedSize), countStyle: .file))) >= original, skipping")
                            #endif
                            try? FileManager.default.removeItem(at: outputURL)
                            skippedFiles.append(fileURL)
                            skipNotes.append(
                                "\(fileURL.lastPathComponent): the \(settings.videoCodec.rawValue) version was "
                                + ByteCountFormatter.string(fromByteCount: Int64(optimizedSize), countStyle: .file)
                                + ", not smaller than the original's "
                                + ByteCountFormatter.string(fromByteCount: Int64(originalSize), countStyle: .file)
                                + ", so the original was kept.")
                            continue  // Skip - already optimized
                        }
                    }

                } else if pathExtension == "pdf" {
                    let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
                    let optimizedData = try await pdfOptimizer.optimizePDF(data: data, quality: settings.pdfImageQuality)

                    // Only write if smaller than original
                    if optimizedData.count < originalSize {
                        try optimizedData.write(to: fileURL)
                    } else {
                        #if DEBUG
                        print("⚠️ Optimized size (\(ByteCountFormatter.string(fromByteCount: Int64(optimizedData.count), countStyle: .file))) >= original, skipping")
                        #endif
                        skippedFiles.append(fileURL)
                        continue  // Skip - already optimized
                    }

                } else {
                    #if DEBUG
                    print("⚠️ Unsupported file type: \(pathExtension)")
                    #endif
                    continue
                }

                let newSize = try fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                let savings = Int64(originalSize - newSize)
                await CloudStatsService.record(
                    original: originalSize, optimized: newSize, filename: fileURL.lastPathComponent)
                totalSavings += savings

                #if DEBUG
                print("✅ Optimized: \(fileURL.lastPathComponent) - saved \(ByteCountFormatter.string(fromByteCount: savings, countStyle: .file))")
                #endif
                completedFiles.append(fileURL)

                // Track successful optimization for app review prompting
                AppStoreRatingManager.shared.incrementSignificantActionCount()

            } catch {
                failures.append("\(fileURL.lastPathComponent): \(error.localizedDescription)")
            }
        }

        isProcessing = false

        // Show completion or export
        await MainActor.run {
            if !completedFiles.isEmpty || !skippedFiles.isEmpty || !failures.isEmpty {
                showingExport = true

                // Request review if appropriate (after successful optimizations)
                if !completedFiles.isEmpty {
                    AppStoreRatingManager.shared.requestReviewIfAppropriate()
                }
            } else {
                appState.showingQuickTask = false
                appState.temporaryTask = nil
                appState.temporaryFiles.removeAll()
            }
        }
    }
}

/// Progress for a combine, shared with the worker thread that reports it.
///
/// A reference type so the reporting closure can hold it without holding the
/// view; main-actor isolated, so it is `Sendable` and every write lands where
/// SwiftUI reads it.
@Observable
final class CombineProgress {
    var fraction: Double?
}

// MARK: - Export Completion View

struct ExportCompletionView: View {
    let completedFiles: [URL]
    let skippedFiles: [URL]
    let totalSavings: Int64
    var skipNotes: [String] = []
    var failures: [String] = []
    let onDismiss: () -> Void

    @State private var showingShareSheet = false

    private var title: String {
        if !completedFiles.isEmpty { return String(localized: "Optimization Complete!") }
        if !failures.isEmpty { return String(localized: "Couldn't Optimize") }
        return String(localized: "Already Optimized")
    }

    private var fileList: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !completedFiles.isEmpty {
                Text("Optimized Files:")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                ForEach(completedFiles, id: \.self) { url in
                    HStack {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.caption)
                        Text(url.lastPathComponent)
                            .font(.caption)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                }
            }

            if !skippedFiles.isEmpty {
                Text("Already Optimized:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, completedFiles.isEmpty ? 0 : 8)

                ForEach(skippedFiles, id: \.self) { url in
                    HStack {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.blue)
                            .font(.caption)
                        Text(url.lastPathComponent)
                            .font(.caption)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
        .padding()
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                // Success icon
                Image(systemName: !completedFiles.isEmpty ? "checkmark.circle.fill"
                      : failures.isEmpty ? "info.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 60))
                    .foregroundStyle(!completedFiles.isEmpty ? .green : failures.isEmpty ? .blue : .orange)

                // Summary
                VStack(spacing: 8) {
                    Text(title)
                        .font(.title2.bold())
                        .accessibilityIdentifier("export.title")

                    if !completedFiles.isEmpty {
                        Text("Optimized \(completedFiles.count) file\(completedFiles.count == 1 ? "" : "s")")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        Text("Saved \(ByteCountFormatter.string(fromByteCount: totalSavings, countStyle: .file))")
                            .font(.headline)
                            .foregroundStyle(.green)
                            .accessibilityIdentifier("export.saved")
                    }

                    if !skippedFiles.isEmpty {
                        Text("\(skippedFiles.count) file\(skippedFiles.count == 1 ? "" : "s") already optimized")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    ForEach(skipNotes + failures, id: \.self) { line in
                        Text(line)
                            .font(.caption)
                            .foregroundStyle(failures.contains(line) ? .orange : .secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer()

                // File list. As drawn when it fits; a list too long for the
                // sheet (every still of a video on an iPad's shorter sheet)
                // scrolls instead of pushing Done out of reach.
                ViewThatFits(in: .vertical) {
                    fileList
                    ScrollView { fileList }
                }

                Spacer()

                // Actions
                VStack(spacing: 12) {
                    if !completedFiles.isEmpty {
                        Button {
                            showingShareSheet = true
                        } label: {
                            Label("Save Files", systemImage: "square.and.arrow.down")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("export.save")
                    }

                    Button("Done") {
                        onDismiss()
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("export.done")
                }
            }
            .padding()
            .navigationTitle("Export")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(iOS)
            .sheet(isPresented: $showingShareSheet) {
                ShareSheet(items: completedFiles)
            }
            #else
            .sheet(isPresented: $showingShareSheet) {
                FileExportView(files: completedFiles, onDismiss: { onDismiss() })
            }
            #endif
        }
    }


}

#if os(iOS)
// iOS Share Sheet
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#else
// macOS File Export
struct FileExportView: View {
    let files: [URL]
    let onDismiss: () -> Void
    @State private var selectedFolder: URL?

    var body: some View {
        VStack(spacing: 16) {
            Text("Export \(files.count) file\(files.count == 1 ? "" : "s")")
                .font(.headline)
                .accessibilityIdentifier("export.fileCount")

            Button("Choose Destination Folder") {
                let panel = NSOpenPanel()
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.canCreateDirectories = true
                panel.allowsMultipleSelection = false

                if panel.runModal() == .OK {
                    selectedFolder = panel.url
                    exportFiles()
                }
            }
            .buttonStyle(.borderedProminent)

            Button("Cancel") {
                onDismiss()
            }
            .buttonStyle(.bordered)
        }
        .padding()
        .frame(width: 400, height: 200)
    }

    private func exportFiles() {
        guard let folder = selectedFolder else { return }

        for fileURL in files {
            let destination = folder.appendingPathComponent(fileURL.lastPathComponent)

            // Remove existing file if it exists to allow overwriting
            if FileManager.default.fileExists(atPath: destination.path) {
                try? FileManager.default.removeItem(at: destination)
            }

            try? FileManager.default.copyItem(at: fileURL, to: destination)
        }

        onDismiss()
    }
}
#endif

#Preview {
    QuickTaskView()
        .environment(AppState())
}
