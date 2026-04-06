import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// Main settings view with collapsible sections
struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext

    @State private var showingBackupPicker = false
    @State private var backupStatistics: BackupStatistics?
    @State private var optimizationStatistics: OptimizationStatistics?

    // Collapsible section states - all collapsed by default
    @State private var isTimeWindowExpanded = false
    @State private var isFileSizeExpanded = false
    @State private var isFilteringExpanded = false
    @State private var isImageCompressionExpanded = false
    @State private var isVideoCompressionExpanded = false
    @State private var isPDFCompressionExpanded = false
    @State private var isBackupExpanded = false
    @State private var isBackgroundExpanded = false
    @State private var isStatisticsExpanded = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    // Time Window Section
                    CollapsibleSection(
                        title: "Time Window",
                        icon: "calendar",
                        isExpanded: $isTimeWindowExpanded,
                        summary: appState.settings.timeWindow.rawValue
                    ) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Only media older than this will be considered for optimization.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            Picker("Optimize media older than", selection: Binding(
                                get: { appState.settings.timeWindow },
                                set: { appState.settings.timeWindow = $0; saveSettings() }
                            )) {
                                ForEach(TimeWindow.allCases) { window in
                                    Text(window.rawValue).tag(window)
                                }
                            }
                            .pickerStyle(.menu)
                        }
                    }

                    // File Size Thresholds Section
                    CollapsibleSection(
                        title: "File Size Thresholds",
                        icon: "doc.badge.gearshape",
                        isExpanded: $isFileSizeExpanded,
                        summary: "Images: \(formatSize(appState.settings.minImageSizeBytes)), Videos: \(formatSize(appState.settings.minVideoSizeBytes))"
                    ) {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("Only files larger than these sizes will be optimized.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            VStack(alignment: .leading, spacing: 8) {
                                Text("Minimum Image Size")
                                    .font(.subheadline.weight(.medium))

                                FileSizePicker(value: Binding(
                                    get: { appState.settings.minImageSizeBytes },
                                    set: { appState.settings.minImageSizeBytes = $0; saveSettings() }
                                ))
                            }

                            VStack(alignment: .leading, spacing: 8) {
                                Text("Minimum Video Size")
                                    .font(.subheadline.weight(.medium))

                                FileSizePicker(value: Binding(
                                    get: { appState.settings.minVideoSizeBytes },
                                    set: { appState.settings.minVideoSizeBytes = $0; saveSettings() }
                                ))
                            }
                        }
                    }

                    // Filtering Section
                    CollapsibleSection(
                        title: "Filtering",
                        icon: "line.3.horizontal.decrease.circle",
                        isExpanded: $isFilteringExpanded,
                        summary: filteringSummary
                    ) {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("Favorited items and items in albums will be shown for manual review instead of automatic optimization.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            Toggle("Exclude Favorites", isOn: Binding(
                                get: { appState.settings.excludeFavorites },
                                set: { appState.settings.excludeFavorites = $0; saveSettings() }
                            ))

                            Toggle("Exclude Album Members", isOn: Binding(
                                get: { appState.settings.excludeAlbumMembers },
                                set: { appState.settings.excludeAlbumMembers = $0; saveSettings() }
                            ))
                        }
                    }

                    // Image Compression Section
                    CollapsibleSection(
                        title: "Image Compression",
                        icon: "photo",
                        isExpanded: $isImageCompressionExpanded,
                        summary: "Quality: \(Int(appState.settings.imageQuality * 100))%"
                    ) {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("Configure how images are compressed. Higher quality means larger file sizes.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            VStack(alignment: .leading, spacing: 8) {
                                Text("RAW Output Format")
                                    .font(.subheadline.weight(.medium))

                                Picker("RAW Output Format", selection: Binding(
                                    get: { appState.settings.rawOutputFormat },
                                    set: { appState.settings.rawOutputFormat = $0; saveSettings() }
                                )) {
                                    ForEach(OutputFormat.allCases) { format in
                                        Text(format.rawValue).tag(format)
                                    }
                                }
                                .pickerStyle(.segmented)
                            }

                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("Image Quality")
                                        .font(.subheadline.weight(.medium))
                                    Spacer()
                                    Text("\(Int(appState.settings.imageQuality * 100))%")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }

                                Slider(
                                    value: Binding(
                                        get: { appState.settings.imageQuality },
                                        set: { appState.settings.imageQuality = $0; saveSettings() }
                                    ),
                                    in: 0.5...1.0,
                                    step: 0.05
                                )

                                HStack {
                                    Text("Smaller")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text("Higher Quality")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }

                    // Video Compression Section
                    CollapsibleSection(
                        title: "Video Compression",
                        icon: "video",
                        isExpanded: $isVideoCompressionExpanded,
                        summary: "Max: \(appState.settings.maxVideoResolution.rawValue), HDR: \(appState.settings.preserveVideoHDR ? "On" : "Off")"
                    ) {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("Configure how videos are transcoded. Videos will be converted to HEVC for better compression.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            VStack(alignment: .leading, spacing: 8) {
                                Text("Maximum Resolution")
                                    .font(.subheadline.weight(.medium))

                                Picker("Maximum Resolution", selection: Binding(
                                    get: { appState.settings.maxVideoResolution },
                                    set: { appState.settings.maxVideoResolution = $0; saveSettings() }
                                )) {
                                    ForEach(VideoResolution.allCases) { resolution in
                                        Text(resolution.rawValue).tag(resolution)
                                    }
                                }
                                .pickerStyle(.segmented)
                            }

                            Toggle("Auto Quality", isOn: Binding(
                                get: { appState.settings.autoVideoQuality },
                                set: { appState.settings.autoVideoQuality = $0; saveSettings() }
                            ))

                            if !appState.settings.autoVideoQuality {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Text("Video Quality")
                                            .font(.subheadline.weight(.medium))
                                        Spacer()
                                        Text("\(Int(appState.settings.videoQuality * 100))%")
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                    }

                                    Slider(
                                        value: Binding(
                                            get: { appState.settings.videoQuality },
                                            set: { appState.settings.videoQuality = $0; saveSettings() }
                                        ),
                                        in: 0.3...1.0,
                                        step: 0.05
                                    )

                                    HStack {
                                        Text("Smaller")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Text("Higher Quality")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }

                            Toggle("Preserve HDR", isOn: Binding(
                                get: { appState.settings.preserveVideoHDR },
                                set: { appState.settings.preserveVideoHDR = $0; saveSettings() }
                            ))
                        }
                    }

                    // PDF Compression Section
                    CollapsibleSection(
                        title: "PDF Compression",
                        icon: "doc.richtext",
                        isExpanded: $isPDFCompressionExpanded,
                        summary: "Image Quality: \(Int(appState.settings.pdfImageQuality * 100))%"
                    ) {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("Quality of images embedded in PDF files. Text remains sharp regardless of this setting.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("Image Quality")
                                        .font(.subheadline.weight(.medium))
                                    Spacer()
                                    Text("\(Int(appState.settings.pdfImageQuality * 100))%")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }

                                Slider(
                                    value: Binding(
                                        get: { appState.settings.pdfImageQuality },
                                        set: { appState.settings.pdfImageQuality = $0; saveSettings() }
                                    ),
                                    in: 0.5...1.0,
                                    step: 0.05
                                )

                                HStack {
                                    Text("Smaller")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text("Higher Quality")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }

                    // Backup Section
                    CollapsibleSection(
                        title: "Backup",
                        icon: "externaldrive",
                        isExpanded: $isBackupExpanded,
                        summary: appState.settings.createBackup ? "Enabled" : "Disabled"
                    ) {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("Original files will be saved to the backup folder in YYYY/MM/DD structure before optimization.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            Toggle("Create Backup Before Optimization", isOn: Binding(
                                get: { appState.settings.createBackup },
                                set: { appState.settings.createBackup = $0; saveSettings() }
                            ))

                            if appState.settings.createBackup {
                                VStack(alignment: .leading, spacing: 12) {
                                    Button {
                                        selectBackupFolder()
                                    } label: {
                                        HStack {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text("Backup Location")
                                                    .font(.subheadline.weight(.medium))
                                                if let url = appState.backupFolderURL {
                                                    Text(url.lastPathComponent)
                                                        .font(.caption)
                                                        .foregroundStyle(.secondary)
                                                } else {
                                                    Text("Not Set")
                                                        .font(.caption)
                                                        .foregroundStyle(.orange)
                                                }
                                            }
                                            Spacer()
                                            Image(systemName: "folder.badge.gearshape")
                                                .foregroundStyle(.secondary)
                                        }
                                        .padding()
                                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                                    }
                                    .buttonStyle(.plain)

                                    if let stats = backupStatistics {
                                        HStack {
                                            Label("\(stats.fileCount) files", systemImage: "doc.on.doc")
                                            Spacer()
                                            Text(stats.formattedSize)
                                                .foregroundStyle(.secondary)
                                        }
                                        .font(.caption)
                                        .padding(.horizontal, 4)

                                        Button("Clear All Backups", role: .destructive) {
                                            clearBackups()
                                        }
                                        .font(.subheadline)
                                    }
                                }
                            }
                        }
                    }

                    // Cloud Sync Section
                    CollapsibleSection(
                        title: "Cloud Sync",
                        icon: "icloud",
                        isExpanded: .constant(false),
                        summary: appState.settings.enableCloudStatsSync ? "Enabled" : "Disabled"
                    ) {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("When enabled, aggregate optimization statistics (item counts and space saved) are synced across your devices via iCloud.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            Toggle("Sync Statistics to iCloud", isOn: Binding(
                                get: { appState.settings.enableCloudStatsSync },
                                set: { appState.settings.enableCloudStatsSync = $0; saveSettings() }
                            ))

                            Text("No personal file data is synced -- only aggregate counts and byte totals.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    // Background Processing Section
                    CollapsibleSection(
                        title: "Background Processing",
                        icon: "clock.arrow.circlepath",
                        isExpanded: $isBackgroundExpanded,
                        summary: appState.settings.enableBackgroundOptimization ? "Enabled" : "Disabled"
                    ) {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("When enabled, Sami will automatically optimize media in the background when conditions are met.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            Toggle("Enable Background Optimization", isOn: Binding(
                                get: { appState.settings.enableBackgroundOptimization },
                                set: { appState.settings.enableBackgroundOptimization = $0; saveSettings() }
                            ))

                            if appState.settings.enableBackgroundOptimization {
                                Toggle("Require External Power", isOn: Binding(
                                    get: { appState.settings.requireExternalPower },
                                    set: { appState.settings.requireExternalPower = $0; saveSettings() }
                                ))

                                Text("Recommended to prevent battery drain during heavy processing.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    // Statistics Section
                    if let stats = optimizationStatistics {
                        CollapsibleSection(
                            title: "Statistics",
                            icon: "chart.bar",
                            isExpanded: $isStatisticsExpanded,
                            summary: "\(stats.totalOptimized) items optimized"
                        ) {
                            VStack(alignment: .leading, spacing: 12) {
                                StatRow(label: "Total Optimized", value: "\(stats.totalOptimized) items")
                                StatRow(label: "Total Savings", value: stats.formattedSavings, valueColor: .green)

                                if stats.totalOriginalSize > 0 {
                                    StatRow(label: "Compression Ratio", value: "\(Int(stats.savingsPercentage))%")
                                }

                                Divider()
                                    .padding(.vertical, 4)

                                Button(role: .destructive) {
                                    clearOptimizationHistory()
                                } label: {
                                    Label("Clear Optimization History", systemImage: "trash")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                                .tint(.red)

                                Text("Clearing history will allow tasks to re-optimize previously processed files.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    // About Section
                    CollapsibleSection(
                        title: "About",
                        icon: "info.circle",
                        isExpanded: .constant(false),
                        summary: "Version 1.0.0"
                    ) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("Version")
                                Spacer()
                                Text("1.0.0")
                                    .foregroundStyle(.secondary)
                            }

                            Link(destination: URL(string: "https://github.com")!) {
                                HStack {
                                    Text("Documentation")
                                    Spacer()
                                    Image(systemName: "arrow.up.right.square")
                                        .font(.caption)
                                }
                            }
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("Settings")
            .fileImporter(
                isPresented: $showingBackupPicker,
                allowedContentTypes: [.folder],
                allowsMultipleSelection: false
            ) { result in
                handleBackupFolderSelection(result)
            }
            .onAppear {
                loadBackupFolder()
                loadStatistics()
            }
        }
    }

    // MARK: - Computed Properties

    private var filteringSummary: String {
        var parts: [String] = []
        if appState.settings.excludeFavorites {
            parts.append("Favorites excluded")
        }
        if appState.settings.excludeAlbumMembers {
            parts.append("Albums excluded")
        }
        return parts.isEmpty ? "No exclusions" : parts.joined(separator: ", ")
    }

    // MARK: - Helper Methods

    private func formatSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    // MARK: - Actions

    private func saveSettings() {
        appState.settings.save()
    }

    private func clearOptimizationHistory() {
        Task {
            do {
                let store = OptimizedAssetStore(modelContainer: modelContext.container)
                try await store.clearAllRecords()
                // Reload statistics to reflect the cleared history
                loadStatistics()
            } catch {
                #if DEBUG
                print("❌ Failed to clear optimization history: \(error)")
                #endif
            }
        }
    }

    private func selectBackupFolder() {
        // DIAGNOSTIC: Print before anything else
        #if DEBUG
        NSLog("🔥🔥🔥 BACKUP FOLDER BUTTON CLICKED 🔥🔥🔥")
        print("🔥🔥🔥 BACKUP FOLDER BUTTON CLICKED 🔥🔥🔥")
        #endif

        #if os(macOS)
        #if DEBUG
        NSLog("🎯 SettingsView: Platform = macOS")
        print("🎯 SettingsView: Platform = macOS")
        #endif
        #elseif os(iOS)
        #if DEBUG
        NSLog("🎯 SettingsView: Platform = iOS")
        print("🎯 SettingsView: Platform = iOS")
        #endif
        #else
        #if DEBUG
        NSLog("🎯 SettingsView: Platform = UNKNOWN")
        print("🎯 SettingsView: Platform = UNKNOWN")
        #endif
        #endif

        #if os(macOS)
        Task {
            do {
                #if DEBUG
                NSLog("📁 Creating BackupService...")
                #endif
                let service = BackupService()
                #if DEBUG
                NSLog("📁 Calling service.selectBackupFolder()...")
                #endif
                let url = try await service.selectBackupFolder()
                #if DEBUG
                NSLog("✅ Folder selected: %@", url.path)
                #endif
                await MainActor.run {
                    appState.backupFolderURL = url
                }
                await loadBackupStatistics()
            } catch BackupServiceError.selectionCancelled {
                #if DEBUG
                NSLog("⚠️ User cancelled folder selection")
                #endif
                // User cancelled, do nothing
            } catch {
                #if DEBUG
                NSLog("❌ Error selecting folder: %@", error.localizedDescription)
                #endif
                await MainActor.run {
                    appState.showError(error.localizedDescription)
                }
            }
        }
        #else
        #if DEBUG
        NSLog("📱 Showing iOS backup picker")
        #endif
        showingBackupPicker = true
        #endif
    }

    private func handleBackupFolderSelection(_ result: Result<[URL], Error>) {
        #if DEBUG
        NSLog("📱 SettingsView: Document picker result received")
        #endif
        switch result {
        case .success(let urls):
            guard let url = urls.first else {
                #if DEBUG
                NSLog("❌ No URL selected")
                #endif
                return
            }

            #if DEBUG
            NSLog("✅ User selected folder: %@", url.path)
            #endif

            Task {
                do {
                    #if DEBUG
                    NSLog("💾 Saving bookmark for iOS...")
                    #endif
                    try await MainActor.run {
                        try FolderService.saveBookmark(for: url, key: BookmarkKeys.backupFolder)
                    }

                    #if DEBUG
                    NSLog("✅ Bookmark saved successfully")
                    #endif
                    await MainActor.run {
                        appState.backupFolderURL = url
                    }
                    await loadBackupStatistics()
                } catch {
                    #if DEBUG
                    NSLog("❌ Failed to save bookmark: %@", error.localizedDescription)
                    #endif
                    await MainActor.run {
                        appState.showError(error.localizedDescription)
                    }
                }
            }

        case .failure(let error):
            #if DEBUG
            NSLog("❌ Document picker error: %@", error.localizedDescription)
            #endif
        }
    }

    private func loadBackupFolder() {
        Task {
            let service = BackupService()
            if let url = await service.getBackupFolder() {
                await MainActor.run {
                    appState.backupFolderURL = url
                }
                await loadBackupStatistics()
            }
        }
    }

    private func loadBackupStatistics() async {
        do {
            let service = BackupService()
            if let stats = try await service.getBackupStatistics() {
                await MainActor.run {
                    backupStatistics = stats
                }
            }
        } catch {
            // Ignore errors
        }
    }

    private func loadStatistics() {
        Task {
            // Trigger iCloud sync to get latest stats from other devices
            _ = await MainActor.run {
                NSUbiquitousKeyValueStore.default.synchronize()
            }

            let store = OptimizedAssetStore(modelContainer: modelContext.container)
            do {
                let stats = try await store.getStatistics()
                await MainActor.run {
                    optimizationStatistics = stats
                }
            } catch {
                // Ignore errors
            }
        }
    }

    private func clearBackups() {
        Task {
            do {
                let service = BackupService()
                try await service.clearAllBackups()
                await loadBackupStatistics()
            } catch {
                await MainActor.run {
                    appState.showError(error.localizedDescription)
                }
            }
        }
    }
}

// MARK: - Collapsible Section Component

struct CollapsibleSection<Content: View>: View {
    let title: String
    let icon: String
    @Binding var isExpanded: Bool
    let summary: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            // Header
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: icon)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 24)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.headline)
                            .foregroundStyle(.primary)

                        if !isExpanded {
                            Text(summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Spacer()

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .padding()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Content
            if isExpanded {
                Divider()
                    .padding(.horizontal)

                content
                    .padding()
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - File Size Picker

struct FileSizePicker: View {
    @Binding var value: Int64

    private let options: [(String, Int64)] = [
        ("1 MB", 1 * 1024 * 1024),
        ("2 MB", 2 * 1024 * 1024),
        ("5 MB", 5 * 1024 * 1024),
        ("10 MB", 10 * 1024 * 1024),
        ("20 MB", 20 * 1024 * 1024),
        ("50 MB", 50 * 1024 * 1024),
        ("100 MB", 100 * 1024 * 1024)
    ]

    var body: some View {
        Picker("Size", selection: $value) {
            ForEach(options, id: \.1) { option in
                Text(option.0).tag(option.1)
            }
        }
        .pickerStyle(.segmented)
    }
}

// MARK: - Stat Row

struct StatRow: View {
    let label: String
    let value: String
    var valueColor: Color = .primary

    var body: some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .fontWeight(.medium)
                .foregroundStyle(valueColor)
        }
    }
}

// MARK: - Preview

#Preview {
    SettingsView()
        .environment(AppState())
}
