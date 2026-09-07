import SwiftUI
import Photos
import AVFoundation

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// View for previewing optimization results on a single asset before applying
struct OptimizationPreviewView: View {
    let asset: MediaAsset

    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    @State private var originalImage: Image?
    @State private var optimizedImage: Image?
    @State private var originalData: Data?
    @State private var optimizedData: Data?
    @State private var isLoading = true
    @State private var isProcessing = false
    @State private var hasOptimized = false
    @State private var errorMessage: String?
    @State private var showingComparison = false

    // Video specific
    @State private var videoThumbnail: Image?
    @State private var estimatedVideoSize: Int64?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    // Asset Info Header
                    assetInfoHeader

                    // Preview Area
                    if asset.isImage {
                        imagePreviewSection
                    } else if asset.isVideo {
                        videoPreviewSection
                    }

                    // Size Comparison / Estimation
                    if hasOptimized || estimatedVideoSize != nil {
                        sizeComparisonSection
                    }

                    // Error Message
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .padding()
                            .background(.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    }

                    // Actions
                    actionButtons
                }
                .padding()
            }
            .navigationTitle("Preview Optimization")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        dismiss()
                    }
                }
            }
            .task {
                await loadPreview()
            }
        }
    }

    // MARK: - Asset Info Header

    private var assetInfoHeader: some View {
        VStack(spacing: 12) {
            HStack(spacing: 16) {
                // Type badge
                Label(asset.resourceType.rawValue, systemImage: asset.resourceType.icon)
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.blue.opacity(0.1), in: Capsule())
                    .foregroundStyle(.blue)

                // Resolution
                if asset.pixelWidth > 0 && asset.pixelHeight > 0 {
                    Text("\(asset.pixelWidth) × \(asset.pixelHeight)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                // Date
                if let date = asset.creationDate {
                    Text(date, style: .date)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Text(asset.fileName)
                .font(.headline)
                .lineLimit(2)
                .multilineTextAlignment(.center)

            Text(asset.resourceType.compressionDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Image Preview Section

    private var imagePreviewSection: some View {
        VStack(spacing: 16) {
            if showingComparison && originalImage != nil && optimizedImage != nil {
                // Side-by-side comparison
                HStack(spacing: 8) {
                    VStack {
                        Text("Original")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)

                        originalImage?
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxHeight: 200)
                            .clipShape(RoundedRectangle(cornerRadius: 8))

                        Text(asset.formattedFileSize)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    VStack {
                        Text("Optimized")
                            .font(.caption.bold())
                            .foregroundStyle(.green)

                        optimizedImage?
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxHeight: 200)
                            .clipShape(RoundedRectangle(cornerRadius: 8))

                        if let size = optimizedData?.count {
                            Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                                .font(.caption)
                                .foregroundStyle(.green)
                        }
                    }
                }
            } else {
                // Single image view
                Group {
                    if let image = optimizedImage ?? originalImage {
                        image
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxHeight: 300)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    } else {
                        Rectangle()
                            .fill(.quaternary)
                            .frame(height: 200)
                            .overlay {
                                if isLoading || isProcessing {
                                    VStack(spacing: 8) {
                                        ProgressView()
                                        Text(isLoading ? "Loading..." : "Processing...")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                } else {
                                    Image(systemName: asset.resourceType.icon)
                                        .font(.largeTitle)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }
            }

            // Toggle comparison view
            if hasOptimized && originalImage != nil && optimizedImage != nil {
                Button {
                    withAnimation {
                        showingComparison.toggle()
                    }
                } label: {
                    Label(
                        showingComparison ? "Single View" : "Compare Side by Side",
                        systemImage: showingComparison ? "rectangle" : "rectangle.split.2x1"
                    )
                    .font(.caption)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    // MARK: - Video Preview Section

    private var videoPreviewSection: some View {
        VStack(spacing: 16) {
            // Video thumbnail
            Group {
                if let thumbnail = videoThumbnail {
                    thumbnail
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxHeight: 250)
                        .overlay(alignment: .center) {
                            Image(systemName: "play.circle.fill")
                                .font(.system(size: 50))
                                .foregroundStyle(.white.opacity(0.8))
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                } else {
                    Rectangle()
                        .fill(.quaternary)
                        .aspectRatio(16/9, contentMode: .fit)
                        .overlay {
                            if isLoading {
                                VStack(spacing: 8) {
                                    ProgressView()
                                    Text("Loading thumbnail...")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } else {
                                VStack(spacing: 8) {
                                    Image(systemName: "video")
                                        .font(.largeTitle)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }

            // Video info
            HStack(spacing: 16) {
                Label("\(Int(asset.duration))s", systemImage: "clock")
                Label("\(asset.pixelWidth)×\(asset.pixelHeight)", systemImage: "aspectratio")
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            // Video optimization note
            VStack(spacing: 8) {
                Text("Video will be transcoded to HEVC")
                    .font(.subheadline.bold())

                Text("Max resolution: \(appState.settings.maxVideoResolution.rawValue)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if appState.settings.preserveVideoHDR {
                    Label("HDR will be preserved", systemImage: "sparkles")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            .padding()
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        }
    }

    // MARK: - Size Comparison Section

    private var sizeComparisonSection: some View {
        VStack(spacing: 12) {
            Text("Size Comparison")
                .font(.subheadline.bold())

            HStack(spacing: 20) {
                VStack(spacing: 4) {
                    Text("Original")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(asset.formattedFileSize)
                        .font(.title3.monospacedDigit())
                }

                Image(systemName: "arrow.right")
                    .foregroundStyle(.secondary)

                VStack(spacing: 4) {
                    Text(asset.isVideo ? "Estimated" : "Optimized")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if let size = optimizedData?.count {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                            .font(.title3.monospacedDigit())
                            .foregroundStyle(.green)
                    } else if let estimatedSize = estimatedVideoSize {
                        Text(ByteCountFormatter.string(fromByteCount: estimatedSize, countStyle: .file))
                            .font(.title3.monospacedDigit())
                            .foregroundStyle(.green)
                    }
                }
            }

            // Savings
            let optimizedSize: Int64 = {
                if let size = optimizedData?.count {
                    return Int64(size)
                } else if let estimated = estimatedVideoSize {
                    return estimated
                }
                return asset.fileSize
            }()

            let savings = asset.fileSize - optimizedSize
            let percentage = Double(savings) / Double(asset.fileSize) * 100

            if savings > 0 {
                HStack {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(.green)
                    Text("Save \(ByteCountFormatter.string(fromByteCount: savings, countStyle: .file)) (\(Int(percentage))%)")
                        .font(.subheadline.bold())
                        .foregroundStyle(.green)
                }
                .padding()
                .background(.green.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }

            if asset.isVideo {
                Text("Actual savings may vary based on content")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Action Buttons

    private var actionButtons: some View {
        VStack(spacing: 12) {
            if asset.isImage && !hasOptimized {
                Button {
                    Task {
                        await runPreviewOptimization()
                    }
                } label: {
                    if isProcessing {
                        HStack {
                            ProgressView()
                                .progressViewStyle(.circular)
                            Text("Processing...")
                        }
                    } else {
                        Label("Generate Preview", systemImage: "wand.and.stars")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isProcessing || isLoading)
            }

            if hasOptimized {
                HStack(spacing: 16) {
                    Button {
                        // Reset to try again
                        hasOptimized = false
                        optimizedImage = nil
                        optimizedData = nil
                    } label: {
                        Label("Reset", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(.bordered)

                    Button {
                        addToQueue()
                    } label: {
                        Label("Add to Queue", systemImage: "plus.circle")
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                // Always show add to queue option
                Button {
                    addToQueue()
                } label: {
                    Label("Add to Queue", systemImage: "plus.circle")
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.vertical)
    }

    // MARK: - Actions

    private func loadPreview() async {
        isLoading = true

        if asset.isImage {
            await loadImagePreview()
        } else if asset.isVideo {
            await loadVideoPreview()
        }

        isLoading = false
    }

    private func loadImagePreview() async {
        let service = PhotosService()

        // Request a reasonably sized preview (not full resolution for memory)
        // Use the actual pixel dimensions but cap at 2000px for preview
        let maxDimension: CGFloat = 2000
        let scale = min(maxDimension / CGFloat(asset.pixelWidth), maxDimension / CGFloat(asset.pixelHeight), 1.0)
        let targetSize = CGSize(
            width: CGFloat(asset.pixelWidth) * scale,
            height: CGFloat(asset.pixelHeight) * scale
        )

        if let platformImage = await service.requestThumbnail(for: asset.phAsset, size: targetSize) {
            await MainActor.run {
                #if os(iOS)
                originalImage = Image(uiImage: platformImage)
                #else
                originalImage = Image(nsImage: platformImage)
                #endif
            }
        }
    }

    private func loadVideoPreview() async {
        let service = PhotosService()

        // Get video thumbnail
        let targetSize = CGSize(width: 800, height: 450)
        if let platformImage = await service.requestThumbnail(for: asset.phAsset, size: targetSize) {
            await MainActor.run {
                #if os(iOS)
                videoThumbnail = Image(uiImage: platformImage)
                #else
                videoThumbnail = Image(nsImage: platformImage)
                #endif
            }
        }

        // Estimate video size
        let videoOptimizer = VideoOptimizer()
        let estimated = videoOptimizer.estimateOptimizedSize(
            originalSize: asset.fileSize,
            sourceResolution: CGSize(width: asset.pixelWidth, height: asset.pixelHeight),
            settings: appState.settings
        )

        await MainActor.run {
            estimatedVideoSize = estimated
        }
    }

    private func runPreviewOptimization() async {
        guard asset.isImage else {
            return
        }

        isProcessing = true
        errorMessage = nil

        do {
            let photosService = PhotosService()
            let imageOptimizer = ImageOptimizer()

            // Get original image data
            let (data, _) = try await photosService.requestImageData(for: asset.phAsset)
            originalData = data

            // Optimize
            let optimized = try await imageOptimizer.optimizeImage(
                data: data,
                sourceType: asset.resourceType,
                settings: appState.settings
            )
            optimizedData = optimized

            // Create optimized image for display
            #if os(iOS)
            if let uiImage = UIImage(data: optimized) {
                await MainActor.run {
                    optimizedImage = Image(uiImage: uiImage)
                    hasOptimized = true
                    isProcessing = false
                }
            } else {
                throw OptimizationPreviewError.failedToCreateImage
            }
            #else
            if let nsImage = NSImage(data: optimized) {
                await MainActor.run {
                    optimizedImage = Image(nsImage: nsImage)
                    hasOptimized = true
                    isProcessing = false
                }
            } else {
                throw OptimizationPreviewError.failedToCreateImage
            }
            #endif
        } catch {
            await MainActor.run {
                errorMessage = error.localizedDescription
                isProcessing = false
            }
        }
    }

    private func addToQueue() {
        // Optimization is now handled inline via the task runner
        dismiss()
    }
}

// MARK: - Errors

enum OptimizationPreviewError: LocalizedError {
    case failedToCreateImage

    var errorDescription: String? {
        switch self {
        case .failedToCreateImage:
            return String(localized: "Failed to create image from optimized data")
        }
    }
}

// MARK: - Duration Formatting Extension

extension TimeInterval {
    func formattedDuration() -> String {
        let minutes = Int(self) / 60
        let seconds = Int(self) % 60
        if minutes > 0 {
            return "\(minutes)m \(seconds)s"
        } else {
            return "\(seconds)s"
        }
    }
}

// MARK: - Preview

#Preview {
    // Preview requires a real PHAsset, so this is a placeholder
    Text(verbatim: "OptimizationPreviewView requires a real MediaAsset")
}
