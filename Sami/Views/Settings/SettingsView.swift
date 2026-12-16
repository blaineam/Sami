import SwiftUI
import MillerKit
import SwiftData
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

/// Main settings view with collapsible sections
struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var optimizationStatistics: OptimizationStatistics?

    // Collapsible section states - all collapsed by default
    @State private var isTimeWindowExpanded = false
    @State private var isFileSizeExpanded = false
    @State private var isFilteringExpanded = false
    @State private var isImageCompressionExpanded = false
    @State private var isVideoCompressionExpanded = false
    @State private var isPDFCompressionExpanded = false
    @State private var isBackgroundExpanded = false
    @State private var isMenuBarExpanded = false
    @State private var isDeleteHelperExpanded = false
    @State private var deleteHelperStatus: DeleteConfirmation.HelperStatus = .notInstalled
    @AppStorage(DeleteConfirmation.defaultsKey) private var autoConfirmDeletions = false
    @State private var isSharedFolderExpanded = false
    @State private var isTaggingExpanded = false
    @State private var apiKeyDraft = ""
    @State private var apiKeyStored = LatheMetadata.hasAPIKey
    @State private var isRunConditionsExpanded = false
    @State private var isResourcesExpanded = false
    @State private var isStatisticsExpanded = false
    // About was wired to `.constant(false)` — a binding that swallows every
    // toggle, so the row rendered a chevron and then refused to open. Real
    // state, so it actually expands. (Feedback & Support and Enjoying Sami?
    // had the same defect; they're SupportDisclosure rows now and need no
    // expansion state at all.)
    @State private var isAboutExpanded = false
    @State private var isSuiteExpanded = false
    @ObservedObject private var suite = SamiSuite.shared

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    // Header: the task-level knobs (time window, file size thresholds,
                    // filtering, image/video/PDF compression, backup folder) live in
                    // the Task Editor now — each task owns its own copy. Only truly
                    // app-wide settings remain here: background behavior, menu bar
                    // presence, run conditions, and statistics.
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
                    // All removed — they're task-definition state now.
                    /* REMOVED_TASK_LEVEL_SECTIONS
                    CollapsibleSection(
                        title: "Time Window",
                        icon: "calendar",
                        isExpanded: $isTimeWindowExpanded,
                        summary: appState.settings.timeWindow.localizedName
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
                                    Text(window.localizedName).tag(window)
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
                        summary: String(localized: "Images: \(formatSize(appState.settings.minImageSizeBytes)), Videos: \(formatSize(appState.settings.minVideoSizeBytes))")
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
                        summary: appState.settings.visuallyLosslessImages
                            ? String(localized: "Visually Lossless")
                            : String(localized: "Quality: \(Int(appState.settings.imageQuality * 100))%")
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

                            VisuallyLosslessToggle(
                                isOn: Binding(
                                    get: { appState.settings.visuallyLosslessImages },
                                    set: { appState.settings.visuallyLosslessImages = $0; saveSettings() }
                                ),
                                kind: .images
                            )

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
                            .disabled(appState.settings.visuallyLosslessImages)
                            .opacity(appState.settings.visuallyLosslessImages ? 0.4 : 1)
                        }
                    }

                    // Video Compression Section
                    CollapsibleSection(
                        title: "Video Compression",
                        icon: "video",
                        isExpanded: $isVideoCompressionExpanded,
                        summary: String(localized: "Max: \(appState.settings.maxVideoResolution.rawValue), HDR: \(appState.settings.preserveVideoHDR ? String(localized: "On") : String(localized: "Off"))"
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

                            VisuallyLosslessToggle(
                                isOn: Binding(
                                    get: { appState.settings.visuallyLosslessVideo },
                                    set: { appState.settings.visuallyLosslessVideo = $0; saveSettings() }
                                ),
                                kind: .video
                            )

                            if !appState.settings.visuallyLosslessVideo {
                                Toggle("Auto Quality", isOn: Binding(
                                    get: { appState.settings.autoVideoQuality },
                                    set: { appState.settings.autoVideoQuality = $0; saveSettings() }
                                ))
                            }

                            if !appState.settings.visuallyLosslessVideo && !appState.settings.autoVideoQuality {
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
                        summary: String(localized: "Image Quality: \(Int(appState.settings.pdfImageQuality * 100))%")
                    ) {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("Quality of images embedded in PDF files. Text remains sharp regardless of this setting.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            VisuallyLosslessToggle(
                                isOn: Binding(
                                    get: { appState.settings.visuallyLosslessImages },
                                    set: { appState.settings.visuallyLosslessImages = $0; saveSettings() }
                                ),
                                kind: .images
                            )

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
                            .accessibilityIdentifier("settings.cpuUsage")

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
                                    Text(appState.settings.maxConcurrencyCap == 0 ? String(localized: "Auto") : "\(appState.settings.maxConcurrencyCap)")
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

                    // Background Processing Section — iPhone and iPad. A Mac
                    // runs scheduled tasks for as long as Sami is running; see
                    // Menu Bar & Background below.
                    #if os(iOS)
                    CollapsibleSection(
                        title: "Background Processing",
                        icon: "clock.arrow.circlepath",
                        isExpanded: $isBackgroundExpanded,
                        summary: appState.settings.enableBackgroundOptimization ? String(localized: "Enabled") : String(localized: "Disabled")
                    ) {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("Lets tasks with a schedule run while Sami is closed. Your device chooses the moment — usually overnight, while it charges. Photos are done in the background; videos and Live Photos wait until Sami is next open, because iOS stops video encoding in the background.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            Toggle("Run Scheduled Tasks in the Background", isOn: Binding(
                                get: { appState.settings.enableBackgroundOptimization },
                                set: {
                                    appState.settings.enableBackgroundOptimization = $0
                                    saveSettings()
                                    BackgroundRunner.schedule(
                                        tasks: appState.taskDefinitions, settings: appState.settings)
                                }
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

                    #endif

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

                    // Optional: the separate Sami Delete Helper (a direct download, like the
                    // other helper apps) answers the system's "Allow Sami to delete…" prompt.
                    // The switch is off by default and only works once the helper is running.
                    Group {
                        CollapsibleSection(
                            title: "Photos Deletion",
                            icon: "checkmark.shield",
                            isExpanded: $isDeleteHelperExpanded,
                            summary: deleteHelperSummary
                        ) {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("When you delete originals from the Deletion Queue, macOS asks you to allow it. The optional Sami Delete Helper confirms that prompt for you, and only for a deletion Sami has just asked for. Deleted items still go to Recently Deleted for 30 days.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)

                                if deleteHelperStatus == .notInstalled {
                                    if let url = URL(string: "https://wemiller.com/apps/sami/delete-helper.dmg") {
                                        Link(destination: url) {
                                            Label("Get Sami Delete Helper", systemImage: "arrow.down.circle")
                                        }
                                    }
                                    Text("Open the download, drag it to Applications and open it once. Then come back here to turn it on.")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                        .fixedSize(horizontal: false, vertical: true)
                                } else {
                                    Toggle("Confirm deletions automatically", isOn: $autoConfirmDeletions)
                                        .disabled(deleteHelperStatus != .ready)
                                }

                                if deleteHelperStatus == .needsAccessibility {
                                    Label {
                                        Text("Turn on Accessibility access for Sami Delete Helper in System Settings → Privacy & Security, then reopen this screen.")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    } icon: {
                                        Image(systemName: "exclamationmark.triangle")
                                            .foregroundStyle(.orange)
                                    }
                                }
                            }
                        }
                    }
                    .task { deleteHelperStatus = await DeleteConfirmation.helperStatus() }

                    // The standing arrangement with the Lathe downloader.
                    // macOS only: the downloader is a Mac app, and the whole
                    // point of the folder is that an unsandboxed process can
                    // write into a place Sami has permission to read.
                    CollapsibleSection(
                        title: "Downloads Folder",
                        icon: "arrow.down.circle",
                        isExpanded: $isSharedFolderExpanded,
                        summary: sharedFolderSummary
                    ) {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("Choose a folder here and the Lathe downloader will save what it fetches into it. Sami keeps permission to read that folder, so downloads are already available without being handed over one at a time.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            if let path = sharedFolder.displayPath {
                                HStack(spacing: 8) {
                                    Image(systemName: "folder.fill")
                                        .foregroundStyle(.tint)
                                    Text(path)
                                        .font(.callout.monospaced())
                                        .textSelection(.enabled)
                                        .lineLimit(2)
                                        .truncationMode(.middle)
                                    Spacer(minLength: 0)
                                }
                                .padding(8)
                                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                            }

                            if let problem = sharedFolder.problem {
                                Label {
                                    Text(problem)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                } icon: {
                                    Image(systemName: "exclamationmark.triangle")
                                        .foregroundStyle(.orange)
                                }
                                .padding(8)
                                .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                            }

                            HStack {
                                Button(sharedFolder.url == nil ? String(localized: "Choose Folder…") : String(localized: "Change Folder…")) {
                                    chooseSharedFolder()
                                }
                                if sharedFolder.url != nil {
                                    Button("Show in Finder") {
                                        if let url = sharedFolder.url {
                                            NSWorkspace.shared.activateFileViewerSelecting([url])
                                        }
                                    }
                                    Button("Stop Sharing", role: .destructive) {
                                        sharedFolder.clear()
                                    }
                                }
                                Spacer(minLength: 0)
                            }

                            Text("Sami never moves or deletes anything in this folder. Stop sharing and the downloader goes back to its own Downloads directory.")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    #endif

                    // Tagging — the key that makes the tag editor able to
                    // look anything up. Cross-platform: the editor is too.
                    CollapsibleSection(
                        title: "Tagging",
                        icon: "tag",
                        isExpanded: $isTaggingExpanded,
                        summary: apiKeyStored ? String(localized: "TMDb key saved") : String(localized: "No key")
                    ) {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("Edit Tags can look up titles, episode numbers and artwork from The Movie Database. That needs an API key, which is free and yours — Sami does not ship one.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            Text("A key shipped inside an app is one rate limit shared by everyone who installs it, and is extractable from the binary by anyone who looks. Yours is a limit nobody else is spending.")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true)

                            if apiKeyStored {
                                HStack(spacing: 8) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.green)
                                    Text("A key is saved in the keychain, on this device only.")
                                        .font(.callout)
                                    Spacer(minLength: 0)
                                }

                                Button("Remove Key", role: .destructive) {
                                    LatheMetadata.apiKey = nil
                                    apiKeyStored = false
                                    apiKeyDraft = ""
                                }
                            } else {
                                // SecureField, and it never round-trips out of
                                // the keychain into the UI — the stored key is
                                // reported as present, never displayed.
                                SecureField("TMDb API key", text: $apiKeyDraft)
                                    .textFieldStyle(.roundedBorder)

                                HStack {
                                    Button("Save Key") {
                                        let trimmed = apiKeyDraft.trimmingCharacters(
                                            in: .whitespacesAndNewlines)
                                        LatheMetadata.apiKey = trimmed
                                        apiKeyStored = LatheMetadata.hasAPIKey
                                        apiKeyDraft = ""
                                    }
                                    .disabled(apiKeyDraft.trimmingCharacters(
                                        in: .whitespacesAndNewlines).isEmpty)

                                    Link("Get a key", destination: URL(
                                        string: "https://www.themoviedb.org/settings/api")!)
                                        .font(.callout)
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                    }

                    // Statistics Section
                    if let stats = optimizationStatistics {
                        CollapsibleSection(
                            title: "Statistics",
                            icon: "chart.bar",
                            isExpanded: $isStatisticsExpanded,
                            summary: String(localized: "\(stats.totalOptimized) items optimized")
                        ) {
                            VStack(alignment: .leading, spacing: 12) {
                                StatRow(label: String(localized: "Total Optimized"), value: "\(stats.totalOptimized) items")
                                StatRow(label: String(localized: "Total Savings"), value: stats.formattedSavings, valueColor: .green)

                                if stats.totalOriginalSize > 0 {
                                    StatRow(label: String(localized: "Compression Ratio"), value: "\(Int(stats.savingsPercentage))%")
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

                    // Miller Suite: the optional unlock for Sami's power tools.
                    CollapsibleSection(
                        title: "Miller Suite",
                        icon: "lock.open",
                        isExpanded: $isSuiteExpanded,
                        summary: suite.isPro
                            ? String(localized: "You have Sami Pro")
                            : (suite.freeItemsLine ?? String(localized: "One subscription for every app, plus a one-time unlock for Sami"))
                    ) {
                        SamiSuiteSettingsContent()
                    }

                    // About Section
                    CollapsibleSection(
                        title: "About",
                        icon: "info.circle",
                        isExpanded: $isAboutExpanded,
                        summary: String(localized: "Version \(AppVersion.short())")
                    ) {
                        // MillerKit's About block: the version comes from the
                        // app bundle via AppVersion, so it can't rot the way
                        // the old hardcoded "1.0.0" did, and the privacy /
                        // website links are the suite's canonical ones rather
                        // than the placeholder https://github.com this used
                        // to point at.
                        VStack(alignment: .leading, spacing: 12) {
                            AboutRows(app: .sami)
                            // TMDB's API terms require their logo and this
                            // notice. The logo is theirs, unmodified, and has
                            // to stay less prominent than Sami's own mark.
                            VStack(alignment: .leading, spacing: 4) {
                                Image("TMDBLogo")
                                    .resizable()
                                    .scaledToFit()
                                    .frame(height: 12)
                                    .accessibilityLabel(Text(verbatim: "TMDB"))
                                Text("This application uses TMDB and the TMDB APIs but is not endorsed, certified, or otherwise approved by TMDB.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Link("themoviedb.org", destination: URL(string: "https://www.themoviedb.org")!)
                                    .font(.caption)
                            }
                            .accessibilityIdentifier("settings.tmdb-attribution")
                            // The open-source code inside the app. Required,
                            // not courtesy: LAME's licence in particular asks
                            // that users be told it can be replaced, and where
                            // its source is.
                            NavigationLink {
                                AcknowledgementsView()
                            } label: {
                                Label("Acknowledgements", systemImage: "doc.text")
                            }
                            .accessibilityIdentifier("settings.ack")
                        }
                    }

                    // Feedback & support. These are `SupportDisclosure` rows,
                    // not collapsible cards: the card wants an expansion
                    // binding, and when that binding was `.constant(false)`
                    // the row rendered a chevron and then refused to open —
                    // exactly the "renders dead" failure MillerKit 1.1.0's
                    // SupportDisclosure exists to make impossible. It owns its
                    // own sheet, so a tap always lands somewhere regardless of
                    // what the host container is. Wrapped in the same material
                    // card so it still reads as part of this screen.
                    SupportDisclosure(app: .sami, surface: .feedback)
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))

                    SupportDisclosure(app: .sami, surface: .rating)
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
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
        return parts.isEmpty ? String(localized: "No exclusions") : parts.joined(separator: ", ")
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
        if appState.settings.skipOnLowPowerMode { gates.append(String(localized: "LPM", comment: "Run Conditions summary: Low Power Mode pauses runs")) }
        if appState.settings.requireExternalPowerToRun { gates.append(String(localized: "power", comment: "Run Conditions summary: runs need external power")) }
        if appState.settings.skipOnExpensiveNetwork { gates.append(String(localized: "metered", comment: "Run Conditions summary: metered networks pause runs")) }
        if appState.settings.skipOnConstrainedNetwork { gates.append(String(localized: "low data", comment: "Run Conditions summary: Low Data Mode pauses runs")) }
        return gates.isEmpty ? String(localized: "No gates") : gates.joined(separator: ", ")
    }

    /// One-line summary of the resource-usage configuration.
    private var resourceUsageSummary: String {
        let level = appState.settings.resourceUsageLevel.displayName
        let cap = appState.settings.maxConcurrencyCap
        return cap == 0
            ? String(localized: "\(level), auto concurrency")
            : String(localized: "\(level), max \(cap) in parallel")
    }

    #if os(macOS)
    private var sharedFolder: SharedDownloadFolder { SharedDownloadFolder.shared }

    private var sharedFolderSummary: String {
        guard let url = sharedFolder.url else { return String(localized: "Not shared") }
        return url.lastPathComponent
    }

    /// Asks for the folder, then records it.
    ///
    /// The open panel is the only thing that can create the grant — a
    /// bookmark made from a URL the app conjured itself is worth nothing — so
    /// this path cannot be replaced by a text field or a default location.
    private func chooseSharedFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.title = String(localized: "Choose Downloads Folder")
        panel.message = String(localized: "Downloads from Lathe will be saved here, and Sami will be able to read them.")
        panel.prompt = String(localized: "Choose")

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try sharedFolder.choose(url)
        } catch {
            appState.showError("Couldn't share that folder: \(error.localizedDescription)")
        }
    }
    #endif

    /// One-line summary of the presence configuration for the collapsible section.
    /// Covers the full matrix of keep-alive × menu bar × Dock visibility so the user
    /// doesn't need to expand the section to see their setup.
    private var deleteHelperSummary: String {
        switch deleteHelperStatus {
        case .notInstalled: return String(localized: "Optional helper")
        case .needsAccessibility: return String(localized: "Needs Accessibility access")
        case .ready: return autoConfirmDeletions ? String(localized: "Confirmed automatically") : String(localized: "Confirm each time")
        }
    }

    private var presenceSummary: String {
        #if os(macOS)
        guard appState.settings.keepRunningInBackground else { return String(localized: "Quits with window") }
        let menuBar = appState.settings.showMenuBarExtra
        let dockHidden = appState.settings.hideDockIconWhenBackgrounded
        switch (menuBar, dockHidden) {
        case (true, true): return String(localized: "Menu bar only")
        case (true, false): return String(localized: "Menu bar + Dock")
        case (false, true): return String(localized: "Invisible")
        case (false, false): return String(localized: "Dock only")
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

    /// Load aggregate optimization statistics from SwiftData for the Statistics
    /// section. Kept outside the legacy block because stats are still shown.
    private func loadStatistics() {
        Task {
            if !SamiUITestMode.isActive {
                _ = await MainActor.run {
                    NSUbiquitousKeyValueStore.default.synchronize()
                }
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
    // LocalizedStringKey, not String: every call site passes a literal, and a
    // plain `String` in `Text` skips the catalog entirely — which is why these
    // headers stayed English in all eight localizations.
    let title: LocalizedStringKey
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
                                .accessibilityIdentifier("settings.summary.\(icon)")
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
            .accessibilityIdentifier("settings.section.\(icon)")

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
                .accessibilityIdentifier("stat.\(label)")
        }
    }
}

// MARK: - Preview

#Preview {
    SettingsView()
        .environment(AppState())
}
