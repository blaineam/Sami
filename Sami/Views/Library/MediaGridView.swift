import SwiftUI
import Photos

/// Grid-based view for displaying media assets with size and time tags
struct MediaGridView: View {
    let assets: [MediaAsset]
    @Binding var selectedAssets: Set<String>
    let selectionMode: GridSelectionMode
    let onTapAsset: (MediaAsset) -> Void

    // Adaptive grid: 3 columns on iPhone, 4-6 on iPad/Mac
    private let columns = [
        GridItem(.adaptive(minimum: 100, maximum: 150), spacing: 2)
    ]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 2) {
                ForEach(assets) { asset in
                    MediaGridItem(
                        asset: asset,
                        isSelected: selectedAssets.contains(asset.id),
                        selectionMode: selectionMode,
                        onTap: { handleTap(asset) },
                        onLongPress: { handleLongPress(asset) }
                    )
                }
            }
            .padding(.horizontal, 2)
        }
    }

    private func handleTap(_ asset: MediaAsset) {
        switch selectionMode {
        case .preview:
            onTapAsset(asset)
        case .selection:
            if selectedAssets.contains(asset.id) {
                selectedAssets.remove(asset.id)
            } else {
                selectedAssets.insert(asset.id)
            }
        }
    }

    private func handleLongPress(_ asset: MediaAsset) {
        // Long press always opens preview regardless of mode
        onTapAsset(asset)
    }
}

/// Individual grid item with thumbnail, size tag, and time tag
struct MediaGridItem: View {
    let asset: MediaAsset
    let isSelected: Bool
    let selectionMode: GridSelectionMode
    let onTap: () -> Void
    let onLongPress: () -> Void

    @State private var thumbnail: Image?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                // Thumbnail
                thumbnailView
                    .frame(width: geometry.size.width, height: geometry.size.width)

                // Tags overlay (bottom)
                VStack {
                    Spacer()
                    HStack(spacing: 4) {
                        // Size tag (bottom-left)
                        SizeTag(size: asset.fileSize)

                        Spacer()

                        // Relative time tag (bottom-right)
                        RelativeTimeTag(date: asset.creationDate)
                    }
                    .padding(4)
                }

                // Video duration badge (top-right)
                if asset.isVideo {
                    VStack {
                        HStack {
                            Spacer()
                            VideoDurationBadge(duration: asset.duration)
                                .padding(4)
                        }
                        Spacer()
                    }
                }

                // Media type badge (top-left)
                VStack {
                    HStack {
                        MediaTypeBadge(resourceType: asset.resourceType)
                            .padding(4)
                        Spacer()
                    }
                    Spacer()
                }

                // Selection overlay
                if selectionMode == .selection {
                    SelectionOverlay(isSelected: isSelected)
                }

                // Favorite indicator
                if asset.isFavorite {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Image(systemName: "heart.fill")
                                .font(.caption2)
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.5), radius: 1)
                                .padding(4)
                        }
                    }
                    .padding(.bottom, 20) // Above the tags
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .contentShape(Rectangle())
        .onTapGesture { onTap() }
        .onLongPressGesture { onLongPress() }
        .task { await loadThumbnail() }
    }

    @ViewBuilder
    private var thumbnailView: some View {
        if let thumbnail {
            thumbnail
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else {
            Rectangle()
                .fill(.quaternary)
                .overlay {
                    Image(systemName: asset.resourceType.icon)
                        .foregroundStyle(.secondary)
                        .font(.title2)
                }
        }
    }

    private func loadThumbnail() async {
        let service = PhotosService()
        if let platformImage = await service.requestThumbnail(
            for: asset.phAsset,
            size: CGSize(width: 200, height: 200)
        ) {
            #if os(iOS)
            thumbnail = Image(uiImage: platformImage)
            #else
            thumbnail = Image(nsImage: platformImage)
            #endif
        }
    }
}

// MARK: - Tag Components

/// Compact size tag showing file size (e.g., "5.2M", "1.2G")
struct SizeTag: View {
    let size: Int64

    var body: some View {
        Text(compactSize)
            .font(.caption2.weight(.semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(.black.opacity(0.6), in: Capsule())
    }

    private var compactSize: String {
        let mb = Double(size) / (1024 * 1024)
        if mb >= 1000 {
            return String(format: "%.1fG", mb / 1024)
        } else if mb >= 100 {
            return String(format: "%.0fM", mb)
        } else if mb >= 10 {
            return String(format: "%.1fM", mb)
        } else {
            return String(format: "%.1fM", mb)
        }
    }
}

/// Relative time tag (e.g., "2d", "3w", "2mo", "1yr")
struct RelativeTimeTag: View {
    let date: Date?

    var body: some View {
        if let date {
            Text(relativeString(for: date))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.white.opacity(0.9))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(.black.opacity(0.5), in: Capsule())
        }
    }

    private func relativeString(for date: Date) -> String {
        let now = Date()
        let seconds = now.timeIntervalSince(date)
        let minutes = seconds / 60
        let hours = minutes / 60
        let days = hours / 24
        let weeks = days / 7
        let months = days / 30
        let years = days / 365

        if years >= 1 {
            return "\(Int(years))y"
        } else if months >= 1 {
            return "\(Int(months))mo"
        } else if weeks >= 1 {
            return "\(Int(weeks))w"
        } else if days >= 1 {
            return "\(Int(days))d"
        } else if hours >= 1 {
            return "\(Int(hours))h"
        } else {
            return "now"
        }
    }
}

/// Video duration badge (e.g., "1:23", "10:45")
struct VideoDurationBadge: View {
    let duration: TimeInterval

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "play.fill")
                .font(.system(size: 8))
            Text(formattedDuration)
                .font(.caption2.monospacedDigit())
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(.black.opacity(0.6), in: Capsule())
    }

    private var formattedDuration: String {
        let totalSeconds = Int(duration)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        } else {
            return String(format: "%d:%02d", minutes, seconds)
        }
    }
}

/// Media type indicator badge
struct MediaTypeBadge: View {
    let resourceType: MediaResourceType

    var body: some View {
        // Only show for special types
        if shouldShow {
            Text(resourceType.rawValue)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(badgeColor.opacity(0.8), in: Capsule())
        }
    }

    private var shouldShow: Bool {
        switch resourceType {
        case .raw, .gif, .png, .webp:
            return true
        default:
            return false
        }
    }

    private var badgeColor: Color {
        switch resourceType {
        case .raw: return .orange
        case .gif: return .purple
        case .png: return .blue
        case .webp: return .teal
        default: return .gray
        }
    }
}

/// Selection overlay with checkmark
struct SelectionOverlay: View {
    let isSelected: Bool

    var body: some View {
        ZStack {
            // Dimming overlay when selected
            if isSelected {
                Color.black.opacity(0.3)
            }

            // Checkmark in top-right
            VStack {
                HStack {
                    Spacer()
                    ZStack {
                        Circle()
                            .fill(isSelected ? Color.blue : Color.white.opacity(0.3))
                            .frame(width: 24, height: 24)

                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(.white)
                        } else {
                            Circle()
                                .strokeBorder(Color.white.opacity(0.8), lineWidth: 2)
                                .frame(width: 24, height: 24)
                        }
                    }
                    .padding(6)
                }
                Spacer()
            }
        }
    }
}

// MARK: - Preview

#Preview {
    MediaGridView(
        assets: [],
        selectedAssets: .constant([]),
        selectionMode: .preview,
        onTapAsset: { _ in }
    )
}
