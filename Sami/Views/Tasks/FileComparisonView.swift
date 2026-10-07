import SwiftUI

/// Before and after for a file in a folder task, on a slider you drag.
///
/// The library side of Sami has had this since the beginning — tap a photo in
/// a task's preview and see exactly what the optimiser will do to it before
/// committing. A folder task had no such thing: the same pictures, the same
/// optimiser, and the only way to find out was to run it. "Preview before you
/// commit" is the promise; this is the half of it that was missing.
struct FileComparisonView: View {
    let asset: FileAsset
    let config: TaskOptimizationConfig

    @Environment(\.dismiss) private var dismiss

    @State private var originalImage: Image?
    @State private var optimizedImage: Image?
    @State private var optimizedSize: Int64 = 0
    /// The picture's own shape, so the slider covers the picture and not a
    /// letterbox. A comparison framed in dead black says less about the
    /// optimiser than the same comparison filling its space.
    @State private var aspect: CGFloat = 1
    @State private var split: CGFloat = 0.5
    @State private var isLoading = true
    @State private var errorMessage: String?

    private var savedFraction: Double {
        guard asset.fileSize > 0, optimizedSize > 0 else { return 0 }
        return 1 - Double(optimizedSize) / Double(asset.fileSize)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Group {
                if let errorMessage {
                    ContentUnavailableView(
                        String(localized: "Couldn't build a preview"),
                        systemImage: "exclamationmark.triangle",
                        description: Text(errorMessage))
                } else if isLoading {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Optimizing a copy…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    // Picture and figures as one block, centred together. The
                    // savings belong to the picture above them; pinned to the
                    // bottom edge of a tall sheet they read as a status bar
                    // for the window, with a lake of empty space between.
                    VStack(spacing: 14) {
                        comparison
                        figures
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .task { await build() }
    }

    private var header: some View {
        HStack {
            Button(String(localized: "Done")) { dismiss() }
                .accessibilityIdentifier("comparison.done")
            Spacer()
            Text(asset.fileName)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            // Balances the Done button so the name sits in the middle.
            Button(String(localized: "Done")) { dismiss() }.hidden()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var comparison: some View {
        GeometryReader { proxy in
            let box = fitted(in: proxy.size)
            ZStack(alignment: .topLeading) {
                optimizedImage?
                    .resizable()
                    .frame(width: box.width, height: box.height)
                originalImage?
                    .resizable()
                    .frame(width: box.width, height: box.height)
                    .mask(alignment: .leading) {
                        Rectangle().frame(width: box.width * split)
                    }
                tag(String(localized: "Original"), .blue)
                    .padding(12)
                tag(String(localized: "Optimized"), .green)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                handle(in: box)
            }
            .frame(width: box.width, height: box.height)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { value in
                    split = min(max(value.location.x / max(box.width, 1), 0), 1)
                }
            )
        }
        .aspectRatio(aspect, contentMode: .fit)
        .padding(.horizontal, 16)
    }

    /// The largest box of the picture's shape that fits the space given.
    private func fitted(in size: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0, aspect > 0 else { return size }
        let byWidth = CGSize(width: size.width, height: size.width / aspect)
        return byWidth.height <= size.height
            ? byWidth
            : CGSize(width: size.height * aspect, height: size.height)
    }

    private func handle(in size: CGSize) -> some View {
        Rectangle()
            .fill(.white)
            .frame(width: 2, height: size.height)
            .overlay {
                Image(systemName: "arrow.left.and.right")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.black)
                    .padding(7)
                    .background(.white, in: Circle())
            }
            .offset(x: size.width * split - 1)
            .allowsHitTesting(false)
    }

    private func tag(_ text: String, _ tint: Color) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(tint.opacity(0.9), in: Capsule())
            .foregroundStyle(.white)
    }

    private var figures: some View {
        HStack(spacing: 0) {
            figure(String(localized: "Original"),
                   ByteCountFormatter.string(fromByteCount: asset.fileSize, countStyle: .file),
                   id: "comparison.original")
            Spacer()
            figure(String(localized: "Savings"),
                   savedFraction > 0
                       ? "−\(Int((savedFraction * 100).rounded()))%"
                       : String(localized: "No change"),
                   tint: savedFraction > 0 ? .green : .secondary,
                   id: "comparison.savings")
            Spacer()
            figure(String(localized: "Optimized"),
                   ByteCountFormatter.string(fromByteCount: optimizedSize, countStyle: .file),
                   id: "comparison.optimized")
        }
        .padding(.horizontal, 24)
    }

    private func figure(_ title: String, _ value: String, tint: Color = .primary, id: String) -> some View {
        VStack(spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout.weight(.semibold))
                .foregroundStyle(tint)
                .accessibilityIdentifier(id)
        }
    }

    /// Reads the file, optimises a copy in memory, and shows both. Nothing is
    /// written: a preview that edited the file would not be a preview.
    private func build() async {
        do {
            let data = try Data(contentsOf: asset.url)
            let loaded = Self.image(from: data)
            await MainActor.run {
                originalImage = loaded?.image
                if let size = loaded?.size, size.width > 0, size.height > 0 {
                    aspect = size.width / size.height
                }
            }

            let optimized = try await ImageOptimizer().optimizeImage(
                data: data, sourceType: asset.resourceType,
                settings: config.toOptimizationSettings())

            await MainActor.run {
                optimizedImage = Self.image(from: optimized)?.image
                optimizedSize = Int64(optimized.count)
                isLoading = false
            }
        } catch {
            await MainActor.run {
                errorMessage = error.localizedDescription
                isLoading = false
            }
        }
    }

    /// The picture, and the shape it is in — the second is what keeps the
    /// comparison from stretching it to fill whatever box it is given.
    private static func image(from data: Data) -> (image: Image, size: CGSize)? {
        #if os(macOS)
        guard let native = NSImage(data: data) else { return nil }
        return (Image(nsImage: native), native.size)
        #else
        guard let native = UIImage(data: data) else { return nil }
        return (Image(uiImage: native), native.size)
        #endif
    }
}
