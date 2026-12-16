import ImageIO
import SwiftUI

/// The quick task's Combine controls: what to make, how it plays, and the
/// order the images go in.
///
/// Split out of ``QuickTaskView`` because it is a small editor in its own
/// right, and that view already carries five other modes. It owns no work:
/// the options and the order are bindings, and ``QuickTaskView`` runs
/// ``FrameComposition`` with them.
///
/// # The order is the product
///
/// A sequence written in the wrong order is a wrong file, however well it is
/// encoded, so the order is always on screen, starts in the order a person
/// reads file names (`frame-2` before `frame-10`), and can be changed three
/// ways: dragging a row, the arrow buttons on it, and Sort / Reverse for the
/// whole list. The arrow buttons exist because dragging inside a list is not
/// discoverable on every platform and not available to everyone.
struct CombineFramesPanel: View {
    @Binding var order: [URL]
    @Binding var options: FrameComposition.Options
    /// Whether any input may be animated, which is what makes "keep the
    /// original timing" a meaningful choice.
    let hasAnimatedInput: Bool
    let progress: Double?
    let problem: String?
    let onAdd: () -> Void

    private enum TimingKind: String, CaseIterable, Identifiable {
        case rate, delay, source
        var id: String { rawValue }
        var label: String {
            switch self {
            case .rate: return String(localized: "Frame Rate")
            case .delay: return String(localized: "Delay")
            case .source: return String(localized: "Original")
            }
        }
    }

    private static let edgeChoices: [Int?] = [nil, 1080, 720, 480, 320]
    private static let loopChoices: [Int] = [0, 1, 2, 3, 5, 10]

    /// Miller Suite: combining images is a power tool; without the unlock the panel is the lock panel.
    var body: some View {
        ungatedBody.requiresSamiPro(.combineImages, fillsSpace: false)
    }

    @ViewBuilder private var ungatedBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            outputPicker

            if options.output.isTimed { timingControls }
            if options.output.loops { loopPicker }
            if options.output == .video { codecPicker }
            if options.output.hasQuality { qualitySlider }
            if options.output.isTimed { sizeControls }
            if options.output == .pdf { pagePicker }
            if options.output == .cbz {
                caption("Pages keep their own bytes. HEIC and other formats comic readers "
                        + "do not show become JPEG; photos are turned upright.")
            }

            Divider()
            orderList

            if let progress {
                ProgressView(value: progress)
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding()
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Output

    private var outputPicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Make")
                Spacer()
                // `available`: a picker must never offer a format this system
                // cannot write — HEICS depends on the OS's HEVC encoder.
                Picker("", selection: $options.output) {
                    ForEach(FrameComposition.Output.available) { output in
                        Label(output.label, systemImage: output.systemImage).tag(output)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 220)
            }
            caption(options.output.summary)
        }
    }

    // MARK: - Timing

    private var timingKind: Binding<TimingKind> {
        Binding(
            get: {
                switch options.timing {
                case .framesPerSecond: return .rate
                case .delay: return .delay
                case .keepSource: return .source
                }
            },
            set: { kind in
                let current = options.timing.fallbackDelay
                switch kind {
                case .rate: options.timing = .framesPerSecond(max(1, (1 / current).rounded()))
                case .delay: options.timing = .delay(seconds: current)
                case .source: options.timing = .keepSource(fallback: current)
                }
            })
    }

    private var rate: Binding<Double> {
        Binding(
            get: { if case .framesPerSecond(let fps) = options.timing { return fps } else { return 10 } },
            set: { options.timing = .framesPerSecond($0) })
    }

    private var delay: Binding<Double> {
        Binding(
            get: { options.timing.fallbackDelay },
            set: { value in
                if case .keepSource = options.timing {
                    options.timing = .keepSource(fallback: value)
                } else {
                    options.timing = .delay(seconds: value)
                }
            })
    }

    private var timingControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Timing", selection: timingKind) {
                ForEach(TimingKind.allCases.filter { $0 != .source || hasAnimatedInput }) {
                    Text($0.label).tag($0)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch options.timing {
            case .framesPerSecond(let fps):
                valueRow("Frames per second", "\(Int(fps))")
                Slider(value: rate, in: 1...60, step: 1)
            case .delay(let seconds):
                valueRow("Each image shows for", Self.seconds(seconds))
                Slider(value: delay, in: 0.02...5, step: 0.02)
            case .keepSource(let fallback):
                valueRow("Still images show for", Self.seconds(fallback))
                Slider(value: delay, in: 0.02...5, step: 0.02)
                caption("Animations keep their own frame timing.")
            }

            if case .keepSource = options.timing {} else {
                caption("\(order.count) image\(order.count == 1 ? "" : "s") · "
                        + "\(Self.seconds(Double(order.count) * options.timing.fallbackDelay)) per play")
            }
        }
    }

    private var loopPicker: some View {
        HStack {
            Text("Plays")
            Spacer()
            Picker("", selection: $options.loopCount) {
                ForEach(Self.loopChoices, id: \.self) { count in
                    Text(count == 0 ? String(localized: "Forever") : count == 1 ? String(localized: "Once") : "\(count) times").tag(count)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 160)
        }
    }

    private var codecPicker: some View {
        HStack {
            Text("Codec")
            Spacer()
            Picker("", selection: $options.videoCodec) {
                ForEach(FrameComposition.FrameVideoCodec.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 180)
        }
    }

    private var qualitySlider: some View {
        VStack(alignment: .leading, spacing: 4) {
            valueRow("Quality", "\(Int(options.quality * 100))%")
            Slider(value: $options.quality, in: 0.3...1.0)
        }
    }

    // MARK: - Size

    private var sizeControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Longest edge")
                Spacer()
                Picker("", selection: $options.longestEdge) {
                    ForEach(Self.edgeChoices, id: \.self) { edge in
                        Text(edge.map { "\($0) px" } ?? String(localized: "Original")).tag(edge)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 160)
            }
            HStack {
                Text("Mixed sizes")
                Spacer()
                Picker("", selection: $options.sizeMismatch) {
                    ForEach(FrameComposition.SizeMismatch.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 220)
            }
            caption(options.sizeMismatch.summary)
        }
    }

    private var pagePicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Page size")
                Spacer()
                Picker("", selection: $options.pageSize) {
                    ForEach(FrameComposition.PageSize.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .frame(maxWidth: 180)
            }
            caption(options.pageSize.summary)
        }
    }

    // MARK: - Order

    private var orderList: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Order")
                    .font(.subheadline.weight(.medium))
                Text("\(order.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Sort by Name") { order = FrameComposition.naturalOrder(order) }
                Button("Reverse") { order.reverse() }
                Button {
                    onAdd()
                } label: {
                    Label("Add", systemImage: "plus")
                }
            }
            .buttonStyle(.borderless)
            .font(.caption)

            List {
                ForEach(Array(order.enumerated()), id: \.element) { index, url in
                    row(index: index, url: url)
                }
                .onMove { source, destination in
                    order.move(fromOffsets: source, toOffset: destination)
                }
                .onDelete { offsets in
                    order.remove(atOffsets: offsets)
                }
            }
            .listStyle(.plain)
            .frame(minHeight: 140, maxHeight: 220)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    private func row(index: Int, url: URL) -> some View {
        HStack(spacing: 8) {
            Text("\(index + 1)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 24, alignment: .trailing)
            FrameThumbnail(url: url)
                .frame(width: 32, height: 32)
            Text(url.lastPathComponent)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button {
                move(index, by: -1)
            } label: {
                Image(systemName: "chevron.up")
            }
            .disabled(index == 0)
            .accessibilityLabel("Move \(url.lastPathComponent) earlier")
            Button {
                move(index, by: 1)
            } label: {
                Image(systemName: "chevron.down")
            }
            .disabled(index == order.count - 1)
            .accessibilityLabel("Move \(url.lastPathComponent) later")
            Button {
                order.remove(at: index)
            } label: {
                Image(systemName: "xmark.circle")
            }
            .accessibilityLabel("Leave out \(url.lastPathComponent)")
        }
        .buttonStyle(.borderless)
    }

    private func move(_ index: Int, by offset: Int) {
        let target = index + offset
        guard order.indices.contains(index), order.indices.contains(target) else { return }
        order.swapAt(index, target)
    }

    // MARK: - Pieces

    private func valueRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func seconds(_ value: Double) -> String {
        value < 10
            ? String(format: "%.2g s", value)
            : String(format: "%.0f s", value)
    }
}

/// A small preview of one frame, decoded off the main actor.
struct FrameThumbnail: View {
    let url: URL
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: 4).fill(.quaternary)
            }
        }
        .task(id: url) {
            image = await Self.load(url)
        }
    }

    /// Reads the file, so not on the main actor. `@concurrent` rather than
    /// only `nonisolated`: the latter runs on the caller's actor.
    @concurrent
    nonisolated private static func load(_ url: URL) async -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 96,
        ] as CFDictionary)
    }
}
