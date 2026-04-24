import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// Main settings view with collapsible sections
struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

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
    @State private var isMenuBarExpanded = false
    @State private var isRunConditionsExpanded = false
    @State private var isResourcesExpanded = false
    @State private var isStatisticsExpanded = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    // Header: the task-level knobs (time window, file size thresholds,
                    // filtering, image/video/PDF compression) live in the Task Editor
                    // now — each task owns its own copy. Only truly app-wide settings
                    // remain here: backup location, background behavior, menu bar
                    // presence, and statistics.
                    VStack(alignment: .leading, spacing: 6) {
                        Text("App Settings")
                            .font(.title2.weight(.semibold))
                        Text("Per-task options like time window, file sizes, and compression quality are configured when you create or edit a task.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    // Previously: Time Window, File Size Thresholds, Filtering, Image
                    // Compression, Video Compression, and PDF Compression lived here.
                    // All removed — they're task-definition state now. Keep the backup
                    // configuration below as the first real section.
                    /* REMOVED_TASK_LEVEL_SECTIONS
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

                    */ // END_REMOVED_TASK_LEVEL_SECTIONS

                    // Backup section was removed from global settings — backup is now
                    // configured per-task in the Task Editor (each task picks its own
                    // destination folder and bookmark). Nothing to configure globally.


                    // Cloud sync used to be its own collapsible section with one toggle
                    // and explanatory text. Inlined into the Statistics section below
                    // since it's the only data it affects.

                    // Run Conditions Section — gates that pause any running task
                    // when the environment isn't suitable.
                    CollapsibleSection(
                        title: "Run Conditions",
                        icon: "bolt.slash",
                        isExpanded: $isRunConditionsExpanded,
                        summary: runConditionsSummary
                    ) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Pause running tasks automatically when the environment isn't suitable. Applies to every task; each gate can be toggled independently.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            Toggle("Pause in Low Power Mode", isOn: Binding(
                                get: { appState.settings.skipOnLowPowerMode },
                                set: { appState.settings.skipOnLowPowerMode = $0; saveSettings() }
                            ))

                            Toggle("Require external power", isOn: Binding(
                                get: { appState.settings.requireExternalPowerToRun },
                                set: { appState.settings.requireExternalPowerToRun = $0; saveSettings() }
                            ))

                            Divider()

                            Text("Network gates apply to folder tasks on network or cloud volumes — Photos Library tasks ignore these since Apple already manages iCloud Photos under Low Data Mode.")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true)

                            Toggle("Pause on metered networks (cellular, hotspot)", isOn: Binding(
                                get: { appState.settings.skipOnExpensiveNetwork },
                                set: { appState.settings.skipOnExpensiveNetwork = $0; saveSettings() }
                            ))

                            Toggle("Pause in Low Data Mode", isOn: Binding(
                                get: { appState.settings.skipOnConstrainedNetwork },
                                set: { appState.settings.skipOnConstrainedNetwork = $0; saveSettings() }
                            ))
                        }
                    }

                    // Resource Usage Section — how much of the machine Sami is
                    // allowed to consume during a run.
                    CollapsibleSection(
                        title: "Resource Usage",
                        icon: "speedometer",
                        isExpanded: $isResourcesExpanded,
                        summary: resourceUsageSummary
                    ) {
                        VStack(alignment: .leading, spacing: 12) {
                            Picker("CPU usage", selection: Binding(
                                get: { appState.settings.resourceUsageLevel },
                                set: { appState.settings.resourceUsageLevel = $0; saveSettings() }
                            )) {
                                ForEach(ResourceUsageLevel.allCases) { level in
                                    Text(level.displayName).tag(level)
                                }
                            }
                            .pickerStyle(.segmented)

                            Text(appState.settings.resourceUsageLevel.description)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            Divider()

                            HStack {
                                Label("Concurrent files cap", systemImage: "square.stack.3d.up")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                Stepper(
                                    value: Binding(
                                        get: { appState.settings.maxConcurrencyCap },
                                        set: { appState.settings.maxConcurrencyCap = $0; saveSettings() }
                                    ),
                                    in: 0...16
                                ) {
                                    Text(appState.settings.maxConcurrencyCap == 0 ? "Auto" : "\(appState.settings.maxConcurrencyCap)")
                                        .font(.subheadline.monospacedDigit())
                                        .frame(minWidth: 40, alignment: .trailing)
                                }
                            }

                            Text("Hard ceiling on how many files Sami processes in parallel across all tasks. Auto lets each volume pick its own limit (internal SSDs get more, network less).")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true)

                            #if os(macOS)
                            Text("Memory isn't capped on macOS — the system manages it via swap. iOS uses a dynamic cap at 50% of physical RAM for in-memory image paths.")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                            #endif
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

                            // The "Require External Power" toggle used to live here too
                            // but it duplicated the Run Conditions gate. It now has a
                            // single home in Run Conditions so the user can't configure
                            // two conflicting values.
                            Text("Power and network gates live in Run Conditions — configure them there and they apply to both manual runs and background runs.")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    // App Presence Section — macOS only. Watched folders and scheduled
                    // automations need the app to stay alive between window closes,
                    // which requires opting in to background presence. All three
                    // visibility toggles (menu bar, Dock, keep-alive) are independent
                    // so the user can opt into fully invisible execution if they want.
                    #if os(macOS)
                    CollapsibleSection(
                        title: "Menu Bar & Background",
                        icon: "menubar.rectangle",
                        isExpanded: $isMenuBarExpanded,
                        summary: presenceSummary
                    ) {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("Watched folders and scheduled automations only run while Sami is running. Enable background presence so they keep firing after you close the window.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            Toggle("Keep running when window is closed", isOn: Binding(
                                get: { appState.settings.keepRunningInBackground },
                                set: {
                                    appState.settings.keepRunningInBackground = $0
                                    saveSettings()
                                    appState.applyActivationPolicy()
                                }
                            ))

                            Toggle("Show in menu bar", isOn: Binding(
                                get: { appState.settings.showMenuBarExtra },
                                set: { appState.settings.showMenuBarExtra = $0; saveSettings() }
                            ))

                            Text("Changing the menu bar visibility takes effect next launch.")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)

                            Toggle("Hide Dock icon", isOn: Binding(
                                get: { appState.settings.hideDockIconWhenBackgrounded },
                                set: {
                                    appState.settings.hideDockIconWhenBackgrounded = $0
                                    saveSettings()
                                    appState.applyActivationPolicy()
                                }
                            ))

                            // When the user hides both Dock and menu bar while allowing
                            // background execution, the app is effectively invisible.
                            // Surface the implication so they know how to come back.
                            if appState.settings.keepRunningInBackground
                                && !appState.settings.showMenuBarExtra
                                && appState.settings.hideDockIconWhenBackgrounded {
                                Label {
                                    Text("Sami will run invisibly. To open the window again, launch the app from Finder, Launchpad, or Spotlight — it will reactivate the existing process.")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                } icon: {
                                    Image(systemName: "eye.slash")
                                        .foregroundStyle(.orange)
                                }
                                .padding(8)
                                .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                    #endif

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

                                Divider()
                                    .padding(.vertical, 4)

                                // Cloud sync toggle — previously a standalone section,
                                // folded in here since the only thing it touches is
                                // these statistics (aggregate counts / byte totals,
                                // synced cross-device via iCloud Key-Value storage).
                                Toggle("Sync to iCloud across devices", isOn: Binding(
                                    get: { appState.settings.enableCloudStatsSync },
                                    set: { appState.settings.enableCloudStatsSync = $0; saveSettings() }
                                ))
                                Text("Only aggregate counts and byte totals sync — never file data.")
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
            .toolbar {
                // Close button for sheet presentation. The standalone macOS `Settings {}`
                // scene uses the OS-provided title bar, so the environment's dismiss
                // is a no-op there and this button has no effect — which is fine;
                // it just makes the sheet path (toolbar menu / ⌘, from the main
                // window) dismissable instead of stuck.
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
            .onAppear {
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

    /// One-line summary of the active run-condition gates.
    private var runConditionsSummary: String {
        var gates: [String] = []
        if appState.settings.skipOnLowPowerMode { gates.append("LPM") }
        if appState.settings.requireExternalPowerToRun { gates.append("power") }
        if appState.settings.skipOnExpensiveNetwork { gates.append("metered") }
        if appState.settings.skipOnConstrainedNetwork { gates.append("low data") }
        return gates.isEmpty ? "No gates" : gates.joined(separator: ", ")
    }

    /// One-line summary of the resource-usage configuration.
    private var resourceUsageSummary: String {
        let level = appState.settings.resourceUsageLevel.displayName
        let cap = appState.settings.maxConcurrencyCap
        return cap == 0 ? "\(level), auto concurrency" : "\(level), max \(cap) in parallel"
    }

    /// One-line summary of the presence configuration for the collapsible section.
    /// Covers the full matrix of keep-alive × menu bar × Dock visibility so the user
    /// doesn't need to expand the section to see their setup.
    private var presenceSummary: String {
        #if os(macOS)
        guard appState.settings.keepRunningInBackground else { return "Quits with window" }
        let menuBar = appState.settings.showMenuBarExtra
        let dockHidden = appState.settings.hideDockIconWhenBackgrounded
        switch (menuBar, dockHidden) {
        case (true, true): return "Menu bar only"
        case (true, false): return "Menu bar + Dock"
        case (false, true): return "Invisible"
        case (false, false): return "Dock only"
        }
        #else
        return ""
        #endif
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

    // Everything below was the legacy global-backup machinery — folder picker,
    // document picker handler, load/save helpers, statistics loader, clear backups.
    // All removed because backup is configured per-task in the Task Editor now.
    // If any of this is ever needed again, restore from git history (pre-rewrite).
    #if false
    private func selectBackupFolder() {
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

    private func clearBackups() {
        // Legacy — see top of `#if false` block.
    }
    #endif // Legacy backup helpers

    /// Load aggregate optimization statistics from SwiftData for the Statistics
    /// section. Kept outside the legacy block because stats are still shown.
    private func loadStatistics() {
        Task {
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
