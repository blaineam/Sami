import SwiftUI
import SwiftData
import MillerSuite

#if os(iOS)
import BackgroundTasks
#elseif os(macOS)
import AppKit
#endif

@main
struct SamiApp: App {
    @State private var appState = SamiApp.makeAppState()

    /// The app's state. A UI-test launch first clears the last launch's state
    /// and saves its scenario's tasks, so AppState loads those.
    private static func makeAppState() -> AppState {
        #if DEBUG
        if SamiUITestMode.isActive { SamiUITestMode.prepareLaunch() }
        #endif
        return AppState()
    }

    #if os(macOS)
    // App delegate is only needed on macOS — we use it for
    // `applicationShouldTerminateAfterLastWindowClosed`. Wiring it through
    // `@NSApplicationDelegateAdaptor` lets SwiftUI own the lifecycle while still
    // giving us a hook into the AppKit lifecycle events we actually need.
    @NSApplicationDelegateAdaptor(SamiAppDelegate.self) private var appDelegate
    #endif

    var sharedModelContainer: ModelContainer = {
        let schema = Schema([
            OptimizedAssetRecord.self,
            TaskRunRecord.self,
        ])
        // A UI-test launch keeps its run history in memory. The run history is local only: the app now carries an iCloud
        // container (the Miller Suite entitlement), and without an explicit choice SwiftData would try to mirror this store
        // into it, which fails at launch ("CloudKit integration requires that all attributes be optional").
        let modelConfiguration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: SamiUITestMode.isActive, cloudKitDatabase: .none)

        do {
            return try ModelContainer(for: schema, configurations: [modelConfiguration])
        } catch {
            fatalError("Could not create ModelContainer: \(error)")
        }
    }()

    init() {
        #if os(iOS)
        registerBackgroundTasks()
        #endif

        // Track app launch for review prompts
        AppStoreRatingManager.shared.incrementLaunchCount()
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if SamiScreenshotMode.isActive, SamiScreenshotMode.scene == "paywall" {
                    SamiPaywallSheet()
                } else {
                    MainTabView()
                        .suiteOffer(PlansOffer.center) { SamiPaywallSheet() }
                }
            }
                .environment(appState)
                .task {
                    // Miller Suite: read the entitlement and listen for purchases.
                    SamiSuite.shared.start()
                    await MainActor.run {
                        // Runs, the schedule, and notification taps — before
                        // anything below can start a run.
                        appState.installExecution(modelContainer: sharedModelContainer)
                        NotificationRouter.shared.install(appState: appState)
                        // Restore watchers and apply the user's presence preferences.
                        // Order matters: install watchers first (cheap if empty) so
                        // the delegate's shouldTerminate check sees the live state
                        // when the user immediately closes the window.
                        appState.syncWatchedFolders()
                        appState.applyActivationPolicy()
                        // Mirror shortcut-initiated job activity (continued-
                        // processing encodes, staged one-offs) into the task list.
                        appState.startObservingShortcutJobActivity()
                        #if DEBUG
                        if SamiUITestMode.isActive {
                            SamiUITestMode.seedRecords(in: sharedModelContainer, tasks: appState.taskDefinitions)
                        }
                        #endif
                        // Launch audit (QA round 2, bug 3c): remove staging
                        // folders whose job no longer exists and intent temp
                        // dirs stranded by a killed Shortcuts run.
                        StagedJobJanitor.sweep(knownJobIDs: Set(appState.taskDefinitions.map(\.id)))
                        #if os(macOS)
                        SamiAppDelegate.shared?.appState = appState
                        // Reopen the folder shared with the downloader and
                        // re-announce it. Both halves matter on every launch:
                        // the security scope is per-process, and the
                        // announcement lives in a container that can be reset
                        // out from under a perfectly good bookmark.
                        if !SamiUITestMode.isActive {
                            SharedDownloadFolder.shared.restore()
                        }
                        #endif
                    }
                    #if DEBUG
                    await SamiQAHooks.runIfRequested(appState: appState)
                    #endif
                }
        }
        .modelContainer(sharedModelContainer)

        #if os(macOS)
        // The Flash player is a window of its own: a game wants to be resized
        // and played beside other things, not held in a sheet over the main
        // window.
        Window("Flash Player", id: "swf-player") {
            SWFPlayerView()
                .environment(appState)
                .frame(minWidth: 640, maxWidth: .infinity, minHeight: 520, maxHeight: .infinity)
        }
        .defaultSize(width: 1000, height: 760)

        // Its own window rather than a sheet: tagging a pile of files is a
        // session, not an interruption. It wants to stay open beside the
        // Finder window the files are being dragged from, and to be resized to
        // fit a grid.
        Window("Tag Editor", id: "tag-editor") {
            TagEditorView()
                .environment(appState)
                // maxima as well as minima: a `minHeight` alone lets the view
                // settle at its ideal size and sit centred in a window that is
                // taller than it asked for.
                .frame(
                    minWidth: 880, maxWidth: .infinity,
                    minHeight: 560, maxHeight: .infinity)
        }
        .modelContainer(sharedModelContainer)
        .defaultSize(width: 1100, height: 720)

        Window("Preview", id: "preview") {
            if let asset = appState.previewAsset {
                OptimizationPreviewView(asset: asset)
                    .environment(appState)
            } else {
                ContentUnavailableView(
                    "No Preview Selected",
                    systemImage: "eye.slash",
                    description: Text("Select an asset from a task to preview optimization.")
                )
            }
        }
        .modelContainer(sharedModelContainer)

        // Menu bar extra — visibility decided once at launch to avoid feedback loops
        // through `@Observable` settings.
        //
        // Icon: `SamiShark` is a custom SF Symbol asset (see SamiShark.symbolset).
        // macOS treats symbol-set assets differently from imageset assets — they're
        // rendered through the SF Symbols engine which handles template rendering,
        // weight, and menu bar sizing correctly out of the box. Regular imageset
        // SVGs had flaky template-rendering-intent across macOS versions and showed
        // up blank in the menu bar.
        MenuBarExtra(
            isInserted: .constant(SamiApp.menuBarEnabledAtLaunch)
        ) {
            SamiMenuBarContent()
                .environment(appState)
        } label: {
            SamiMenuBarIcon()
                .environment(appState)
        }

        // Standard macOS Settings scene. This populates the default "Sami › Settings…"
        // menu item and hooks up ⌘, — without this, the Settings view was unreachable
        // from the app menu even though it existed as a sheet.
        Settings {
            SettingsView()
                .environment(appState)
                .frame(minWidth: 600, minHeight: 500)
        }
        .modelContainer(sharedModelContainer)
        #endif
    }

    #if os(macOS)
    /// Cached at launch so the scene graph doesn't depend on a mutable binding.
    nonisolated(unsafe) static var menuBarEnabledAtLaunch: Bool = {
        #if DEBUG
        // Off in a UI-test launch unless a test asks for it.
        if SamiUITestMode.isActive { return SamiUITestMode.showsMenuBar }
        #endif
        return OptimizationSettings.readShowMenuBarExtraAtLaunch()
    }()
    #endif

    #if os(iOS)
    private func registerBackgroundTasks() {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: BackgroundRunner.identifier,
            using: nil
        ) { task in
            self.handleBackgroundOptimization(task: task as! BGProcessingTask)
        }

        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: "com.blainemiller.sami.refresh",
            using: nil
        ) { task in
            self.handleAppRefresh(task: task as! BGAppRefreshTask)
        }
    }

    private func handleBackgroundOptimization(task: BGProcessingTask) {
        Task { @MainActor in
            // A background launch may never build the window, so nothing in
            // its `.task` has run. Install what the run needs here.
            appState.installExecution(modelContainer: sharedModelContainer)
            NotificationRouter.shared.install(appState: appState)
            BackgroundRunner.handle(task, appState: appState)
        }
    }

    private func handleAppRefresh(task: BGAppRefreshTask) {
        task.expirationHandler = {
            task.setTaskCompleted(success: false)
        }

        Task {
            // Quick refresh to update asset counts
            task.setTaskCompleted(success: true)
            scheduleAppRefresh()
        }
    }

    func scheduleAppRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: "com.blainemiller.sami.refresh")
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60) // 15 minutes

        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            #if DEBUG
            print("Failed to schedule app refresh: \(error)")
            #endif
        }
    }
    #endif
}

// MARK: - macOS App Delegate

#if os(macOS)

/// AppKit bridge for the bits of lifecycle SwiftUI doesn't expose directly:
/// - `applicationShouldTerminateAfterLastWindowClosed` so the app can outlive the
///   window when the user has background work pending.
/// - `applicationShouldHandleReopen` so clicking the Dock icon (or re-launching from
///   Finder while already running) brings the main window back.
final class SamiAppDelegate: NSObject, NSApplicationDelegate {
    /// Singleton accessor. SwiftUI constructs this via `@NSApplicationDelegateAdaptor`;
    /// we stash the instance at init so `SamiApp.body` can hand over the AppState.
    static private(set) var shared: SamiAppDelegate?

    /// Populated once AppState is ready (see SamiApp.body's `.task`). Before that,
    /// the lifecycle decisions default to the AppKit standard (quit on last close).
    var appState: AppState?

    /// Files another application opened in Sami.
    ///
    /// Lives here rather than on a view because **this** is where macOS
    /// delivers them. An app with an `NSApplicationDelegate` receives opened
    /// documents through `application(_:open:)`; SwiftUI's `.onOpenURL` is for
    /// URL schemes and universal links and never sees them. Wiring the
    /// hand-off to `onOpenURL` looked right, compiled, passed its unit tests,
    /// and did nothing at all when a file was actually opened.
    let handoff = HandoffReceiver()

    /// Set by the view once it can act on a delivery.
    ///
    /// A delivery can arrive before any window exists — opening a document is
    /// one of the ways an app gets launched — so it is held until something is
    /// listening rather than dropped.
    var pendingDelivery: HandoffReceiver.Delivery?

    override init() {
        super.init()
        Self.shared = self
        handoff.onDelivery = { [weak self] delivery in
            guard let self else { return }
            if let onDelivery { onDelivery(delivery) } else { pendingDelivery = delivery }
        }
    }

    /// Where the view registers, and collects anything that arrived first.
    var onDelivery: ((HandoffReceiver.Delivery) -> Void)? {
        didSet {
            guard let onDelivery, let pending = pendingDelivery else { return }
            pendingDelivery = nil
            onDelivery(pending)
        }
    }

    /// Documents opened in Sami — from the Finder, from another application,
    /// or as the launch that started it.
    /// App Store screenshots: one window, one size, centred.
    ///
    /// The Mac frame the shots are set into is a fixed 2080×1400 raw window
    /// (2× of 1040×700), so the window is put at that size rather than
    /// wherever it happened to be left. Nothing else about the app changes;
    /// this only runs under the gated screenshot flag.
    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if SamiUITestMode.isActive {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.openUITestMainWindowIfMissing()
            }
        }
        #endif
        guard SamiScreenshotMode.isActive else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard let window = NSApplication.shared.windows.first(where: \.isVisible) else { return }
            window.setContentSize(NSSize(width: 1040, height: 700))
            window.center()
        }
    }

    #if DEBUG
    /// A UI-test launch: the runner ends each launch abruptly, so nothing of
    /// the last one's windows is restored, and the app is never ended for
    /// being momentarily without a window.
    func applicationWillFinishLaunching(_ notification: Notification) {
        guard SamiUITestMode.isActive else { return }
        ProcessInfo.processInfo.disableAutomaticTermination("UI tests")
        ProcessInfo.processInfo.disableSuddenTermination()
        // The main window, once it appears, at one roomy size: every sheet
        // and overlay the tests open fits without scrolling the window.
        // Top-left of the screen rather than centred: the middle of the
        // screen is where macOS puts its own alerts (a UserNotificationCenter
        // dialog left there sits over a centred window, and every click the
        // tests aim under it is refused as "not hittable").
        uiTestWindowObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let window = note.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                window.setContentSize(NSSize(width: 1280, height: 960))
                if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
                    window.setFrameTopLeftPoint(NSPoint(x: visible.minX, y: visible.maxY))
                } else {
                    window.center()
                }
                if let observer = self?.uiTestWindowObserver {
                    NotificationCenter.default.removeObserver(observer)
                    self?.uiTestWindowObserver = nil
                }
            }
        }
    }

    private var uiTestWindowObserver: NSObjectProtocol?

    /// A UI-test launch on macOS 27 can come up with no main window at all:
    /// AppKit restores nothing and SwiftUI opens nothing. Open it the way
    /// File ▸ New Window does, a few times over if the menu is not built yet.
    func openUITestMainWindowIfMissing(attempt: Int = 0) {
        guard SamiUITestMode.isActive, attempt < 20 else { return }
        let hasWindow = NSApp.windows.contains { $0.isVisible && $0.canBecomeMain }
        if hasWindow { return }
        if let item = NSApp.mainMenu?.items
            .compactMap(\.submenu).first(where: { $0.items.contains { $0.title == "New Window" } })?
            .items.first(where: { $0.title == "New Window" }),
           let menu = item.menu {
            menu.performActionForItem(at: menu.index(of: item))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.openUITestMainWindowIfMissing(attempt: attempt + 1)
        }
    }

    func application(_ app: NSApplication, shouldRestoreSecureApplicationState coder: NSCoder) -> Bool {
        !SamiUITestMode.isActive
    }
    #endif

    func application(_ application: NSApplication, open urls: [URL]) {
        // Handed over one at a time because that is what the receiver batches;
        // AppKit may deliver a single open as several calls.
        for url in urls { handoff.receive(url) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // AppKit asks after the last window closes; returning false keeps the
        // process alive. We consult AppState so the check respects live task state
        // (optimization in progress, watched folders, automations).
        guard let appState else { return true }
        // Don't terminate if the user has any reason to stay alive.
        return !MainActor.assumeIsolated { appState.shouldStayAliveWithoutWindow }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Re-clicking the Dock icon, or re-launching the app while it's already
        // running, routes through here. Returning `true` asks SwiftUI/AppKit to
        // open / un-hide the default window — exactly what the user wants.
        if !flag {
            NSApp.activate(ignoringOtherApps: true)
        }
        return true
    }
}

/// Menu bar icon label with frame-swap animation.
///
/// Critical constraint: `MenuBarExtra` installs the label through AppKit's
/// `NSStatusItem`, which captures a snapshot of the SwiftUI view tree into an
/// `NSImage` and then renders that static bitmap in the menu bar. SwiftUI-level
/// effects (`symbolEffect`, `scaleEffect`, `opacity`, etc.) change the view tree
/// but don't force AppKit to re-snapshot — the bitmap in the status item stays
/// the same. Result: the icon looks frozen even though SwiftUI is animating.
///
/// The pattern that does work (Enter Space uses it for its sync spinner): pre-
/// render a set of NSImage frames, and swap the actual `Image(nsImage:)` source
/// at each tick. Changing the image source updates the underlying NSImage object
/// the status item sees, so AppKit redraws.
///
/// Here we pre-render 12 "swim" frames combining a sinusoidal scale pulse with a
/// small horizontal drift — making the shark look like it's swimming toward you.
struct SamiMenuBarIcon: View {
    @Environment(AppState.self) private var appState
    @State private var swimFrames: [NSImage] = []
    @State private var currentFrame: Int = 0
    @State private var animationTask: Task<Void, Never>?

    /// Number of pre-rendered swim frames. 12 is enough to read as smooth at our
    /// update rate; more costs memory for no perceptual gain at this size.
    private static let totalFrames = 12

    var body: some View {
        Group {
            if appState.isOptimizing && currentFrame < swimFrames.count {
                // The NSImage path needs the same imageScale modifier as the idle
                // path or it renders at its natural 1:1 pixel size — which is
                // smaller than the SwiftUI symbol's `.large` sizing. Without this
                // the icon appeared to shrink the moment a task started.
                Image(nsImage: swimFrames[currentFrame])
                    .resizable()
                    .scaledToFit()
            } else {
                Image("SamiShark")
                    .renderingMode(.template)
                    .imageScale(.large)
            }
        }
        // Fixed frame shared by both branches so the icon never changes size
        // between idle and animating.
        .frame(width: 18, height: 18)
        .onAppear {
            if swimFrames.isEmpty {
                swimFrames = Self.generateSwimFrames(totalFrames: Self.totalFrames)
            }
            if appState.isOptimizing { startAnimation() }
        }
        .onChange(of: appState.isOptimizing) { _, running in
            if running {
                startAnimation()
            } else {
                stopAnimation()
            }
        }
        .onDisappear { stopAnimation() }
    }

    private func startAnimation() {
        guard animationTask == nil else { return }
        animationTask = Task { @MainActor in
            // ~12 Hz — one full swim cycle every second, which matches the
            // "calm shark cruising" vibe we want (not frantic).
            let nanosPerFrame: UInt64 = 1_000_000_000 / 12
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: nanosPerFrame)
                currentFrame = (currentFrame + 1) % Self.totalFrames
            }
        }
    }

    private func stopAnimation() {
        animationTask?.cancel()
        animationTask = nil
        currentFrame = 0
    }

    // MARK: - Frame Generation

    /// Pre-render `totalFrames` copies of the shark symbol at varying opacity so
    /// it reads as a stationary shimmer — the shape stays put, only the drawn
    /// alpha changes. The `fraction:` argument to `NSImage.draw(...)` writes that
    /// alpha into the frame's bitmap; because the frame stays a template image,
    /// the menu bar tints whatever alpha we baked in with the appearance color.
    ///
    /// Shape doesn't move. No scale. No offset. Just a breathing opacity curve.
    private static func generateSwimFrames(totalFrames: Int) -> [NSImage] {
        guard let source = NSImage(named: "SamiShark") else {
            return []
        }
        let frameSize = NSSize(width: 22, height: 22)

        var frames: [NSImage] = []
        for i in 0..<totalFrames {
            // Sinusoidal alpha from 0.45 at the dim trough to 1.0 at the bright
            // peak. The peak sits in the middle of the cycle so the shimmer eases
            // in and out rather than strobing.
            let t = CGFloat(i) / CGFloat(totalFrames) * .pi * 2
            let alpha = 0.725 + 0.275 * sin(t)

            let frame = NSImage(size: frameSize)
            frame.isTemplate = true

            frame.lockFocus()
            // Use draw(in:from:) with `from: .zero` so NSImage treats the source
            // as a whole (its entire extent) and scales it to fill the destination
            // rect. The previous draw(at:from:) signature was cropping a 22×22
            // top-left sub-region of the source — which for an SF Symbol whose
            // natural size is tiny meant the frame got a partial-then-scaled render.
            source.draw(
                in: NSRect(origin: .zero, size: frameSize),
                from: .zero,
                operation: .sourceOver,
                fraction: alpha
            )
            frame.unlockFocus()
            frames.append(frame)
        }
        return frames
    }
}

/// Content of the menu bar popover. Shows current state + quick actions. Kept
/// intentionally small — the main UI lives in the window.
struct SamiMenuBarContent: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        currentStatusLine

        Divider()

        Button("Open Sami") {
            NSApp.activate(ignoringOtherApps: true)
            // Bring the main window forward. If it was closed, SwiftUI re-creates it.
            for window in NSApp.windows where window.canBecomeMain {
                window.makeKeyAndOrderFront(nil)
                return
            }
            // Fallback: ask SwiftUI to restore the default scene.
            openWindow(id: "main")
        }
        .keyboardShortcut("o")

        // Task controls visible only while something is running. Pause/resume are a
        // single toggle button (the label reflects current state). Cancel is
        // destructive and explicitly confirms by role.
        if appState.isOptimizing {
            Divider()

            if isPaused {
                Button("Resume") { resumeCurrentTask() }
            } else {
                Button("Pause") { appState.pauseOptimization() }
            }

            Button("Cancel Current Task", role: .destructive) {
                appState.cancelOptimization()
            }
        }

        Divider()

        Button("Quit Sami") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    /// Status text derived from coarse-grained AppState flags only — deliberately
    /// does NOT read `optimizationProgress.overall.completedItems` etc. Those
    /// tick at 10 Hz during a run, and reading them here would rebuild the menu
    /// scene at that rate.
    ///
    /// Font is deliberately *not* set so SwiftUI uses the default menu item font.
    /// Earlier we forced `.caption` which made status text look smaller than the
    /// surrounding Open Sami / Pause / Quit buttons.
    @ViewBuilder
    private var currentStatusLine: some View {
        if appState.isOptimizing {
            if isPaused {
                Text("Paused")
                    .foregroundStyle(.secondary)
            } else {
                Text("Running a task…")
            }
        } else {
            Text("Idle")
                .foregroundStyle(.secondary)
        }
    }

    /// Paused, or about to be: the executor stops at the next item boundary.
    private var isPaused: Bool { appState.isPaused }

    private func resumeCurrentTask() {
        appState.resumeOptimization()
    }
}

#endif
