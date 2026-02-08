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

    /// Supported media types for drag & drop
    private static let supportedTypes: [UTType] = [
        .image, .movie, .video, .mpeg4Movie, .quickTimeMovie,
        .jpeg, .png, .heic, .gif, .rawImage, .tiff, .bmp,
        .pdf
    ]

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
                    print("🎯 iOS background tap at: \(location)")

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
            handleOpenURL(url)
        }
        .onAppear {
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
            print("⚠️ Failed to migrate stats: \(error)")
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

        for provider in providers {
            for type in Self.supportedTypes {
                if provider.hasItemConformingToTypeIdentifier(type.identifier) {
                    group.enter()
                    provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                        defer { group.leave() }

                        guard let url = url else { return }

                        // Copy to session directory, preserving original filename
                        let tempURL = sessionDirectory.appendingPathComponent(url.lastPathComponent)
                        try? FileManager.default.copyItem(at: url, to: tempURL)
                        fileURLs.append(tempURL)
                    }
                    break // Only load one representation per provider
                }
            }
        }

        group.notify(queue: .main) {
            guard !fileURLs.isEmpty else { return }

            appState.temporaryFiles = fileURLs
            appState.temporaryTask = TaskDefinition(
                name: "Quick Optimization",
                sourceType: .localFolder(bookmark: nil)
            )
            appState.showingQuickTask = true
        }
    }

    // MARK: - Open With Handling

    private func handleOpenURL(_ url: URL) {
        // Create unique temp directory to preserve filename
        let sessionDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sami_open_\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: sessionDirectory, withIntermediateDirectories: true)

        let tempURL = sessionDirectory.appendingPathComponent(url.lastPathComponent)

        // Copy file to accessible location if needed
        if url.startAccessingSecurityScopedResource() {
            defer { url.stopAccessingSecurityScopedResource() }
            try? FileManager.default.copyItem(at: url, to: tempURL)
        } else {
            try? FileManager.default.copyItem(at: url, to: tempURL)
        }

        appState.temporaryFiles = [tempURL]
        appState.temporaryTask = TaskDefinition(
            name: "Quick Optimization",
            sourceType: .localFolder(bookmark: nil)
        )
        appState.showingQuickTask = true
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
