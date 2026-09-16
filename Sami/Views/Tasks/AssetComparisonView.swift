import SwiftUI
import Photos
import AVFoundation
import AVKit

/// Draggable slider comparison view for comparing original vs optimized assets
/// Images: Optimized on top, original below - drag handle to reveal
/// Videos: Side-by-side playback with synced controls
struct AssetComparisonView: View {
    let asset: MediaAsset
    let config: TaskOptimizationConfig

    @Environment(\.dismiss) private var dismiss

    @State private var originalImage: Image?
    @State private var optimizedImage: Image?
    @State private var originalVideoURL: URL?
    @State private var optimizedVideoURL: URL?
    @State private var originalPlayer: AVPlayer?
    @State private var optimizedPlayer: AVPlayer?
    @State private var originalSize: Int64 = 0
    @State private var optimizedSize: Int64 = 0
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var quality: Double
    @State private var videoCodec: VideoCodec
    @State private var maxVideoResolution: VideoResolution
    @State private var maxFrameRate: MaxFrameRate
    @State private var sliderPosition: CGFloat = 0.5  // 0 = all original, 1 = all optimized
    @State private var isDragging = false
    @State private var isPlaying = false
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var showQualitySettings = false

    init(asset: MediaAsset, config: TaskOptimizationConfig) {
        self.asset = asset
        self.config = config
        _quality = State(initialValue: config.imageQuality)
        _videoCodec = State(initialValue: config.videoCodec)
        _maxVideoResolution = State(initialValue: config.maxVideoResolution)
        _maxFrameRate = State(initialValue: config.maxFrameRate)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if isLoading {
                    VStack(spacing: 16) {
                        ProgressView("Generating preview...")
                            .controlSize(.large)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage {
                    ContentUnavailableView(
                        "Preview Unavailable",
                        systemImage: "exclamationmark.triangle",
                        description: Text(errorMessage)
                    )
                } else if asset.isVideo {
                    // Video side-by-side playback
                    videoComparisonView
                } else {
                    // Image draggable slider comparison
                    imageComparisonView
                }
            }
            .navigationTitle("Compare")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        cleanupVideoPlayers()
                        dismiss()
                    }
                }
            }
            #if os(macOS)
            .onAppear {
                // Enable native macOS fullscreen for the window
                if let window = NSApplication.shared.windows.first(where: { $0.isKeyWindow }) {
                    window.collectionBehavior.insert(.fullScreenPrimary)
                }
            }
            #endif
            .task {
                await generatePreview()
            }
            .onDisappear {
                cleanupVideoPlayers()
            }
        }
    }

    // MARK: - Image Comparison View

    private var imageComparisonView: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                // Full-width draggable comparison
                ZStack {
                            // Original (bottom layer)
                            if let originalImage {
                                originalImage
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }

                            // Optimized (top layer, clipped by slider)
                            if let optimizedImage {
                                GeometryReader { imgGeo in
                                    optimizedImage
                                        .resizable()
                                        .aspectRatio(contentMode: .fit)
                                        .frame(width: imgGeo.size.width, height: imgGeo.size.height)
                                        .mask(
                                            Rectangle()
                                                .frame(width: imgGeo.size.width * sliderPosition)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        )
                                }
                            }

                            // Draggable slider handle
                            GeometryReader { sliderGeo in
                                VStack {
                                    Capsule()
                                        .fill(.white)
                                        .frame(width: 4)
                                        .shadow(color: .black.opacity(0.3), radius: 2)
                                        .overlay {
                                            // Drag handle in center
                                            Circle()
                                                .fill(.white)
                                                .frame(width: 40, height: 40)
                                                .shadow(color: .black.opacity(0.2), radius: 4)
                                                .overlay {
                                                    HStack(spacing: 2) {
                                                        Image(systemName: "chevron.left")
                                                            .font(.system(size: 10, weight: .bold))
                                                        Image(systemName: "chevron.right")
                                                            .font(.system(size: 10, weight: .bold))
                                                    }
                                                    .foregroundStyle(.gray)
                                                }
                                        }
                                }
                                .frame(width: 4)
                                .position(x: sliderGeo.size.width * sliderPosition, y: sliderGeo.size.height / 2)
                                .gesture(
                                    DragGesture(minimumDistance: 0)
                                        .onChanged { value in
                                            isDragging = true
                                            let newPosition = value.location.x / sliderGeo.size.width
                                            sliderPosition = min(max(newPosition, 0), 1)
                                        }
                                        .onEnded { _ in
                                            isDragging = false
                                        }
                                )
                            }

                            // Labels in corners
                            VStack {
                                HStack {
                                    Text("Optimized")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(.green.opacity(0.8), in: RoundedRectangle(cornerRadius: 6))
                                        .padding()

                                    Spacer()

                                    Text("Original")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(.blue.opacity(0.8), in: RoundedRectangle(cornerRadius: 6))
                                        .padding()
                                }
                                Spacer()
                            }
                        }
                        .background(.black)

                // Bottom controls
                VStack(spacing: 12) {
                    sizeSummary

                    // Quality settings (collapsible)
                    VStack(alignment: .leading, spacing: 0) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showQualitySettings.toggle()
                            }
                        } label: {
                            HStack {
                                Text("Quality Settings")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .rotationEffect(.degrees(showQualitySettings ? 90 : 0))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding()

                        if showQualitySettings {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("Image Quality")
                                        .font(.subheadline.weight(.medium))
                                    Spacer()
                                    Text("\(Int(quality * 100))%")
                                        .font(.subheadline.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Slider(value: $quality, in: 0.5...1.0, step: 0.05)
                                HStack {
                                    Text("Smaller").font(.caption2).foregroundStyle(.secondary)
                                    Spacer()
                                    Text("Higher Quality").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            .padding([.horizontal, .bottom])
                            .padding(.top, 4)
                            .onChange(of: quality) { _, _ in
                                Task { await regenerateOptimized() }
                            }
                        }
                    }
                    .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
                }
                .padding()
                .background(.bar)
            }
        }
    }

    // MARK: - Video Comparison View

    private var videoComparisonView: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                // Full-width draggable video comparison
                ZStack {
                    // Original (right/bottom layer)
                    if let player = originalPlayer {
                        VideoPlayerView(player: player)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }

                    // Optimized (left/top layer, clipped by slider)
                    if let player = optimizedPlayer {
                        GeometryReader { videoGeo in
                            VideoPlayerView(player: player)
                                .frame(width: videoGeo.size.width, height: videoGeo.size.height)
                                .mask(
                                    Rectangle()
                                        .frame(width: videoGeo.size.width * sliderPosition)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                )
                        }
                    }

                    // Draggable slider handle
                    GeometryReader { sliderGeo in
                        VStack {
                            Capsule()
                                .fill(.white)
                                .frame(width: 4)
                                .shadow(color: .black.opacity(0.3), radius: 2)
                                .overlay {
                                    Circle()
                                        .fill(.white)
                                        .frame(width: 40, height: 40)
                                        .shadow(color: .black.opacity(0.2), radius: 4)
                                        .overlay {
                                            HStack(spacing: 2) {
                                                Image(systemName: "chevron.left")
                                                    .font(.system(size: 10, weight: .bold))
                                                Image(systemName: "chevron.right")
                                                    .font(.system(size: 10, weight: .bold))
                                            }
                                            .foregroundStyle(.gray)
                                        }
                                }
                        }
                        .frame(width: 4)
                        .position(x: sliderGeo.size.width * sliderPosition, y: sliderGeo.size.height / 2)
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    isDragging = true
                                    let newPosition = value.location.x / sliderGeo.size.width
                                    sliderPosition = min(max(newPosition, 0), 1)
                                }
                                .onEnded { _ in
                                    isDragging = false
                                }
                        )
                    }

                    // Labels in corners
                    VStack {
                        HStack {
                            Text("Optimized")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(.green.opacity(0.8), in: RoundedRectangle(cornerRadius: 6))
                                .padding()

                            Spacer()

                            Text("Original")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(.blue.opacity(0.8), in: RoundedRectangle(cornerRadius: 6))
                                .padding()
                        }
                        Spacer()
                    }
                }
                .background(.black)

                // Bottom controls
                VStack(spacing: 12) {
                    // Video playback controls
                    VStack(spacing: 12) {
                        HStack(spacing: 20) {
                            Button {
                                togglePlayback()
                            } label: {
                                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                    .font(.title2)
                            }
                            .buttonStyle(.bordered)

                            VStack(spacing: 4) {
                                Slider(value: $currentTime, in: 0...max(duration, 1), onEditingChanged: { editing in
                                    if !editing {
                                        seekTo(currentTime)
                                    }
                                })
                                HStack {
                                    Text(formatTime(currentTime))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text(formatTime(duration))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .padding()
                    .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))

                    sizeSummary

                    // Video settings (collapsible)
                    VStack(alignment: .leading, spacing: 0) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showQualitySettings.toggle()
                            }
                        } label: {
                            HStack {
                                Text("Quality Settings")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .rotationEffect(.degrees(showQualitySettings ? 90 : 0))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding()

                        if showQualitySettings {
                            videoSettingsControls
                                .padding([.horizontal, .bottom])
                                .padding(.top, 4)
                        }
                    }
                    .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
                }
                .padding()
                .background(.bar)
            }
        }
    }

    private var videoSettingsControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Codec
            HStack {
                Text("Video Codec")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Picker("Codec", selection: $videoCodec) {
                    ForEach(VideoCodec.availableCases) { codec in
                        Text(codec.shortLabel).tag(codec)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 200)
            }

            // Resolution
            HStack {
                Text("Max Resolution")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Picker("Resolution", selection: $maxVideoResolution) {
                    ForEach(VideoResolution.allCases) { resolution in
                        Text(resolution.rawValue).tag(resolution)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 200)
            }

            // Frame Rate
            HStack {
                Text("Max Frame Rate")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Picker("Frame Rate", selection: $maxFrameRate) {
                    ForEach(MaxFrameRate.allCases) { frameRate in
                        Text(frameRate.rawValue).tag(frameRate)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 200)
            }
        }
        .onChange(of: videoCodec) { _, _ in
            Task { await regenerateOptimizedVideo() }
        }
        .onChange(of: maxVideoResolution) { _, _ in
            Task { await regenerateOptimizedVideo() }
        }
        .onChange(of: maxFrameRate) { _, _ in
            Task { await regenerateOptimizedVideo() }
        }
    }

    // Simple wrapper for AVPlayer without built-in controls
    private struct VideoPlayerView: View {
        let player: AVPlayer

        var body: some View {
            #if os(iOS)
            VideoPlayerRepresentable(player: player)
            #else
            VideoPlayerNSRepresentable(player: player)
            #endif
        }
    }

    #if os(iOS)
    private struct VideoPlayerRepresentable: UIViewRepresentable {
        let player: AVPlayer

        func makeUIView(context: Context) -> PlayerUIView {
            let view = PlayerUIView()
            view.playerLayer.player = player
            return view
        }

        func updateUIView(_ uiView: PlayerUIView, context: Context) {
            uiView.playerLayer.player = player
        }
    }

    private class PlayerUIView: UIView {
        override class var layerClass: AnyClass {
            AVPlayerLayer.self
        }

        var playerLayer: AVPlayerLayer {
            layer as! AVPlayerLayer
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            playerLayer.videoGravity = .resizeAspect
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
    }
    #else
    private struct VideoPlayerNSRepresentable: NSViewRepresentable {
        let player: AVPlayer

        func makeNSView(context: Context) -> PlayerNSView {
            let view = PlayerNSView()
            view.playerLayer.player = player
            return view
        }

        func updateNSView(_ nsView: PlayerNSView, context: Context) {
            nsView.playerLayer.player = player
        }
    }

    private class PlayerNSView: NSView {
        let playerLayer: AVPlayerLayer

        override init(frame frameRect: NSRect) {
            playerLayer = AVPlayerLayer()
            playerLayer.videoGravity = .resizeAspect
            super.init(frame: frameRect)
            self.wantsLayer = true
            self.layer?.addSublayer(playerLayer)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func layout() {
            super.layout()
            playerLayer.frame = self.bounds
        }
    }
    #endif

    private var sizeSummary: some View {
        HStack(spacing: 20) {
            VStack(spacing: 4) {
                Text("Original")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(ByteCountFormatter.string(fromByteCount: originalSize, countStyle: .file))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
            }
            .frame(maxWidth: .infinity)

            if optimizedSize > 0 && originalSize > 0 {
                VStack(spacing: 4) {
                    Text("Savings")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    let savings = originalSize - optimizedSize
                    let pct = Double(savings) / Double(originalSize) * 100
                    Text(savings > 0 ? "-\(Int(pct))%" : String(localized: "No change"))
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(savings > 0 ? .green : .secondary)
                }
                .frame(maxWidth: .infinity)
            }

            VStack(spacing: 4) {
                Text("Optimized")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(optimizedSize > 0
                     ? ByteCountFormatter.string(fromByteCount: optimizedSize, countStyle: .file)
                     : "--")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
            }
            .frame(maxWidth: .infinity)
        }
        .padding()
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Preview Generation

    private func generatePreview() async {
        originalSize = asset.fileSize

        if asset.isImage {
            await generateImagePreview()
        } else if asset.isVideo {
            await generateVideoPreview()
        } else {
            await MainActor.run {
                errorMessage = String(localized: "Preview not available for this file type.")
                isLoading = false
            }
        }
    }

    private func generateImagePreview() async {
        let photosService = PhotosService()

        do {
            let (data, _) = try await photosService.requestImageData(for: asset.phAsset)

            // Show original
            #if os(iOS)
            if let uiImage = UIImage(data: data) {
                await MainActor.run {
                    originalImage = Image(uiImage: uiImage)
                }
            }
            #else
            if let nsImage = NSImage(data: data) {
                await MainActor.run {
                    originalImage = Image(nsImage: nsImage)
                }
            }
            #endif

            // Generate optimized
            let optimizer = ImageOptimizer()
            let settings = config.toOptimizationSettings()
            let optimizedData = try await optimizer.optimizeImage(
                data: data, sourceType: asset.resourceType, settings: settings
            )

            #if os(iOS)
            if let uiImage = UIImage(data: optimizedData) {
                await MainActor.run {
                    optimizedImage = Image(uiImage: uiImage)
                    optimizedSize = Int64(optimizedData.count)
                    isLoading = false
                }
            }
            #else
            if let nsImage = NSImage(data: optimizedData) {
                await MainActor.run {
                    optimizedImage = Image(nsImage: nsImage)
                    optimizedSize = Int64(optimizedData.count)
                    isLoading = false
                }
            }
            #endif
        } catch {
            await MainActor.run {
                errorMessage = String(localized: "Could not load image: \(error.localizedDescription)")
                isLoading = false
            }
        }
    }

    private func generateVideoPreview() async {
        let photosService = PhotosService()

        do {
            // Get original video URL
            let videoURL = try await photosService.requestVideoURL(for: asset.phAsset)

            // Extract 10-second sample from the video
            let sampleURL = try await extractVideoSample(from: videoURL, duration: 10.0)

            await MainActor.run {
                originalVideoURL = sampleURL
            }

            // Optimize the sample
            let videoOptimizer = VideoOptimizer()
            let settings = config.toOptimizationSettings()
            let outputDirectory = FileManager.default.temporaryDirectory
            let optimizedURL = try await videoOptimizer.optimizeVideo(
                at: sampleURL,
                settings: settings,
                outputDirectory: outputDirectory,
                progressCallback: { _ in }
            )

            let optimizedAttrs = try FileManager.default.attributesOfItem(atPath: optimizedURL.path)
            let optimizedSampleSize = optimizedAttrs[.size] as? Int64 ?? 0

            // Extrapolate to full video size
            let videoDuration = try await getVideoDuration(url: videoURL)
            let sampleDuration = min(10.0, videoDuration)
            let scaleFactor = sampleDuration > 0 ? videoDuration / sampleDuration : 1.0

            await MainActor.run {
                optimizedVideoURL = optimizedURL
                originalSize = asset.fileSize
                optimizedSize = Int64(Double(optimizedSampleSize) * scaleFactor)

                // Create looping players
                setupVideoPlayers()
                isLoading = false
            }
        } catch {
            await MainActor.run {
                errorMessage = String(localized: "Could not generate video preview: \(error.localizedDescription)")
                isLoading = false
            }
        }
    }

    private func extractVideoSample(from url: URL, duration: Double) async throws -> URL {
        let asset = AVURLAsset(url: url)
        let videoDuration = try await asset.load(.duration).seconds
        let sampleDuration = min(duration, videoDuration)

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("original_sample_\(UUID().uuidString).mov")

        guard let exportSession = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw NSError(domain: "Sami", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Could not create export session")])
        }

        exportSession.outputURL = outputURL
        exportSession.outputFileType = .mov
        exportSession.timeRange = CMTimeRange(
            start: .zero,
            duration: CMTime(seconds: sampleDuration, preferredTimescale: 600)
        )

        do {
            try await exportSession.export(to: outputURL, as: .mov)
        } catch {
            throw error
        }

        return outputURL
    }

    private func getVideoDuration(url: URL) async throws -> Double {
        let asset = AVURLAsset(url: url)
        return try await asset.load(.duration).seconds
    }

    private func setupVideoPlayers() {
        guard let originalURL = originalVideoURL, let optimizedURL = optimizedVideoURL else { return }

        let originalPlayerItem = AVPlayerItem(url: originalURL)
        let optimizedPlayerItem = AVPlayerItem(url: optimizedURL)

        originalPlayer = AVPlayer(playerItem: originalPlayerItem)
        optimizedPlayer = AVPlayer(playerItem: optimizedPlayerItem)

        // Enable looping
        NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: originalPlayerItem,
            queue: .main
        ) { _ in
            Task { @MainActor in
                originalPlayer?.seek(to: .zero)
                if isPlaying {
                    originalPlayer?.play()
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: optimizedPlayerItem,
            queue: .main
        ) { _ in
            Task { @MainActor in
                optimizedPlayer?.seek(to: .zero)
                if isPlaying {
                    optimizedPlayer?.play()
                }
            }
        }

        // Set up time observer
        if let player = originalPlayer {
            let interval = CMTime(seconds: 0.1, preferredTimescale: 600)
            player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
                Task { @MainActor in
                    currentTime = time.seconds
                }
            }

            if let item = player.currentItem {
                Task { @MainActor in
                    // Handle the failure here rather than throwing into a task
                    // nobody awaits — an unloadable duration leaves the current
                    // value alone. Swift 6 rejects the discarded-throw form.
                    duration = (try? await item.asset.load(.duration).seconds) ?? duration
                }
            }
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

    private func seekTo(_ time: Double) {
        let cmTime = CMTime(seconds: time, preferredTimescale: 600)
        originalPlayer?.seek(to: cmTime)
        optimizedPlayer?.seek(to: cmTime)
    }

    private func formatTime(_ seconds: Double) -> String {
        let minutes = Int(seconds) / 60
        let secs = Int(seconds) % 60
        return String(format: "%d:%02d", minutes, secs)
    }

    private func cleanupVideoPlayers() {
        originalPlayer?.pause()
        optimizedPlayer?.pause()
        originalPlayer = nil
        optimizedPlayer = nil

        // Clean up temporary files
        if let url = originalVideoURL {
            try? FileManager.default.removeItem(at: url)
        }
        if let url = optimizedVideoURL {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func regenerateOptimizedVideo() async {
        guard asset.isVideo, let originalURL = originalVideoURL else { return }

        let wasPlaying = isPlaying
        if wasPlaying {
            togglePlayback()
        }

        do {
            // Update config with new settings
            var modifiedConfig = config
            modifiedConfig.videoCodec = videoCodec
            modifiedConfig.maxVideoResolution = maxVideoResolution
            modifiedConfig.maxFrameRate = maxFrameRate
            let settings = modifiedConfig.toOptimizationSettings()

            // Re-optimize with new settings
            let videoOptimizer = VideoOptimizer()
            let outputDirectory = FileManager.default.temporaryDirectory
            let newOptimizedURL = try await videoOptimizer.optimizeVideo(
                at: originalURL,
                settings: settings,
                outputDirectory: outputDirectory,
                progressCallback: { _ in }
            )

            // Clean up old optimized video
            if let oldURL = optimizedVideoURL {
                try? FileManager.default.removeItem(at: oldURL)
            }

            // Update size
            let optimizedAttrs = try FileManager.default.attributesOfItem(atPath: newOptimizedURL.path)
            let optimizedSampleSize = optimizedAttrs[.size] as? Int64 ?? 0

            let photosService = PhotosService()
            let fullVideoURL = try await photosService.requestVideoURL(for: asset.phAsset)
            let videoDuration = try await getVideoDuration(url: fullVideoURL)
            let sampleDuration = min(10.0, videoDuration)
            let scaleFactor = sampleDuration > 0 ? videoDuration / sampleDuration : 1.0

            await MainActor.run {
                optimizedVideoURL = newOptimizedURL
                optimizedSize = Int64(Double(optimizedSampleSize) * scaleFactor)

                // Update player
                cleanupOptimizedPlayer()
                if let url = optimizedVideoURL {
                    let playerItem = AVPlayerItem(url: url)
                    optimizedPlayer = AVPlayer(playerItem: playerItem)
                    setupLooping(for: optimizedPlayer, item: playerItem)
                }

                // Sync playback position
                if let time = originalPlayer?.currentTime() {
                    optimizedPlayer?.seek(to: time)
                }

                if wasPlaying {
                    togglePlayback()
                }
            }
        } catch {
            // Silently fail on re-generation
        }
    }

    private func cleanupOptimizedPlayer() {
        optimizedPlayer?.pause()
        optimizedPlayer = nil
    }

    private func setupLooping(for player: AVPlayer?, item: AVPlayerItem) {
        NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { _ in
            Task { @MainActor in
                player?.seek(to: .zero)
                if isPlaying {
                    player?.play()
                }
            }
        }
    }

    private func regenerateOptimized() async {
        guard asset.isImage else { return }

        let photosService = PhotosService()

        do {
            let (data, _) = try await photosService.requestImageData(for: asset.phAsset)
            var modifiedConfig = config
            modifiedConfig.imageQuality = quality
            let settings = modifiedConfig.toOptimizationSettings()

            let optimizer = ImageOptimizer()
            let optimizedData = try await optimizer.optimizeImage(
                data: data, sourceType: asset.resourceType, settings: settings
            )

            #if os(iOS)
            if let uiImage = UIImage(data: optimizedData) {
                await MainActor.run {
                    optimizedImage = Image(uiImage: uiImage)
                    optimizedSize = Int64(optimizedData.count)
                }
            }
            #else
            if let nsImage = NSImage(data: optimizedData) {
                await MainActor.run {
                    optimizedImage = Image(nsImage: nsImage)
                    optimizedSize = Int64(optimizedData.count)
                }
            }
            #endif
        } catch {
            // Silently fail on re-generation
        }
    }
}

#Preview {
    Text(verbatim: "Preview requires Photos asset")
}
