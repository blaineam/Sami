import SwiftUI

/// Dual progress indicator showing current item and overall batch progress
struct DualProgressIndicator: View {
    let progress: OptimizationProgress

    var body: some View {
        VStack(spacing: 12) {
            // Current item progress — the container always occupies the same height so
            // the per-item block never disappears between files. When there is no current
            // item (pre-first-file, post-last-file), we render a placeholder at reserved
            // height. This is THE fix for the disaster flicker: a height change on every
            // file transition used to shunt the whole progress card up and down.
            CurrentItemProgressContainer(item: progress.currentItem)

            // Overall progress
            OverallProgressView(batch: progress.overall)
        }
        .padding()
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Wrapper that holds a constant frame height. Keeping the frame fixed means SwiftUI
/// doesn't re-layout the surrounding card every time `currentItem` toggles between nil
/// and non-nil. We render a dimmed placeholder in the nil case instead of collapsing.
private struct CurrentItemProgressContainer: View {
    let item: ItemProgress?

    var body: some View {
        ZStack {
            if let item {
                CurrentItemProgressView(item: item)
                    .transition(.opacity)
            } else {
                // Same rough height as a populated row — keeps the card stable.
                HStack {
                    Image(systemName: "hourglass")
                        .foregroundStyle(.tertiary)
                        .frame(width: 20)
                    Text("Preparing…")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .topLeading)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: item?.assetId)
    }
}

/// Current item being processed. Every numeric label is monospaced so width doesn't
/// oscillate; the ETA uses a second-rounded `.id()` so the view identity only changes
/// once per second.
struct CurrentItemProgressView: View {
    let item: ItemProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: item.phase.icon)
                    .foregroundStyle(.blue)
                    .frame(width: 20)
                    .animation(nil, value: item.phase)  // No cross-dissolve on icon swap

                Text(item.fileName)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer()

                Text(item.phase.rawValue)
                    .font(.caption.monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.blue.opacity(0.15), in: Capsule())
                    .foregroundStyle(.blue)
                    .contentTransition(.identity)
            }

            ProgressView(value: item.progress)
                .progressViewStyle(.linear)
                .tint(.blue)
                .animation(nil, value: item.progress)

            HStack {
                Text("\(Int(item.progress * 100))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 36, alignment: .leading)
                    .contentTransition(.numericText())

                Spacer()

                // Second-rounded ETA. `.id()` ties re-render to the rounded value so the
                // text doesn't jitter on every sub-second tick.
                if let remaining = item.estimatedTimeRemaining, remaining > 1 {
                    let roundedRemaining = Int(remaining.rounded())
                    Text("~\(Self.formatTime(TimeInterval(roundedRemaining))) remaining")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .id(roundedRemaining)
                }
            }
        }
    }

    static func formatTime(_ interval: TimeInterval) -> String {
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
                // Bytes processed — monospacedDigit prevents the label width from
                // oscillating as digits change width during long runs.
                Text("\(formatBytes(batch.processedBytes)) / \(formatBytes(batch.totalBytes))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())

                Spacer()

                if let remaining = batch.estimatedTimeRemaining, remaining > 0 {
                    let roundedRemaining = Int(remaining.rounded())
                    Text("~\(formatTime(TimeInterval(roundedRemaining)))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .id(roundedRemaining)  // Only rebuild when the rounded value changes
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

// MARK: - Live Activity Feed

/// Scrolling feed of per-file results during (and briefly after) a task run. Gives the
/// user an at-a-glance view of what's succeeding and, critically, WHY things are failing
/// — a scrollable list of the most recent results with status icon + filename +
/// savings/error tail. Auto-scrolls to the newest entry as results arrive.
struct LiveActivityFeed: View {
    /// Results in the order they were produced (oldest → newest). We reverse inside the
    /// view so the newest result is at the top without mutating the upstream list.
    let results: [OptimizationResult]
    /// Cap on the number of rows displayed. Keeps the feed readable on long runs.
    var maxVisible: Int = 20

    @State private var expanded = true

    private var visibleResults: [OptimizationResult] {
        // Newest first, capped.
        Array(results.suffix(maxVisible).reversed())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text("Activity")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(results.count) item\(results.count == 1 ? "" : "s")")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(visibleResults) { result in
                            ActivityRow(result: result)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: 180)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}

private struct ActivityRow: View {
    let result: OptimizationResult

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: result.success ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(result.success ? .green : .red)
                .font(.caption)
                .frame(width: 14, alignment: .center)

            VStack(alignment: .leading, spacing: 1) {
                Text(result.fileName)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(trailingDescription)
                    .font(.caption2)
                    .foregroundStyle(result.success ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.red))
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
    }

    private var trailingDescription: String {
        if !result.success {
            return result.errorMessage ?? "Failed"
        }
        // Successful results may also carry a message (skip reasons like "Already HEIF"
        // or "Unrecognized format"). Prefer that over a generic size-based line.
        if let message = result.errorMessage, !message.isEmpty {
            return message
        }
        if result.bytesSaved > 0 {
            let saved = ByteCountFormatter.string(fromByteCount: result.bytesSaved, countStyle: .file)
            return "\(saved) saved (\(Int(result.savingsPercentage))%)"
        }
        return "No savings — kept original"
    }
}
