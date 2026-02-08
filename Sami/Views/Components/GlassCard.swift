import SwiftUI

/// Reusable Liquid Glass card component
struct GlassCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding()
            #if os(iOS)
            .glassEffect(.regular.interactive())
            #else
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            #endif
    }
}

/// Glass button style for action buttons
struct GlassButtonStyle: ButtonStyle {
    var tint: Color?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            #if os(iOS)
            .glassEffect(tint.map { .regular.tint($0) } ?? .regular)
            #else
            .background(tint ?? .accentColor, in: Capsule())
            .opacity(configuration.isPressed ? 0.8 : 1.0)
            #endif
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.easeInOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// Container for grouping glass effect elements with morphing
struct GlassActionBar<Content: View>: View {
    let spacing: CGFloat
    let content: Content

    init(spacing: CGFloat = 12, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        #if os(iOS)
        GlassEffectContainer(spacing: spacing) {
            content
        }
        #else
        HStack(spacing: spacing) {
            content
        }
        .padding()
        .background(.regularMaterial, in: Capsule())
        #endif
    }
}

/// Asset info card with glass styling
struct AssetInfoCard: View {
    let asset: MediaAsset
    let thumbnail: Image?

    var body: some View {
        HStack(spacing: 12) {
            // Thumbnail
            Group {
                if let thumbnail {
                    thumbnail
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Rectangle()
                        .fill(.quaternary)
                        .overlay {
                            Image(systemName: asset.resourceType.icon)
                                .font(.title2)
                                .foregroundStyle(.secondary)
                        }
                }
            }
            .frame(width: 60, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            // Info
            VStack(alignment: .leading, spacing: 4) {
                Text(asset.fileName)
                    .font(.headline)
                    .lineLimit(1)

                HStack(spacing: 8) {
                    Label(asset.resourceType.rawValue, systemImage: asset.resourceType.icon)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Text(asset.formattedFileSize)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                if asset.isImage {
                    Text(asset.resolution)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            // Indicators
            VStack(spacing: 4) {
                if asset.isFavorite {
                    Image(systemName: "heart.fill")
                        .foregroundStyle(.red)
                }
                if asset.isInAlbum {
                    Image(systemName: "rectangle.stack.fill")
                        .foregroundStyle(.blue)
                }
            }
            .font(.caption)
        }
        .padding(12)
        #if os(iOS)
        .glassEffect(.regular)
        #else
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        #endif
    }
}

/// Statistics card with glass styling
struct StatisticsCard: View {
    let title: String
    let value: String
    let icon: String
    var trend: String? = nil
    var trendColor: Color = .green

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(.secondary)

                Spacer()

                if let trend {
                    Text(trend)
                        .font(.caption)
                        .foregroundStyle(trendColor)
                }
            }

            Text(value)
                .font(.title.bold())

            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
        #if os(iOS)
        .glassEffect(.regular)
        #else
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        #endif
    }
}

/// Progress card for optimization
struct OptimizationProgressCard: View {
    let fileName: String
    let resourceType: MediaResourceType
    let progress: Double
    var status: String = "Optimizing..."

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: resourceType.icon)
                    .foregroundStyle(.secondary)

                Text(fileName)
                    .font(.headline)
                    .lineLimit(1)

                Spacer()

                Text("\(Int(progress * 100))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            ProgressView(value: progress)
                .progressViewStyle(.linear)

            Text(status)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
        #if os(iOS)
        .glassEffect(.regular)
        #else
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        #endif
    }
}

/// Dual progress indicator showing current item and overall batch progress
struct DualProgressIndicator: View {
    let progress: OptimizationProgress

    var body: some View {
        VStack(spacing: 12) {
            // Current item progress
            if let item = progress.currentItem {
                CurrentItemProgressView(item: item)
            }

            // Overall progress
            OverallProgressView(batch: progress.overall)
        }
        .padding()
        #if os(iOS)
        .glassEffect(.regular)
        #else
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        #endif
    }
}

/// Current item being processed
struct CurrentItemProgressView: View {
    let item: ItemProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: item.phase.icon)
                    .foregroundStyle(.blue)
                    .frame(width: 20)

                Text(item.fileName)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)

                Spacer()

                Text(item.phase.rawValue)
                    .font(.caption)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.blue.opacity(0.15), in: Capsule())
                    .foregroundStyle(.blue)
            }

            ProgressView(value: item.progress)
                .progressViewStyle(.linear)
                .tint(.blue)

            HStack {
                Text("\(Int(item.progress * 100))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                Spacer()

                // Round to nearest second to prevent constant flickering
                if let remaining = item.estimatedTimeRemaining, remaining > 1 {
                    let roundedRemaining = (remaining / 1.0).rounded() * 1.0
                    Text("~\(formatTime(roundedRemaining)) remaining")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .id(Int(roundedRemaining))  // Only update when rounded value changes
                }
            }
        }
    }

    private func formatTime(_ interval: TimeInterval) -> String {
        let seconds = Int(interval)
        if seconds < 60 {
            return "\(seconds)s"
        }
        let minutes = seconds / 60
        let secs = seconds % 60
        return "\(minutes)m \(secs)s"
    }
}

/// Overall batch progress
struct OverallProgressView: View {
    let batch: BatchProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Overall Progress")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                Text("\(batch.completedItems)/\(batch.totalItems) items")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            // Segmented progress bar
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    // Background
                    RoundedRectangle(cornerRadius: 4)
                        .fill(.quaternary)

                    // Completed (green)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(.green)
                        .frame(width: geometry.size.width * batch.progress)

                    // Failed indicator (red)
                    if batch.failedItems > 0 {
                        let failedProgress = Double(batch.failedItems) / Double(batch.totalItems)
                        RoundedRectangle(cornerRadius: 4)
                            .fill(.red)
                            .frame(width: geometry.size.width * failedProgress)
                            .offset(x: geometry.size.width * batch.progress)
                    }
                }
            }
            .frame(height: 8)

            HStack {
                // Bytes processed
                Text("\(formatBytes(batch.processedBytes)) / \(formatBytes(batch.totalBytes))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                Spacer()

                if let remaining = batch.estimatedTimeRemaining, remaining > 0 {
                    Text("~\(formatTime(remaining))")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }

            // Stats row
            if batch.completedItems > 0 || batch.failedItems > 0 {
                HStack(spacing: 16) {
                    if batch.completedItems > 0 {
                        Label("\(batch.completedItems) completed", systemImage: "checkmark.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(.green)
                    }

                    if batch.failedItems > 0 {
                        Label("\(batch.failedItems) failed", systemImage: "xmark.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }

                    if batch.remainingItems > 0 {
                        Label("\(batch.remainingItems) remaining", systemImage: "clock")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func formatTime(_ interval: TimeInterval) -> String {
        let seconds = Int(interval)
        if seconds < 60 {
            return "\(seconds)s"
        }
        let minutes = seconds / 60
        if minutes < 60 {
            return "\(minutes)m"
        }
        let hours = minutes / 60
        let mins = minutes % 60
        return "\(hours)h \(mins)m"
    }
}

// MARK: - Previews

#Preview("Glass Card") {
    GlassCard {
        Text("Hello, Liquid Glass!")
    }
    .padding()
}

#Preview("Statistics Card") {
    StatisticsCard(
        title: "Space Saved",
        value: "2.4 GB",
        icon: "arrow.down.circle.fill",
        trend: "+15%",
        trendColor: .green
    )
    .padding()
}
