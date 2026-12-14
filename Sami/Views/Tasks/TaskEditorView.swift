import SwiftUI
import Photos

/// Guided task editor with 5-step paged walkthrough
struct TaskEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    let existingTask: TaskDefinition?
    let onSave: (TaskDefinition) -> Void

    // MARK: - Step Navigation
    @State private var currentStep: Int = SamiScreenshotMode.isActive
        && SamiScreenshotMode.scene == "automation" ? 4 : 0
    private let totalSteps = 5

    // MARK: - Expandable Sections
    @State private var expandedPhotoAdvanced = false
    @State private var expandedTargetingAdvanced = false
    @State private var expandedImageAdvanced = false
    @State private var expandedVideoAdvanced = false
    @State private var expandedAutomation = false
    @State private var expandedNotifications = false

    // MARK: - Form State

    // Task info
    @State private var name: String = ""
    @State private var isEnabled: Bool = true

    // Source
    @State private var sourceType: TaskSourceType = .photosLibrary
    @State private var folderBookmark: Data?

    // Folder options (local folder tasks only)
    @State private var watchForChanges: Bool = false
    @State private var watchDebounceSeconds: Double = 10
    @State private var networkVolumeMaxConcurrency: Int = 1
    @State private var evictAfterOptimization: Bool = false

    // Helper for picker (ignores associated values)
    private var sourcePickerSelection: Binding<Int> {
        Binding(
            get: {
                switch sourceType {
                case .photosLibrary: return 0
                case .localFolder: return 1
                }
            },
            set: { newValue in
                switch newValue {
                case 0:
                    sourceType = .photosLibrary
                case 1:
                    let options = FolderSourceOptions(
                        watchForChanges: watchForChanges,
                        watchDebounceInterval: watchDebounceSeconds,
                        networkVolumeMaxConcurrency: networkVolumeMaxConcurrency,
                        evictAfterOptimization: evictAfterOptimization
                    )
                    sourceType = .localFolder(bookmark: folderBookmark, options: options)
                default:
                    break
                }
            }
        )
    }

    // Media types
    @State private var includePhotos: Bool = true
    @State private var includeVideos: Bool = true
    @State private var includePDFs: Bool = true
    @State private var includeRAW: Bool = true
    @State private var includeJPEG: Bool = true
    @State private var includePNG: Bool = true
    @State private var includeGIF: Bool = true
    @State private var excludeLivePhotos: Bool = true
    @State private var includeScreenshots: Bool = false

    // Targeting
    @State private var olderThan: TimeWindow = .oneMonth
    @State private var minFileSize: Int64 = 5 * 1024 * 1024
    @State private var favoriteFilter: FavoriteFilter = .unfavoritedOnly
    @State private var albumMembershipFilter: AlbumMembershipFilter = .all

    // Album rules
    @State private var albumRules: [AlbumRule] = []
    @State private var showingAlbumPicker = false

    // Image settings
    @State private var rawOutputFormat: OutputFormat = .heifMax
    @State private var imageQuality: Double = 0.85
    @State private var visuallyLosslessImages = false
    @State private var preserveImageHDR: Bool = true

    // Video settings
    @State private var videoCodec: VideoCodec = .hevc
    @ObservedObject private var suite = SamiSuite.shared
    @State private var maxVideoResolution: VideoResolution = .fhd1080
    @State private var maxFrameRate: MaxFrameRate = .unlimited
    @State private var autoVideoQuality: Bool = true
    @State private var videoQuality: Double = 0.7
    @State private var visuallyLosslessVideo = false
    @State private var preserveVideoHDR: Bool = true

    // PDF settings
    @State private var pdfImageQuality: Double = 0.80

    // Safety & Backup — per-task now. `backupFolderBookmark` stores a Data payload
    // that encodes the Keychain key for the task's security-scoped bookmark; the
    // actual bookmark blob lives in the Keychain under that key. `backupFolderURL`
    // is the resolved URL (display-only; not persisted here).
    @State private var createBackup: Bool = false
    @State private var backupFolderBookmark: Data?
    @State private var backupFolderURL: URL?
    @State private var showingNoBackupWarning = false
    @AppStorage(DestinationConfirmation.trustUnobservableProviderKey, store: SamiAppDefaults.store)
    private var trustUnconfirmedCloudBackups = false
    @State private var showingBackupPicker = false
    @State private var deleteVerifiedOriginals = false
    @State private var livePhotoHandling: LivePhotoHandling = .skip

    // Folder selection
    @State private var showingFolderPicker = false

    // Automation
    @State private var isAutomated: Bool = false
    @State private var scheduleInterval: ScheduleInterval?
    @State private var runWhenCharging: Bool = true
    @State private var runOnWiFi: Bool = true

    // Notifications
    @State private var notifyOnSuccess: Bool = true
    @State private var notifyOnFailure: Bool = true

    init(task: TaskDefinition?, onSave: @escaping (TaskDefinition) -> Void) {
        self.existingTask = task
        self.onSave = onSave

        if let task = task {
            _name = State(initialValue: task.name)
            _isEnabled = State(initialValue: task.isEnabled)
            _sourceType = State(initialValue: task.sourceType)

            // Extract folder bookmark if present
            if case .localFolder(let bookmarkKeyData, let options) = task.sourceType {
                if let keyData = bookmarkKeyData {
                    _folderBookmark = State(initialValue: keyData)
                }
                _watchForChanges = State(initialValue: options.watchForChanges)
                _watchDebounceSeconds = State(initialValue: options.watchDebounceInterval)
                _networkVolumeMaxConcurrency = State(initialValue: options.networkVolumeMaxConcurrency)
                _evictAfterOptimization = State(initialValue: options.evictAfterOptimization)
            }

            let filter = task.mediaTypeFilter
            _includePhotos = State(initialValue: filter.includePhotos)
            _includeVideos = State(initialValue: filter.includeVideos)
            _includePDFs = State(initialValue: filter.includePDFs)
            _includeRAW = State(initialValue: filter.includeRAW)
            _includeJPEG = State(initialValue: filter.includeJPEG)
            _includePNG = State(initialValue: filter.includePNG)
            _includeGIF = State(initialValue: filter.includeGIF)
            _olderThan = State(initialValue: filter.olderThan)
            _minFileSize = State(initialValue: filter.minFileSize)
            _favoriteFilter = State(initialValue: filter.favoriteFilter)
            _albumMembershipFilter = State(initialValue: filter.albumMembershipFilter)
            _excludeLivePhotos = State(initialValue: filter.excludeLivePhotos)
            _includeScreenshots = State(initialValue: filter.includeScreenshots)

            _albumRules = State(initialValue: task.albumRules)

            let config = task.optimizationConfig
            _rawOutputFormat = State(initialValue: config.rawOutputFormat)
            _imageQuality = State(initialValue: config.imageQuality)
            _visuallyLosslessImages = State(initialValue: config.visuallyLosslessImages ?? false)
            _preserveImageHDR = State(initialValue: config.preserveImageHDR)
            _videoCodec = State(initialValue: config.videoCodec)
            _maxVideoResolution = State(initialValue: config.maxVideoResolution)
            _maxFrameRate = State(initialValue: config.maxFrameRate)
            _autoVideoQuality = State(initialValue: config.autoVideoQuality)
            _videoQuality = State(initialValue: config.videoQuality)
            _visuallyLosslessVideo = State(initialValue: config.visuallyLosslessVideo ?? false)
            _preserveVideoHDR = State(initialValue: config.preserveVideoHDR)
            _pdfImageQuality = State(initialValue: config.pdfImageQuality)
            _createBackup = State(initialValue: config.createBackup)
            _backupFolderBookmark = State(initialValue: config.backupFolderBookmark)
            _deleteVerifiedOriginals = State(initialValue: config.deleteVerifiedOriginals)
            _livePhotoHandling = State(initialValue: config.livePhotoHandling)

            if let automation = task.automationRules {
                _isAutomated = State(initialValue: automation.isAutomated)
                _scheduleInterval = State(initialValue: automation.scheduleInterval)
                _runWhenCharging = State(initialValue: automation.runWhenCharging)
                _runOnWiFi = State(initialValue: automation.runOnWiFi)
            }

            _notifyOnSuccess = State(initialValue: task.notifyOnSuccess)
            _notifyOnFailure = State(initialValue: task.notifyOnFailure)
        }
    }

    var body: some View {
        ungatedBody.samiSuitePaywallHost()
    }

    @ViewBuilder private var ungatedBody: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Progress indicator
                stepIndicator
                    .padding(.top, 8)
                    .padding(.bottom, 4)

                // Step content - no TabView, just conditional display
                Group {
                    switch currentStep {
                    case 0: step1NameAndSource
                    case 1: step2WhatToOptimize
                    case 2: step3TargetingRules
                    case 3: step4QualitySettings
                    default: step5SafetyAndAutomation
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(.easeInOut(duration: 0.3), value: currentStep)

                // Bottom navigation bar
                bottomNavigationBar
            }
            .navigationTitle(existingTask == nil ? String(localized: "New Task") : String(localized: "Edit Task"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Image(systemName: "water.waves")
                        .foregroundStyle(.blue)
                }
            }
            .sheet(isPresented: $showingAlbumPicker) {
                AlbumPickerView(albumRules: $albumRules)
            }
            #if os(iOS)
            .sheet(isPresented: $showingFolderPicker) {
                FolderPickerView { url in
                    handleFolderSelectioniOS(url)
                }
            }
            .sheet(isPresented: $showingBackupPicker) {
                FolderPickerView { url in
                    handleBackupFolderSelectioniOS(url)
                }
            }
            #endif
            .alert("Choose a Backup Location", isPresented: $showingNoBackupWarning) {
                Button("Choose Location") {
                    createBackup = true
                    selectBackupFolder()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                // A task that backs up refuses to run without its backup, so
                // saving one with nowhere to put it would save a task that
                // never runs.
                Text(livePhotoHandling == .stillOnly && !createBackup
                     ? String(localized: "Keeping only the still of a Live Photo needs a backup, so the motion isn't lost. Choose where the backup goes.")
                     : String(localized: "Create Backup is on, but no location is chosen. Choose one, or turn Create Backup off."))
            }
            .onAppear {
                // Resolve the per-task bookmark into a display URL when opening an
                // existing task. Store-only state (bookmark data) is persisted; URL
                // is derived fresh each time the editor appears.
                resolveBackupFolderForDisplay()
            }
        }
    }

    // MARK: - Step Indicator

    private var stepIndicator: some View {
        HStack(spacing: 8) {
            ForEach(0..<totalSteps, id: \.self) { step in
                Button {
                    withAnimation { currentStep = step }
                } label: {
                    Capsule()
                        .fill(step == currentStep ? Color.accentColor : step < currentStep ? Color.green : Color.secondary.opacity(0.3))
                        .frame(height: 6)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Step \(step + 1)"))
                .accessibilityIdentifier("editor.step.\(step)")
            }
        }
        .padding(.horizontal, 24)
    }

    // MARK: - Step 1: Name & Source

    private var step1NameAndSource: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                stepHeader(
                    icon: "pencil.and.list.clipboard",
                    title: String(localized: "Name & Source"),
                    subtitle: String(localized: "Give your task a name and choose where to find media.")
                )

                VStack(alignment: .leading, spacing: 12) {
                    Text("Task Name")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)

                    TextField("e.g. Monthly Photo Cleanup", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .font(.title3)
                        .accessibilityIdentifier("editor.name")
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text("Source")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)

                    Picker("Source", selection: sourcePickerSelection) {
                        Text("Photos Library").tag(0)
                        Text("Local Folder").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("editor.source")

                    if case .localFolder = sourceType {
                        Button {
                            selectFolder()
                        } label: {
                            HStack {
                                Image(systemName: "folder")
                                    .foregroundStyle(.secondary)
                                Text(folderBookmark != nil ? String(localized: "Folder Selected") : String(localized: "Choose Folder..."))
                                    .foregroundStyle(folderBookmark != nil ? .primary : .secondary)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding()
                        }
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))

                        folderOptionsSection
                    }

                    Text(sourceType == .photosLibrary
                         ? String(localized: "Scan your Photos library for optimizable media.")
                         : String(localized: "Scan a local folder for media files to optimize."))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(24)
        }
    }

    // MARK: - Step 2: What to Optimize

    private var step2WhatToOptimize: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                stepHeader(
                    icon: "photo.on.rectangle.angled",
                    title: String(localized: "What to Optimize"),
                    subtitle: String(localized: "Choose which media types to include.")
                )

                // Main toggles with prominent icons
                VStack(spacing: 16) {
                    mediaTypeToggle(
                        icon: "photo.fill",
                        iconColor: .blue,
                        title: String(localized: "Photos"),
                        subtitle: "JPEG, PNG, RAW, GIF images",
                        isOn: $includePhotos
                    )

                    mediaTypeToggle(
                        icon: "video.fill",
                        iconColor: .purple,
                        title: String(localized: "Videos"),
                        subtitle: String(localized: "Transcode and compress video files"),
                        isOn: $includeVideos
                    )

                    mediaTypeToggle(
                        icon: "doc.richtext.fill",
                        iconColor: .orange,
                        title: "PDFs",
                        subtitle: String(localized: "Compress PDF document images"),
                        isOn: $includePDFs
                    )
                }

                // Advanced photo sub-types
                if includePhotos {
                    expandableSection(
                        title: String(localized: "Advanced Options"),
                        icon: "slider.horizontal.3",
                        isExpanded: $expandedPhotoAdvanced
                    ) {
                        VStack(spacing: 12) {
                            // Format types in 2x2 grid
                            HStack(spacing: 12) {
                                advancedToggle("RAW", isOn: $includeRAW)
                                advancedToggle("JPEG", isOn: $includeJPEG)
                            }
                            HStack(spacing: 12) {
                                advancedToggle("PNG", isOn: $includePNG)
                                advancedToggle("GIF", isOn: $includeGIF)
                            }

                            Divider()

                            // Photo filters in horizontal layout
                            HStack(spacing: 12) {
                                if case .photosLibrary = sourceType {
                                    // Live Photos are governed by the picker below.
                                } else {
                                    advancedToggle("Exclude Live Photos", isOn: $excludeLivePhotos)
                                }
                                advancedToggle("Include Screenshots", isOn: $includeScreenshots)
                            }

                            if case .photosLibrary = sourceType {
                                VStack(alignment: .leading, spacing: 4) {
                                    // Labelled by hand: a menu picker in this
                                    // layout draws only its value, which left
                                    // "Leave Alone" floating with no subject.
                                    // Side by side when it fits, stacked when a
                                    // translation is too long to share a line.
                                    ViewThatFits(in: .horizontal) {
                                        HStack {
                                            Text("Live Photos")
                                                .font(.subheadline)
                                            Spacer()
                                            livePhotoPicker
                                        }
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("Live Photos")
                                                .font(.subheadline)
                                            livePhotoPicker
                                        }
                                    }
                                    Text(livePhotoHandling.explanation)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
            }
            .padding(24)
        }
    }

    // MARK: - Step 3: Targeting Rules

    private var step3TargetingRules: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                stepHeader(
                    icon: "scope",
                    title: String(localized: "Targeting Rules"),
                    subtitle: String(localized: "Filter which files get optimized.")
                )

                VStack(spacing: 8) {
                    // Older Than picker — menu style since there are too many options for segmented.
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Minimum age")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Picker(selection: $olderThan) {
                                ForEach(TimeWindow.allCases) { window in
                                    Text(window.localizedName).tag(window)
                                }
                            } label: {
                                EmptyView()
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                        }
                        Text(olderThan.description)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }

                    // Favorites filter (only for Photos Library)
                    if sourceType == .photosLibrary {
                        Picker(selection: $favoriteFilter) {
                            ForEach(FavoriteFilter.allCases) { filter in
                                Label(filter.rawValue, systemImage: filter.icon).tag(filter)
                            }
                        } label: {
                            EmptyView()
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                }

                // Advanced targeting
                expandableSection(
                    title: String(localized: "Advanced Options"),
                    icon: "slider.horizontal.3",
                    isExpanded: $expandedTargetingAdvanced
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        // Min file size slider
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Min File Size")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(ByteCountFormatter.string(fromByteCount: minFileSize, countStyle: .file))
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Slider(
                                value: fileSizeBinding,
                                in: 1...100,
                                step: 1
                            )
                        }

                        Divider()

                        // Album membership and rules (only for Photos Library)
                        if sourceType == .photosLibrary {
                            Picker(selection: $albumMembershipFilter) {
                                ForEach(AlbumMembershipFilter.allCases) { filter in
                                    Label(filter.rawValue, systemImage: filter.icon).tag(filter)
                                }
                            } label: {
                                Label("Album Membership", systemImage: "rectangle.stack")
                            }

                            Divider()

                            // Album rules
                            if albumRules.isEmpty {
                                Text("No specific album rules configured")
                                    .foregroundStyle(.secondary)
                                    .font(.caption)
                            } else {
                                ForEach(albumRules) { rule in
                                    HStack {
                                        Image(systemName: rule.ruleType.icon)
                                            .foregroundStyle(rule.ruleType == .include ? .green : .red)
                                        Text(rule.albumTitle)
                                            .font(.subheadline)
                                        Spacer()
                                        Text(rule.ruleType.rawValue)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                        Button {
                                            albumRules.removeAll { $0.id == rule.id }
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }

                            Button {
                                showingAlbumPicker = true
                            } label: {
                                Label("Add Album Rule", systemImage: "plus")
                            }
                            .accessibilityIdentifier("editor.addAlbumRule")
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
    }

    // MARK: - Step 4: Quality Settings

    private var step4QualitySettings: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                stepHeader(
                    icon: "slider.horizontal.below.rectangle",
                    title: String(localized: "Quality Settings"),
                    subtitle: String(localized: "Configure compression quality for each media type.")
                )

                // Image settings
                if includePhotos {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Image Quality", systemImage: "photo")
                            .font(.headline)

                        VisuallyLosslessToggle(isOn: $visuallyLosslessImages, kind: .images)

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Quality")
                                Spacer()
                                Text("\(Int(imageQuality * 100))%")
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .accessibilityIdentifier("editor.imageQuality.value")
                            }
                            Slider(value: $imageQuality, in: 0.5...1.0, step: 0.05)
                                .accessibilityIdentifier("editor.imageQuality")
                            HStack {
                                Text("Smaller").font(.caption2).foregroundStyle(.secondary)
                                Spacer()
                                Text("Higher Quality").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .disabled(visuallyLosslessImages)
                        .opacity(visuallyLosslessImages ? 0.4 : 1)
                    }
                    .padding()
                    .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))

                    // Advanced image options
                    expandableSection(
                        title: String(localized: "Advanced Image Options"),
                        icon: "slider.horizontal.3",
                        isExpanded: $expandedImageAdvanced
                    ) {
                        VStack(alignment: .leading, spacing: 12) {
                            // Only what this system can actually write. AVIF
                            // in particular is a runtime question — no SDK
                            // declares when its encoder arrived — so offering
                            // it unconditionally would be offering a trap.
                            Picker("Image Format", selection: $rawOutputFormat) {
                                ForEach(OutputFormat.availableCases) { format in
                                    Label(format.rawValue, systemImage: suite.isLocked(format) ? "lock.fill" : format.icon).tag(format)
                                }
                            }
                            // WebP output is a Miller Suite feature: the choice goes back and the paywall opens.
                            .onChange(of: rawOutputFormat) { old, new in
                                if suite.isLocked(new) { rawOutputFormat = old; _ = suite.require(.webpOutput) }
                            }

                            Text(rawOutputFormat.description)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            if !rawOutputFormat.suitableForPhotosLibrary {
                                Label {
                                    Text("Photos library items stay HEIF — a library asset in this format would not display correctly elsewhere. Files on disk get \(rawOutputFormat.rawValue).")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                } icon: {
                                    Image(systemName: "photo.badge.exclamationmark")
                                        .foregroundStyle(.orange)
                                }
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }

                // Video settings
                if includeVideos {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Video Settings", systemImage: "video")
                            .font(.headline)

                        HStack {
                            Text("Codec")
                                .frame(width: 120, alignment: .leading)
                            Picker("Codec", selection: $videoCodec) {
                                ForEach(VideoCodec.availableCases) { codec in
                                    HStack {
                                        Image(systemName: suite.isLocked(codec) ? "lock.fill" : codec.icon)
                                        Text(codec.rawValue)
                                    }.tag(codec)
                                }
                            }
                            // AV1 is a Miller Suite feature: the choice goes back and the paywall opens.
                            .onChange(of: videoCodec) { old, new in
                                if suite.isLocked(new) { videoCodec = old; _ = suite.require(.av1Video) }
                            }
                            .labelsHidden()
                            .accessibilityIdentifier("editor.codec")
                            Spacer()
                        }

                        Text(videoCodec.description)
                            .font(.caption)
                            .foregroundStyle(videoCodec == .av1 ? .orange : .secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack {
                            Text("Max Resolution")
                                .frame(width: 120, alignment: .leading)
                            Picker("Max Resolution", selection: $maxVideoResolution) {
                                ForEach(VideoResolution.allCases) { resolution in
                                    Text(resolution.rawValue).tag(resolution)
                                }
                            }
                            .labelsHidden()
                            Spacer()
                        }
                    }
                    .padding()
                    .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))

                    // Advanced video options
                    expandableSection(
                        title: String(localized: "Advanced Video Options"),
                        icon: "slider.horizontal.3",
                        isExpanded: $expandedVideoAdvanced
                    ) {
                        VStack(alignment: .leading, spacing: 12) {
                            Picker("Max Frame Rate", selection: $maxFrameRate) {
                                ForEach(MaxFrameRate.allCases) { rate in
                                    Text(rate.rawValue).tag(rate)
                                }
                            }

                            VisuallyLosslessToggle(isOn: $visuallyLosslessVideo, kind: .video)

                            if !visuallyLosslessVideo {
                                Toggle("Auto Quality", isOn: $autoVideoQuality)
                            }

                            if !visuallyLosslessVideo && !autoVideoQuality {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text("Video Quality")
                                        Spacer()
                                        Text("\(Int(videoQuality * 100))%")
                                            .font(.subheadline.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    Slider(value: $videoQuality, in: 0.3...1.0, step: 0.05)
                                }
                            }

                            Toggle("Preserve HDR", isOn: $preserveVideoHDR)
                        }
                        .padding(.vertical, 8)
                    }
                }

                // PDF settings
                if includePDFs {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("PDF Quality", systemImage: "doc.richtext")
                            .font(.headline)

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Image Quality in PDFs")
                                Spacer()
                                Text("\(Int(pdfImageQuality * 100))%")
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $pdfImageQuality, in: 0.3...1.0, step: 0.05)
                            HStack {
                                Text("Smaller").font(.caption2).foregroundStyle(.secondary)
                                Spacer()
                                Text("Higher Quality").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding()
                    .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
                }

                if !includePhotos && !includeVideos && !includePDFs {
                    ContentUnavailableView(
                        "No Media Types Selected",
                        systemImage: "exclamationmark.triangle",
                        description: Text("Go back to Step 2 and enable at least one media type.")
                    )
                    .accessibilityIdentifier("editor.noMediaTypes")
                }
            }
            .padding(24)
        }
    }

    // MARK: - Step 5: Safety & Automation

    private var step5SafetyAndAutomation: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                stepHeader(
                    icon: "shield.checkered",
                    title: String(localized: "Safety & Automation"),
                    subtitle: String(localized: "Configure safeguards and scheduling.")
                )

                // Backup toggle
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(isOn: $createBackup) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Create Backup")
                                .font(.body.weight(.medium))
                            Text("Save originals before optimization.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("editor.backup")

                    if createBackup {
                        Text("Every original is copied to the backup location and read back to check it before anything changes. If the location can't be reached, or a copy doesn't match, the original is left as it is. Browse Backups, in the menu, puts any original back.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if createBackup {
                        Divider()

                        Button {
                            selectBackupFolder()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Backup Location")
                                        .font(.subheadline.weight(.medium))
                                    if let url = backupFolderURL {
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
                        }

                        #if !os(macOS)
                        if let url = backupFolderURL, VolumeInfo.classify(url).mayRequireMaterialization,
                           !DestinationConfirmation.defaultProvider.canObserveUploads(at: url) {
                            Divider()
                            Toggle(isOn: $trustUnconfirmedCloudBackups) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Trust Cloud Backups Sami Can't Verify")
                                        .font(.subheadline.weight(.medium))
                                    Text("This location uploads in the background and Sami can't see whether an upload finished or failed. By default Sami won't replace originals when backing up here. Turn this on only if you check the Files app for failed uploads before deleting originals.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        #endif

                        if case .photosLibrary = sourceType {
                            Divider()

                            Toggle(isOn: $deleteVerifiedOriginals) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Delete Originals After Backup")
                                        .font(.subheadline.weight(.medium))
                                    Text("Replaced originals stay in your library — and your iCloud storage — until they are deleted. With this on, Sami deletes the ones whose backup was verified at the end of each run. Your device asks first every time, and keeps them in Recently Deleted for 30 days. When a run finishes with Sami closed, you're notified instead.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }
                .padding()
                .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))

                // Automation
                expandableSection(
                    title: String(localized: "Automation"),
                    icon: "clock.arrow.2.circlepath",
                    isExpanded: $expandedAutomation
                ) {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle(isOn: Binding(get: { isAutomated }, set: { on in
                            // Schedules are a Miller Suite feature.
                            if on, !suite.require(.automation) { return }
                            isAutomated = on
                        })) {
                            HStack(spacing: 6) {
                                Text("Enable Automation")
                                if !suite.isPro { SamiLockChip() }
                            }
                        }
                        .accessibilityIdentifier("editor.automation")

                        if isAutomated {
                            // Labelled by hand, like Live Photos: in this layout
                            // a menu picker draws only its value ("None").
                            HStack {
                                Text("Schedule")
                                Spacer()
                                Picker("Schedule", selection: $scheduleInterval) {
                                    Text("None").tag(Optional<ScheduleInterval>.none)
                                    ForEach(ScheduleInterval.allCases) { interval in
                                        Label(interval.localizedName, systemImage: interval.icon)
                                            .tag(Optional(interval))
                                    }
                                }
                                .labelsHidden()
                                .fixedSize()
                                .accessibilityIdentifier("editor.schedule")
                            }

                            Toggle("Only When Charging", isOn: $runWhenCharging)
                                .accessibilityIdentifier("editor.charging")
                            Toggle("Only on Wi-Fi", isOn: $runOnWiFi)
                                .accessibilityIdentifier("editor.wifi")

                            #if os(iOS)
                            Text("Scheduled tasks run whenever Sami is open, and — with Run Scheduled Tasks in the Background on in Settings — while it's closed, when your iPhone is idle. Photos are done in the background; videos and Live Photos wait until Sami is next open.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            #else
                            Text("Scheduled tasks run while Sami is running. To keep them running with the window closed, turn on background presence in Settings › Menu Bar & Background.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            #endif
                        }
                    }
                    .padding(.vertical, 8)
                }

                // Notifications Section
                expandableSection(
                    title: String(localized: "Notifications"),
                    icon: "bell.badge",
                    isExpanded: $expandedNotifications
                ) {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle("Notify on Success", isOn: $notifyOnSuccess)
                        Toggle("Notify on Failure", isOn: $notifyOnFailure)

                        Text("Receive notifications when this task completes. Choose whether to be notified on successful optimization, failures, or both.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8)
                }
            }
            .padding(24)
        }
    }

    // MARK: - Bottom Navigation Bar

    private var bottomNavigationBar: some View {
        HStack(spacing: 12) {
            // Cancel button (always visible)
            // Every button keeps its own width on one line; with Back shown
            // as well, four buttons in a phone's width used to break each
            // label mid-word ("Can-cel", "Bac k").
            Button("Cancel") { dismiss() }
                .buttonStyle(.bordered)
                .lineLimit(1)
                .fixedSize()
                .accessibilityIdentifier("editor.cancel")

            // Back button
            if currentStep > 0 {
                Button {
                    withAnimation { currentStep -= 1 }
                } label: {
                    Label("Back", systemImage: "chevron.left")
                        #if os(iOS)
                        // A chevron alone on a phone: four labelled buttons
                        // don't fit its width in the longer languages.
                        .labelStyle(.iconOnly)
                        #endif
                }
                .buttonStyle(.bordered)
                .lineLimit(1)
                .fixedSize()
                .accessibilityIdentifier("editor.back")
            }

            Spacer()

            // Save with defaults (skip to end)
            if currentStep < totalSteps - 1 {
                // The one control that gives way: where its full label doesn't
                // fit (a phone, with Back showing, in a longer language) it
                // says just "Save", which is what it does.
                ViewThatFits(in: .horizontal) {
                    Button("Save with Defaults") { attemptSave() }
                        .lineLimit(1)
                        .accessibilityIdentifier("editor.saveDefaults")
                    Button("Save") { attemptSave() }
                        .lineLimit(1)
                        .accessibilityIdentifier("editor.saveDefaults")
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .disabled(name.isEmpty)
            }

            // Next / Save button
            if currentStep < totalSteps - 1 {
                Button {
                    withAnimation { currentStep += 1 }
                } label: {
                    Label("Next", systemImage: "chevron.right")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderedProminent)
                .lineLimit(1)
                .fixedSize()
                .accessibilityIdentifier("editor.next")
            } else {
                Button("Save") {
                    attemptSave()
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.isEmpty)
                .accessibilityIdentifier("editor.save")
            }
        }
        #if os(iOS)
        .padding(.horizontal, 16)
        #else
        .padding(.horizontal, 24)
        #endif
        .padding(.vertical, 12)
        .background(.bar)
    }

    // MARK: - Reusable Components

    private func stepHeader(icon: String, title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                Text(title)
                    .font(.title2.bold())
                    .accessibilityIdentifier("editor.heading")
            }
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.bottom, 8)
    }

    /// Custom expandable section - tappable anywhere in the header row
    private func expandableSection<Content: View>(
        title: String,
        icon: String,
        isExpanded: Binding<Bool>,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.25)) {
                    isExpanded.wrappedValue.toggle()
                }
            } label: {
                HStack {
                    Label(title, systemImage: icon)
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(isExpanded.wrappedValue ? 90 : 0))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .animation(.easeInOut(duration: 0.25), value: isExpanded.wrappedValue)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("editor.expand.\(title)")

            if isExpanded.wrappedValue {
                content()
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func mediaTypeToggle(
        icon: String, iconColor: Color, title: String, subtitle: String, isOn: Binding<Bool>
    ) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(iconColor)
                .frame(width: 36)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Toggle("", isOn: isOn)
                .labelsHidden()
                // The switch has no visible label of its own; without this it
                // was read out as an unnamed switch.
                .accessibilityLabel(Text(title))
                .accessibilityIdentifier("editor.toggle.\(title)")
        }
        .padding()
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
    }

    /// One line at its own width: wrapped, the value ran into the caption.
    private var livePhotoPicker: some View {
        Picker("Live Photos", selection: $livePhotoHandling) {
            ForEach(LivePhotoHandling.allCases) { handling in
                Text(handling.title).tag(handling)
            }
        }
        .labelsHidden()
        .fixedSize()
    }

    private func advancedToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: isOn)
            .font(.subheadline)
            .accessibilityIdentifier("editor.toggle.\(title)")
    }

    // MARK: - Folder Options UI

    /// Section shown below the folder picker — covers automation (watch), network-volume
    /// throttling, and File Provider eviction. Only rendered when the source is a local
    /// folder. Changes flow into `sourceType` via `applyFolderOptions()` so the editor
    /// persists them on save.
    @ViewBuilder
    private var folderOptionsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Watched folders are macOS-only. On iOS the app is suspended when
            // backgrounded, so the DispatchSource watcher would stop firing the
            // moment the user leaves Sami — we'd be promising a feature that
            // silently doesn't work. Hide the toggle rather than ship that.
            #if os(macOS)
            Toggle(isOn: Binding(get: { watchForChanges }, set: {
                // Watched folders are a Miller Suite feature.
                if $0, !suite.require(.automation) { return }
                watchForChanges = $0
                applyFolderOptions()
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Label("Watch for changes", systemImage: "eye")
                            .font(.subheadline.weight(.medium))
                        if !suite.isPro { SamiLockChip() }
                    }
                    Text("Automatically re-run this task when files are added or modified.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("editor.watch")

            if watchForChanges {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Debounce")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int(watchDebounceSeconds))s")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("editor.debounce")
                    }
                    Slider(
                        value: Binding(get: { watchDebounceSeconds }, set: {
                            watchDebounceSeconds = $0
                            applyFolderOptions()
                        }),
                        in: 2...120, step: 1
                    )
                    Text("Wait this long after the last detected change before running. Higher values avoid thrashing when many files change at once.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .padding(.leading, 32)
            }

            Divider()
            #endif

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Label("Network concurrency", systemImage: "network")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Stepper(
                        "\(networkVolumeMaxConcurrency)",
                        value: Binding(get: { networkVolumeMaxConcurrency }, set: {
                            networkVolumeMaxConcurrency = $0
                            applyFolderOptions()
                        }),
                        in: 1...6
                    )
                    .labelsHidden()
                    .accessibilityIdentifier("editor.networkConcurrency")
                    Text("\(networkVolumeMaxConcurrency)")
                        .font(.subheadline.monospacedDigit())
                        .frame(minWidth: 16, alignment: .trailing)
                        .accessibilityIdentifier("editor.networkConcurrency.value")
                }
                Text("When the folder is on a network or cloud volume, cap parallel reads so the link isn't saturated. 1 is safest; raise only if the link can handle it.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Toggle(isOn: Binding(get: { evictAfterOptimization }, set: {
                evictAfterOptimization = $0
                applyFolderOptions()
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Evict after optimization", systemImage: "icloud.and.arrow.up")
                        .font(.subheadline.weight(.medium))
                    Text("For cloud / File Provider files, drop the local cached copy after a successful run. Best-effort — some providers don't honor this.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("editor.evict")
        }
        .padding()
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
    }

    private func applyFolderOptions() {
        guard case .localFolder(let bookmark, _) = sourceType else { return }
        let options = FolderSourceOptions(
            watchForChanges: watchForChanges,
            watchDebounceInterval: watchDebounceSeconds,
            networkVolumeMaxConcurrency: networkVolumeMaxConcurrency,
            evictAfterOptimization: evictAfterOptimization
        )
        sourceType = .localFolder(bookmark: bookmark, options: options)
    }

    // MARK: - Helpers

    private var fileSizeBinding: Binding<Double> {
        Binding(
            get: { Double(minFileSize) / (1024 * 1024) },
            set: { minFileSize = Int64($0 * 1024 * 1024) }
        )
    }

    private func selectFolder() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            // Create and save security-scoped bookmark
            do {
                let bookmarkData = try url.bookmarkData(
                    options: .withSecurityScope,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )

                // Use existing bookmark key if editing, or generate new one if creating
                let bookmarkKey: String
                if case .localFolder(let existingKeyData, _) = existingTask?.sourceType,
                   let keyData = existingKeyData,
                   let existingKey = String(data: keyData, encoding: .utf8) {
                    // Reuse existing key when editing
                    bookmarkKey = existingKey
                    #if DEBUG
                    print("♻️ Reusing existing bookmark key: \(bookmarkKey)")
                    #endif
                } else {
                    // Generate new key for new task
                    bookmarkKey = "task.folder.\(UUID().uuidString)"
                    #if DEBUG
                    print("🆕 Generated new bookmark key: \(bookmarkKey)")
                    #endif
                }

                // Save bookmark to Keychain for secure persistence
                try FolderService.saveBookmarkToKeychain(bookmarkData, forKey: bookmarkKey)

                #if DEBUG
                print("✅ Saved folder bookmark with key: \(bookmarkKey)")
                #endif

                // Store the bookmark key (not the data) in the task, preserving folder options
                folderBookmark = bookmarkData
                let currentOptions = sourceType.folderOptions ?? FolderSourceOptions()
                sourceType = .localFolder(bookmark: Data(bookmarkKey.utf8), options: currentOptions)
            } catch {
                #if DEBUG
                print("❌ Failed to create folder bookmark: \(error)")
                #endif
            }
        }
        #else
        showingFolderPicker = true
        #endif
    }

    private func handleFolderSelectioniOS(_ url: URL) {
        #if DEBUG
        NSLog("📱 TaskEditorView: Folder picker result received")
        NSLog("✅ User selected folder: %@", url.path)
        #endif

        // CRITICAL: Start accessing the security-scoped resource FIRST
        // The document picker gives us temporary access, but we need to
        // explicitly start accessing before creating the bookmark
        guard url.startAccessingSecurityScopedResource() else {
            #if DEBUG
            NSLog("❌ Failed to start accessing security-scoped resource")
            #endif
            return
        }

        defer {
            url.stopAccessingSecurityScopedResource()
        }

        do {
            // Use existing bookmark key if editing, or generate new one if creating
            let bookmarkKey: String
            if case .localFolder(let existingKeyData, _) = existingTask?.sourceType,
               let keyData = existingKeyData,
               let existingKey = String(data: keyData, encoding: .utf8) {
                bookmarkKey = existingKey
            } else {
                bookmarkKey = "task.folder.\(UUID().uuidString)"
            }

            // Create security-scoped bookmark for iOS
            let bookmarkData = try url.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )

            // Save bookmark to Keychain for secure persistence
            try FolderService.saveBookmarkToKeychain(bookmarkData, forKey: bookmarkKey)

            // Store the bookmark key (not the data) in the task, preserving folder options
            folderBookmark = bookmarkData
            let currentOptions = sourceType.folderOptions ?? FolderSourceOptions()
            sourceType = .localFolder(bookmark: Data(bookmarkKey.utf8), options: currentOptions)
        } catch {
            #if DEBUG
            NSLog("❌ Failed to save bookmark: %@", error.localizedDescription)
            #endif
        }
    }

    private func handleBackupFolderSelectioniOS(_ url: URL) {
        guard url.startAccessingSecurityScopedResource() else {
            return
        }
        defer { url.stopAccessingSecurityScopedResource() }
        // Unified with macOS: write the bookmark into a per-task Keychain key and
        // keep only the key reference on the task config.
        storeBackupFolderBookmark(for: url)
    }

    // _handleBackupFolderSelectioniOS_LEGACY removed — its work is now handled by
    // storeBackupFolderBookmark via the unified handleBackupFolderSelectioniOS stub
    // above. Kept the comment so git history is easy to trace.

    /// Per-task backup folder selector. On macOS uses NSOpenPanel directly; on iOS
    /// routes through the existing document-picker path. In both cases we save the
    /// security-scoped bookmark to the Keychain under a task-specific key and store
    /// that key in `backupFolderBookmark` so the task can restore it at run time.
    private func selectBackupFolder() {
        #if os(macOS)
        Task {
            do {
                let url = try await BackupService.pickFolder()
                await MainActor.run {
                    storeBackupFolderBookmark(for: url)
                }
            } catch BackupServiceError.selectionCancelled {
                // User cancelled, do nothing
            } catch {
                #if DEBUG
                NSLog("❌ TaskEditorView: Error selecting folder: %@", error.localizedDescription)
                #endif
            }
        }
        #else
        showingBackupPicker = true
        #endif
    }

    /// Create and persist a per-task bookmark for `url`. Called on both platforms; iOS
    /// passes through `handleBackupFolderSelectioniOS` which preps scoped access first.
    private func storeBackupFolderBookmark(for url: URL) {
        let bookmarkKey: String
        if let existing = backupFolderBookmark, let existingKey = String(data: existing, encoding: .utf8) {
            bookmarkKey = existingKey
        } else {
            bookmarkKey = "task.backup.\(UUID().uuidString)"
        }

        do {
            #if os(macOS)
            let bookmarkData = try url.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            #else
            let bookmarkData = try url.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            #endif
            try FolderService.saveBookmarkToKeychain(bookmarkData, forKey: bookmarkKey)
            backupFolderBookmark = Data(bookmarkKey.utf8)
            backupFolderURL = url
        } catch {
            #if DEBUG
            print("❌ TaskEditorView: Failed to save backup bookmark: \(error.localizedDescription)")
            #endif
        }
    }

    /// Resolve the current `backupFolderBookmark` key into a display URL. Called from
    /// `onAppear` so the editor shows the folder name when opening an existing task.
    private func resolveBackupFolderForDisplay() {
        guard let keyData = backupFolderBookmark,
              let key = String(data: keyData, encoding: .utf8),
              let data = FolderService.loadBookmarkFromKeychain(forKey: key) else {
            backupFolderURL = nil
            return
        }

        var isStale = false
        do {
            #if os(macOS)
            backupFolderURL = try URL(
                resolvingBookmarkData: data,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            #else
            backupFolderURL = try URL(
                resolvingBookmarkData: data,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            #endif
        } catch {
            backupFolderURL = nil
        }
    }

    private func attemptSave() {
        let isPhotos: Bool = {
            if case .photosLibrary = sourceType { return true }
            return false
        }()
        let needsBackup = createBackup || (isPhotos && livePhotoHandling == .stillOnly)
        if needsBackup && backupFolderBookmark == nil {
            showingNoBackupWarning = true
        } else {
            if isPhotos && livePhotoHandling == .stillOnly { createBackup = true }
            performSave()
        }
    }

    private func performSave() {
        var task = existingTask ?? TaskDefinition(name: name, sourceType: sourceType)

        task.name = name
        if existingTask == nil {
            // A new task starts plain. An existing one keeps what this editor
            // has no field for: saving an edit used to wipe the task's
            // description and reset the preview flag Create Job sets.
            task.description = nil
            task.requirePreviewBeforeOptimization = false
        }
        task.isEnabled = isEnabled
        task.sourceType = sourceType

        // Media filter
        var filter = MediaTypeFilter()
        filter.includePhotos = includePhotos
        filter.includeVideos = includeVideos
        filter.includePDFs = includePDFs
        filter.includeRAW = includeRAW
        filter.includeJPEG = includeJPEG
        filter.includePNG = includePNG
        filter.includeGIF = includeGIF
        filter.olderThan = olderThan
        filter.minFileSize = minFileSize
        filter.favoriteFilter = favoriteFilter
        filter.albumMembershipFilter = albumMembershipFilter
        if case .photosLibrary = sourceType {
            filter.excludeLivePhotos = livePhotoHandling == .skip
        } else {
            filter.excludeLivePhotos = excludeLivePhotos
        }
        filter.includeScreenshots = includeScreenshots
        task.mediaTypeFilter = filter

        // Album rules
        task.albumRules = albumRules

        // Optimization config
        var config = TaskOptimizationConfig()
        config.rawOutputFormat = rawOutputFormat
        config.imageQuality = imageQuality
        config.visuallyLosslessImages = visuallyLosslessImages
        config.preserveImageHDR = preserveImageHDR
        config.videoCodec = videoCodec
        config.maxVideoResolution = maxVideoResolution
        config.maxFrameRate = maxFrameRate
        config.autoVideoQuality = autoVideoQuality
        config.videoQuality = videoQuality
        config.visuallyLosslessVideo = visuallyLosslessVideo
        config.preserveVideoHDR = preserveVideoHDR
        config.pdfImageQuality = pdfImageQuality
        config.createBackup = createBackup
        // Per-task bookmark: stores the Keychain key that resolves to the user's
        // chosen backup folder. The executor pulls this at run time.
        config.backupFolderBookmark = backupFolderBookmark
        config.deleteVerifiedOriginals = createBackup && deleteVerifiedOriginals
        config.livePhotoHandling = livePhotoHandling
        task.optimizationConfig = config

        // Automation
        if isAutomated {
            var automation = AutomationRules()
            automation.isAutomated = true
            automation.scheduleInterval = scheduleInterval
            automation.runWhenCharging = runWhenCharging
            automation.runOnWiFi = runOnWiFi
            task.automationRules = automation
        } else {
            task.automationRules = nil
        }

        // Notifications
        task.notifyOnSuccess = notifyOnSuccess
        task.notifyOnFailure = notifyOnFailure

        onSave(task)
        dismiss()
    }
}

// MARK: - Album Picker View

struct AlbumPickerView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var albumRules: [AlbumRule]

    @State private var albums: [(id: String, title: String)] = []
    @State private var isLoadingAlbums = true
    @State private var selectedRuleType: AlbumRuleType = .exclude

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Rule Type", selection: $selectedRuleType) {
                        Text("Include").tag(AlbumRuleType.include)
                        Text("Exclude").tag(AlbumRuleType.exclude)
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    Text(selectedRuleType == .include
                         ? String(localized: "Only process media from selected albums.")
                         : String(localized: "Skip media from selected albums."))
                }

                Section("Albums") {
                    if isLoadingAlbums {
                        Text("Loading albums...")
                            .foregroundStyle(.secondary)
                    } else if albums.isEmpty {
                        // A library with no albums, or one Sami may not read,
                        // used to say "Loading albums..." for ever.
                        Text("No albums found. Albums appear here once Sami can read your photo library.")
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("albums.empty")
                    } else {
                        ForEach(albums, id: \.id) { album in
                            let isAdded = albumRules.contains { $0.albumIdentifier == album.id }

                            Button {
                                if isAdded {
                                    albumRules.removeAll { $0.albumIdentifier == album.id }
                                } else {
                                    let rule = AlbumRule(
                                        albumIdentifier: album.id,
                                        albumTitle: album.title,
                                        ruleType: selectedRuleType
                                    )
                                    albumRules.append(rule)
                                }
                            } label: {
                                HStack {
                                    Image(systemName: "folder")
                                        .foregroundStyle(.secondary)
                                    Text(album.title)
                                    Spacer()
                                    if isAdded {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.blue)
                                    }
                                }
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                }
            }
            .listRowSeparator(.hidden)
            .navigationTitle("Select Albums")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                await loadAlbums()
            }
            #if os(macOS)
            .frame(minWidth: 500, minHeight: 400)
            #endif
        }
    }

    private func loadAlbums() async {
        defer { isLoadingAlbums = false }
        guard !PhotosService.isOffLimits else { return }
        let fetchOptions = PHFetchOptions()
        fetchOptions.sortDescriptors = [NSSortDescriptor(key: "localizedTitle", ascending: true)]

        var loadedAlbums: [(id: String, title: String)] = []

        let userAlbums = PHAssetCollection.fetchAssetCollections(
            with: .album, subtype: .any, options: fetchOptions
        )
        userAlbums.enumerateObjects { collection, _, _ in
            if let title = collection.localizedTitle {
                loadedAlbums.append((collection.localIdentifier, title))
            }
        }

        let smartAlbums = PHAssetCollection.fetchAssetCollections(
            with: .smartAlbum, subtype: .any, options: fetchOptions
        )
        smartAlbums.enumerateObjects { collection, _, _ in
            guard let title = collection.localizedTitle,
                  collection.assetCollectionSubtype != .smartAlbumUserLibrary,
                  collection.assetCollectionSubtype != .smartAlbumRecentlyAdded else {
                return
            }
            loadedAlbums.append((collection.localIdentifier, title))
        }

        await MainActor.run {
            albums = loadedAlbums
        }
    }
}

// MARK: - Preview

#Preview {
    TaskEditorView(task: nil) { _ in }
}
