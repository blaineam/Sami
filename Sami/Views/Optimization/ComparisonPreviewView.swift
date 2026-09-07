import SwiftUI
import Photos
import AVFoundation
import AVKit

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// State machine for comparison preview
enum ComparisonState: Equatable {
    case loading
    case processingPreview(progress: Double)
    case ready(originalSize: Int64, optimizedSize: Int64)
    case error(String)

    var optimizedSize: Int64? {
        switch self {
        case .ready(_, let size):
            return size
        default:
            return nil
        }
    }

    static func == (lhs: ComparisonState, rhs: ComparisonState) -> Bool {
        switch (lhs, rhs) {
        case (.loading, .loading):
            return true
        case (.processingPreview(let p1), .processingPreview(let p2)):
            return p1 == p2
        case (.ready(let o1, let opt1), .ready(let o2, let opt2)):
            return o1 == o2 && opt1 == opt2
        case (.error(let e1), .error(let e2)):
            return e1 == e2
        default:
            return false
        }
    }
}

/// Full-screen comparison preview with vertical drag handle
struct ComparisonPreviewView: View {
    let asset: MediaAsset

    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    @State private var comparisonState: ComparisonState = .loading
    @State private var splitPosition: CGFloat = 0.5

    // Image data
    @State private var originalImage: Image?
    @State private var optimizedImage: Image?
    @State private var originalData: Data?
    @State private var optimizedData: Data?

    // Video data
    @State private var originalVideoURL: URL?
    @State private var optimizedVideoURL: URL?

    var body: some View {
        NavigationStack {
            ZStack {
                // Background
                Color.black.ignoresSafeArea()

                // Comparison view
                if asset.isVideo {
                    VideoComparisonView(
                        asset: asset,
                        splitPosition: $splitPosition,
                        state: $comparisonState,
                        originalURL: $originalVideoURL,
                        optimizedURL: $optimizedVideoURL
                    )
                } else {
                    PhotoComparisonView(
                        asset: asset,
                        splitPosition: $splitPosition,
                        state: $comparisonState,
                        originalImage: $originalImage,
                        optimizedImage: $optimizedImage
                    )
                }

                // Size indicators overlay
                SizeIndicatorOverlay(
                    originalSize: asset.fileSize,
                    optimizedSize: comparisonState.optimizedSize
                )

                // Loading/Processing overlay
                if case .loading = comparisonState {
                    loadingOverlay
                } else if case .processingPreview(let progress) = comparisonState {
                    processingOverlay(progress: progress)
                } else if case .error(let message) = comparisonState {
                    errorOverlay(message: message)
                }
            }
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(asset.fileName)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            #endif
            .toolbar { toolbarContent }
            .task { await loadAndOptimize() }
            .onDisappear { cleanupTemporaryFiles() }
        }
    }

    // MARK: - Overlays

    private var loadingOverlay: some View {
        VStack(spacing: 16) {
            ProgressView()
                .scaleEffect(1.5)
                .tint(.white)

            Text("Loading preview...")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.8))
        }
        .padding(24)
        .background(.ultraThinMaterial.opacity(0.8), in: RoundedRectangle(cornerRadius: 16))
    }

    private func processingOverlay(progress: Double) -> some View {
        VStack(spacing: 16) {
            ProgressView(value: progress)
                .progressViewStyle(.linear)
                .frame(width: 200)
                .tint(.white)

            Text("Generating preview... \(Int(progress * 100))%")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.8))
        }
        .padding(24)
        .background(.ultraThinMaterial.opacity(0.8), in: RoundedRectangle(cornerRadius: 16))
    }

    private func errorOverlay(message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundStyle(.red)

            Text(message)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.8))
                .multilineTextAlignment(.center)

            Button("Retry") {
                Task { await loadAndOptimize() }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(24)
        .background(.ultraThinMaterial.opacity(0.8), in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Close") {
                dismiss()
            }
            .foregroundStyle(.white)
        }

        ToolbarItem(placement: .primaryAction) {
            Button {
                addToQueue()
            } label: {
                Label("Add to Queue", systemImage: "plus.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled(comparisonState.optimizedSize == nil)
        }
    }

    // MARK: - Actions

    private func loadAndOptimize() async {
        comparisonState = .loading

        if asset.isImage {
            await loadAndOptimizeImage()
        } else if asset.isVideo {
            await loadAndOptimizeVideoSample()
        }
    }

    private func loadAndOptimizeImage() async {
        do {
            let photosService = PhotosService()
            let imageOptimizer = ImageOptimizer()

            // Load original image
            let (data, _) = try await photosService.requestImageData(for: asset.phAsset)
            originalData = data

            await MainActor.run {
                #if os(iOS)
                if let uiImage = UIImage(data: data) {
                    originalImage = Image(uiImage: uiImage)
                }
                #else
                if let nsImage = NSImage(data: data) {
                    originalImage = Image(nsImage: nsImage)
                }
                #endif
                comparisonState = .processingPreview(progress: 0.3)
            }

            // Optimize
            let settings = appState.activeTask?.optimizationConfig.toOptimizationSettings() ?? appState.settings
            let optimized = try await imageOptimizer.optimizeImage(
                data: data,
                sourceType: asset.resourceType,
                settings: settings
            )
            optimizedData = optimized

            await MainActor.run {
                comparisonState = .processingPreview(progress: 0.8)

                #if os(iOS)
                if let uiImage = UIImage(data: optimized) {
                    optimizedImage = Image(uiImage: uiImage)
                }
                #else
                if let nsImage = NSImage(data: optimized) {
                    optimizedImage = Image(nsImage: nsImage)
                }
                #endif

                comparisonState = .ready(
                    originalSize: asset.fileSize,
                    optimizedSize: Int64(optimized.count)
                )
            }
        } catch {
            await MainActor.run {
                comparisonState = .error(error.localizedDescription)
            }
        }
    }

    private func loadAndOptimizeVideoSample() async {
        do {
            let sampleOptimizer = VideoSampleOptimizer()
            let photosService = PhotosService()

            // Get the video asset
            guard let avAsset = try await photosService.requestAVAsset(for: asset.phAsset) else {
                throw VideoSampleError.noVideoAsset
            }

            await MainActor.run {
                comparisonState = .processingPreview(progress: 0.1)
            }

            let settings = appState.activeTask?.optimizationConfig ?? TaskOptimizationConfig.from(appState.settings)

            let result = try await sampleOptimizer.generateOptimizedSample(
                asset: avAsset,
                settings: settings
            ) { progress in
                Task { @MainActor in
                    comparisonState = .processingPreview(progress: progress)
                }
            }

            await MainActor.run {
                originalVideoURL = result.originalSampleURL
                optimizedVideoURL = result.optimizedSampleURL
                comparisonState = .ready(
                    originalSize: asset.fileSize,
                    optimizedSize: result.estimatedFullSize
                )
            }
        } catch {
            await MainActor.run {
                comparisonState = .error(error.localizedDescription)
            }
        }
    }

    private func addToQueue() {
        // Optimization is now handled inline via the task runner
        dismiss()
    }

    private func cleanupTemporaryFiles() {
        // Clean up temporary video files
        if let url = originalVideoURL {
            try? FileManager.default.removeItem(at: url)
        }
        if let url = optimizedVideoURL {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

// MARK: - Photo Comparison View

struct PhotoComparisonView: View {
    let asset: MediaAsset
    @Binding var splitPosition: CGFloat
    @Binding var state: ComparisonState
    @Binding var originalImage: Image?
    @Binding var optimizedImage: Image?

    @GestureState private var isDragging = false

    var body: some View {
        GeometryReader { geometry in
            let splitX = geometry.size.width * splitPosition

            ZStack {
                // Original image (full, underneath)
                if let original = originalImage {
                    original
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                // Optimized image (masked to show only right side of split)
                if let optimized = optimizedImage {
                    optimized
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .mask(alignment: .leading) {
                            HStack(spacing: 0) {
                                Color.clear
                                    .frame(width: splitX)
                                Color.white
                            }
                        }
                }

                // Labels at top
                ComparisonLabels()

                // Divider line (full height)
                Rectangle()
                    .fill(Color.white)
                    .frame(width: 2, height: geometry.size.height)
                    .position(x: splitX, y: geometry.size.height / 2)
                    .shadow(color: .black.opacity(0.5), radius: 2)

                // Drag handle circle
                Circle()
                    .fill(Color.white)
                    .frame(width: 48, height: 48)
                    .overlay {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                            Image(systemName: "chevron.right")
                        }
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.black)
                    }
                    .shadow(color: .black.opacity(0.3), radius: 4)
                    .scaleEffect(isDragging ? 1.1 : 1.0)
                    .position(x: splitX, y: geometry.size.height / 2)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isDragging) { _, state, _ in
                        state = true
                    }
                    .onChanged { value in
                        let newPosition = value.location.x / geometry.size.width
                        splitPosition = min(max(newPosition, 0.05), 0.95)
                    }
            )
            .animation(.interactiveSpring(response: 0.2), value: isDragging)
        }
    }
}

// MARK: - Video Comparison View

struct VideoComparisonView: View {
    let asset: MediaAsset
    @Binding var splitPosition: CGFloat
    @Binding var state: ComparisonState
    @Binding var originalURL: URL?
    @Binding var optimizedURL: URL?

    @State private var originalPlayer: AVPlayer?
    @State private var optimizedPlayer: AVPlayer?
    @GestureState private var isDragging = false
    @State private var showControls = true

    var body: some View {
        GeometryReader { geometry in
            let splitX = geometry.size.width * splitPosition

            ZStack {
                // Original video (full, underneath)
                if let player = originalPlayer {
                    LoopingVideoPlayer(player: player)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                // Optimized video (masked to right side)
                if let player = optimizedPlayer {
                    LoopingVideoPlayer(player: player)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .mask(alignment: .leading) {
                            HStack(spacing: 0) {
                                Color.clear
                                    .frame(width: splitX)
                                Color.white
                            }
                        }
                }

                // Labels
                ComparisonLabels()

                // Divider line (full height)
                Rectangle()
                    .fill(Color.white)
                    .frame(width: 2, height: geometry.size.height)
                    .position(x: splitX, y: geometry.size.height / 2)
                    .shadow(color: .black.opacity(0.5), radius: 2)

                // Drag handle circle
                Circle()
                    .fill(Color.white)
                    .frame(width: 48, height: 48)
                    .overlay {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                            Image(systemName: "chevron.right")
                        }
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.black)
                    }
                    .shadow(color: .black.opacity(0.3), radius: 4)
                    .scaleEffect(isDragging ? 1.1 : 1.0)
                    .position(x: splitX, y: geometry.size.height / 2)

                // Unified video controls at bottom
                if showControls, case .ready = state {
                    VStack {
                        Spacer()
                        SyncedVideoControls(
                            originalPlayer: originalPlayer,
                            optimizedPlayer: optimizedPlayer
                        )
                        .padding(.horizontal, 16)
                        .padding(.bottom, 80) // Space for size indicators
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isDragging) { _, state, _ in
                        state = true
                    }
                    .onChanged { value in
                        let newPosition = value.location.x / geometry.size.width
                        splitPosition = min(max(newPosition, 0.05), 0.95)
                    }
            )
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showControls.toggle()
                }
            }
            .animation(.interactiveSpring(response: 0.2), value: isDragging)
        }
        .onChange(of: originalURL) { _, newURL in
            if let url = newURL {
                setupPlayer(url: url, isOriginal: true)
            }
        }
        .onChange(of: optimizedURL) { _, newURL in
            if let url = newURL {
                setupPlayer(url: url, isOriginal: false)
            }
        }
        .onDisappear {
            originalPlayer?.pause()
            optimizedPlayer?.pause()
        }
    }

    private func setupPlayer(url: URL, isOriginal: Bool) {
        let player = AVPlayer(url: url)
        player.isMuted = !isOriginal // Only play audio from original

        // Setup looping
        NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem,
            queue: .main
        ) { _ in
            player.seek(to: .zero)
            player.play()

            // Sync both players
            if isOriginal {
                optimizedPlayer?.seek(to: .zero)
                optimizedPlayer?.play()
            } else {
                originalPlayer?.seek(to: .zero)
                originalPlayer?.play()
            }
        }

        if isOriginal {
            originalPlayer = player
        } else {
            optimizedPlayer = player
        }

        // Start playback
        player.play()
    }
}

// MARK: - Looping Video Player

struct LoopingVideoPlayer: View {
    let player: AVPlayer

    var body: some View {
        VideoPlayer(player: player)
            .disabled(true) // No native controls
    }
}

// MARK: - Synced Video Controls

/// Unified video controls that sync both original and optimized players
struct SyncedVideoControls: View {
    let originalPlayer: AVPlayer?
    let optimizedPlayer: AVPlayer?

    @State private var isPlaying = true
    @State private var currentTime: Double = 0
    @State private var duration: Double = 1
    @State private var isScrubbing = false
    @State private var timeObserver: Any?

    var body: some View {
        VStack(spacing: 8) {
            // Scrubber
            Slider(
                value: Binding(
                    get: { duration > 0 ? currentTime / duration : 0 },
                    set: { newValue in
                        let targetTime = CMTime(seconds: newValue * duration, preferredTimescale: 600)
                        originalPlayer?.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero)
                        optimizedPlayer?.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero)
                        currentTime = newValue * duration
                    }
                ),
                in: 0...1
            ) { editing in
                isScrubbing = editing
                if editing {
                    originalPlayer?.pause()
                    optimizedPlayer?.pause()
                } else if isPlaying {
                    originalPlayer?.play()
                    optimizedPlayer?.play()
                }
            }
            .tint(.white)

            // Time display and controls
            HStack(spacing: 16) {
                // Current time
                Text(formatTime(currentTime))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))

                Spacer()

                // Play/Pause
                Button {
                    togglePlayback()
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.title2)
                        .foregroundStyle(.white)
                }

                Spacer()

                // Duration
                Text(formatTime(duration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial.opacity(0.8), in: RoundedRectangle(cornerRadius: 12))
        .onAppear { setupTimeObserver() }
        .onDisappear { removeTimeObserver() }
        .onChange(of: originalPlayer) { _, _ in
            setupTimeObserver()
            loadDuration()
        }
    }

    private func togglePlayback() {
        isPlaying.toggle()
        if isPlaying {
            originalPlayer?.play()
            optimizedPlayer?.play()
        } else {
            originalPlayer?.pause()
            optimizedPlayer?.pause()
        }
    }

    private func setupTimeObserver() {
        removeTimeObserver()

        guard let player = originalPlayer else { return }

        let interval = CMTime(seconds: 0.05, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
            if !isScrubbing {
                currentTime = CMTimeGetSeconds(time)
            }
        }

        loadDuration()
    }

    private func loadDuration() {
        Task {
            if let item = originalPlayer?.currentItem {
                let dur = try? await item.asset.load(.duration)
                if let dur {
                    await MainActor.run {
                        duration = max(CMTimeGetSeconds(dur), 0.1)
                    }
                }
            }
        }
    }

    private func removeTimeObserver() {
        if let observer = timeObserver {
            originalPlayer?.removeTimeObserver(observer)
            timeObserver = nil
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        let totalSeconds = Int(max(0, seconds))
        let minutes = totalSeconds / 60
        let secs = totalSeconds % 60
        return String(format: "%d:%02d", minutes, secs)
    }
}

// MARK: - Comparison Labels

struct ComparisonLabels: View {
    var body: some View {
        VStack {
            HStack {
                Text("ORIGINAL")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.5), in: Capsule())

                Spacer()

                Text("OPTIMIZED")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.5), in: Capsule())
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            Spacer()
        }
    }
}


// MARK: - Size Indicator Overlay

struct SizeIndicatorOverlay: View {
    let originalSize: Int64
    let optimizedSize: Int64?

    var body: some View {
        VStack {
            Spacer()

            HStack(alignment: .bottom) {
                // Original size - bottom left
                SizeIndicator(
                    label: "Original",
                    size: originalSize,
                    isOriginal: true
                )

                Spacer()

                // Optimized size - bottom right
                if let optimizedSize {
                    SizeIndicator(
                        label: "Optimized",
                        size: optimizedSize,
                        isOriginal: false,
                        savings: originalSize - optimizedSize
                    )
                }
            }
            .padding()
            .padding(.bottom, 8)
        }
    }
}

struct SizeIndicator: View {
    let label: String
    let size: Int64
    let isOriginal: Bool
    var savings: Int64? = nil

    var body: some View {
        VStack(alignment: isOriginal ? .leading : .trailing, spacing: 4) {
            Text(label.uppercased())
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white.opacity(0.7))

            Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundStyle(isOriginal ? .white : .green)

            if let savings, savings > 0 {
                let percentage = Double(savings) / Double(size + savings) * 100
                Text("-\(ByteCountFormatter.string(fromByteCount: savings, countStyle: .file)) (\(Int(percentage))%)")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(.green)
            }
        }
        .padding(12)
        .background(.ultraThinMaterial.opacity(0.8), in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - Preview

#Preview {
    Text(verbatim: "ComparisonPreviewView requires a real MediaAsset")
}
