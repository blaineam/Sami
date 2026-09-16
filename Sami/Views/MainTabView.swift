import Lathe
import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// Main app view - single-view layout with TaskListView as the primary view
/// No tab navigation; all functionality is task-centric
struct MainTabView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @State private var isDropTargeted = false
    @State private var cursorPosition: CGPoint = .zero
    @State private var isCursorInWindow = false
    @State private var handoff = HandoffReceiver()

    /// Supported media types for drag & drop: the shared list, plus folders.
    ///
    /// The specific types lead so a provider is asked for the representation
    /// that keeps its bytes — a WebP dropped here used to match nothing but
    /// the generic `.image` after `.movie`, when it matched at all. A folder is
    /// last: it conforms to none of the others, and is expanded into the
    /// images directly inside it.
    private static let supportedTypes: [UTType] = MediaTypes.importTypes + [.folder]

    var body: some View {
        ZStack {
            // Ocean gradient background with tap handling for iOS shark attacks
            LinearGradient(
                colors: [
                    Color(red: 0.02, green: 0.06, blue: 0.15),
                    Color(red: 0.03, green: 0.12, blue: 0.25),
                    Color(red: 0.05, green: 0.18, blue: 0.32)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            // Shark animation behind content (only when welcome isn't showing to avoid double animation)
            if !appState.showingWelcome {
                SharkAnimationView(
                    externalCursorPosition: $cursorPosition,
                    externalCursorInWindow: $isCursorInWindow
                )
                .ignoresSafeArea()
                .allowsHitTesting(false)  // Let clicks pass through to UI
            }

            #if os(iOS)
            TaskListView(onBackgroundTap: { location in
                Task { @MainActor in
                    cursorPosition = location
                    isCursorInWindow = true
                    #if DEBUG
                    print("🎯 iOS background tap at: \(location)")
                    #endif

                    try? await Task.sleep(for: .seconds(2.5))
                    isCursorInWindow = false
                }
            })
            #else
            TaskListView()
            #endif

            // Drop zone indicator
            if isDropTargeted {
                dropZoneOverlay
            }

            // Welcome screen overlay on first launch
            if appState.showingWelcome {
                WelcomeView()
                    .transition(.opacity)
            }

            // Quick task overlay for drag & drop / open with
            if appState.showingQuickTask {
                QuickTaskView()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut, value: appState.showingWelcome)
        .animation(.easeInOut, value: appState.showingQuickTask)
        .animation(.easeInOut(duration: 0.2), value: isDropTargeted)
        #if os(macOS)
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                cursorPosition = location
                isCursorInWindow = true
            case .ended:
                isCursorInWindow = false
            }
        }
        #endif
        .onDrop(of: Self.supportedTypes, isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
            return true
        }
        .onOpenURL { url in
            // Custom-scheme URLs only. Opened *files* arrive at the app
            // delegate instead, which is why the hand-off registers there.
            handoff.receive(url)
        }
        .onAppear {
            handoff.onDelivery = { delivery in apply(delivery) }
            // The delegate owns the receiver that actually gets file opens,
            // and may already be holding a delivery from the open that
            // launched the app.
            //
            // macOS only, because `SamiAppDelegate` is an `NSApplicationDelegate`
            // and does not exist on iOS — where there is no app delegate at all
            // and an opened file arrives through the `.onOpenURL` above, into
            // the same receiver the line before this one just wired up. So
            // nothing is lost by its absence.
            #if os(macOS)
            SamiAppDelegate.shared?.onDelivery = { delivery in apply(delivery) }
            #endif
        }
        .onAppear {
            // Screenshot automation: skip the Photos / notifications permission
            // prompts and the cloud migration — they'd pollute clean captures.
            guard !SamiScreenshotMode.isActive else { return }
            Task {
                await appState.requestPhotoLibraryAccess()
                // Request notification permissions
                _ = await NotificationService.shared.requestPermission()
                // Migrate local stats to cloud if needed
                await migrateStatsToCloud()
            }
        }
        .alert("Error", isPresented: Binding(
            get: { appState.showingError },
            set: { _ in appState.clearError() }
        )) {
            Button("OK") {
                appState.clearError()
            }
        } message: {
            Text(appState.errorMessage ?? "An unknown error occurred")
        }
    }

    // MARK: - Stats Migration

    private func migrateStatsToCloud() async {
        do {
            // Get local stats from SwiftData
            let descriptor = FetchDescriptor<OptimizedAssetRecord>()
            let records = try modelContext.fetch(descriptor)

            guard !records.isEmpty else { return }

            var totalOriginalSize: Int64 = 0
            var totalOptimizedSize: Int64 = 0
            var countByType: [String: Int] = [:]

            for record in records {
                totalOriginalSize += record.originalSize
                totalOptimizedSize += record.optimizedSize
                countByType[record.compressionType, default: 0] += 1
            }

            // Merge to cloud (only happens once per installation)
            await MainActor.run {
                CloudStatsService.shared.mergeLocalStats(
                    totalItems: records.count,
                    totalOriginal: totalOriginalSize,
                    totalOptimized: totalOptimizedSize,
                    typeBreakdown: countByType
                )
            }
        } catch {
            #if DEBUG
            print("⚠️ Failed to migrate stats: \(error)")
            #endif
        }
    }

    // MARK: - Drop Zone Overlay

    private var dropZoneOverlay: some View {
        ZStack {
            Color.black.opacity(0.4)
                .ignoresSafeArea()

            VStack(spacing: 16) {
                Image(systemName: "arrow.down.doc.fill")
                    .font(.system(size: 48))
                    .foregroundStyle(.white)

                Text("Drop to optimize")
                    .font(.title2.bold())
                    .foregroundStyle(.white)

                Text("Files will be added to a quick task")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.7))
            }
            .padding(40)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
        }
    }

    // MARK: - Drag & Drop Handling

    private func handleDrop(_ providers: [NSItemProvider]) {
        var fileURLs: [URL] = []
        let group = DispatchGroup()

        // Create unique temp directory for this drop session to preserve filenames
        let sessionDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sami_drop_\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: sessionDirectory, withIntermediateDirectories: true)

        var droppedFolder = false

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.folder.identifier) {
                droppedFolder = true
                group.enter()
                provider.loadFileRepresentation(forTypeIdentifier: UTType.folder.identifier) { url, _ in
                    if let url {
                        // The provider's copy lives only as long as this
                        // handler, so its images are copied out now.
                        Self.copyImages(inFolder: url, into: sessionDirectory) { copied in
                            DispatchQueue.main.async { fileURLs.append(contentsOf: copied) }
                        }
                        group.leave()
                        return
                    }
                    // Some sources offer a folder only by reference.
                    _ = provider.loadObject(ofClass: URL.self) { reference, _ in
                        if let reference {
                            Self.copyImages(inFolder: reference, into: sessionDirectory) { copied in
                                DispatchQueue.main.async { fileURLs.append(contentsOf: copied) }
                            }
                        }
                        group.leave()
                    }
                }
                continue
            }
            for type in Self.supportedTypes {
                if provider.hasItemConformingToTypeIdentifier(type.identifier) {
                    group.enter()
                    provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                        defer { group.leave() }

                        guard let url = url else { return }

                        // Copy to session directory, preserving original filename
                        let tempURL = sessionDirectory.appendingPathComponent(url.lastPathComponent)
                        try? FileManager.default.copyItem(at: url, to: tempURL)
                        // Appended on the main queue: these handlers run
                        // concurrently, and an array is not a lock.
                        DispatchQueue.main.async { fileURLs.append(tempURL) }
                    }
                    break // Only load one representation per provider
                }
            }
        }

        group.notify(queue: .main) {
            guard !fileURLs.isEmpty else { return }

            appState.temporaryFiles = fileURLs
            appState.quickTaskPrefersCombine = droppedFolder
                && fileURLs.filter(MediaTypes.isImage).count > 1
            appState.temporaryTask = TaskDefinition(
                name: droppedFolder ? "Quick Task" : "Quick Optimization",
                sourceType: .localFolder(bookmark: nil)
            )
            appState.showingQuickTask = true
        }
    }

    /// The images directly inside a dropped folder, copied into the drop's
    /// session directory in reading order. Prefixed with the folder's name and
    /// position, so two folders cannot collide and natural sorting keeps each
    /// folder's order.
    nonisolated private static func copyImages(
        inFolder folder: URL, into session: URL, then deliver: ([URL]) -> Void
    ) {
        let images = (try? FrameComposition.images(inFolder: folder)) ?? []
        var copied: [URL] = []
        for (index, image) in images.enumerated() {
            let name = String(format: "%@ %05d %@", folder.lastPathComponent, index, image.lastPathComponent)
            let destination = session.appendingPathComponent(name)
            if (try? FileManager.default.copyItem(at: image, to: destination)) != nil {
                copied.append(destination)
            }
        }
        deliver(copied)
    }

    // MARK: - File Validation

    /// Allowed file extensions for an opened file: the shared list. WebP and
    /// AVIF were missing, so opening one with Sami silently did nothing.
    private static let allowedExtensions: Set<String> = MediaTypes.acceptedExtensions

    /// Maximum file size for open/drop handling (2 GB)
    private static let maxFileSize: Int64 = 2_000_000_000

    /// Validate that a URL points to a supported, reasonably-sized regular file
    private func isValidMediaFile(_ url: URL) -> Bool {
        // Check it's a file, not a directory
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            return false
        }

        // Check file extension against allowlist
        guard Self.allowedExtensions.contains(url.pathExtension.lowercased()) else {
            return false
        }

        // Check file size
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let fileSize = attrs[.size] as? Int64,
           fileSize > Self.maxFileSize {
            return false
        }

        return true
    }

    // MARK: - Open With Handling

    /// Everything one delivery brought.
    private func apply(_ delivery: HandoffReceiver.Delivery) {
        // Copied into a session directory for the same reason a drop is: the
        // originals are reachable only while the grant that came with the open
        // is held, and a quick task outlives that.
        let sessionDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sami_open_\(UUID().uuidString)")
        try? FileManager.default.createDirectory(
            at: sessionDirectory, withIntermediateDirectories: true)

        var copied: [URL] = []
        for url in delivery.media {
            let destination = sessionDirectory.appendingPathComponent(url.lastPathComponent)
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            try? FileManager.default.copyItem(at: url, to: destination)
            guard isValidMediaFile(destination) else {
                try? FileManager.default.removeItem(at: destination)
                continue
            }
            copied.append(destination)
        }

        guard !copied.isEmpty else {
            try? FileManager.default.removeItem(at: sessionDirectory)
            return
        }

        appState.temporaryFiles = copied
        appState.quickTaskPrefersCombine = false
        appState.temporaryTask = TaskDefinition(
            name: taskName(for: delivery.request),
            sourceType: .localFolder(bookmark: nil)
        )
        appState.showingQuickTask = true
    }

    /// What to call the task, so its origin is visible rather than implied.
    private func taskName(for request: Handoff?) -> String {
        guard let request else { return "Quick Optimization" }
        let verb: String
        switch request.intent {
        case .compress: verb = "Compress"
        case .convert: verb = "Convert"
        case .ask: verb = "Optimize"
        }
        if let preset = request.preset, !preset.isEmpty {
            return "\(verb) — \(preset) (from \(request.origin))"
        }
        return "\(verb) (from \(request.origin))"
    }
}

/// Status bar shown during optimization (used as overlay in task list)
struct OptimizationStatusBar: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        HStack(spacing: 12) {
            ProgressView(value: appState.optimizationProgress.overall.progress)
                .progressViewStyle(.linear)
                .frame(maxWidth: 200)

            if let current = appState.currentOptimizationAsset {
                Text(current)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Text("\(appState.optimizationProgress.overall.completedItems)/\(appState.optimizationProgress.overall.totalItems)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

#Preview {
    MainTabView()
        .environment(AppState())
}
