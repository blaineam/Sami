import Foundation

/// Watches a folder for changes using DispatchSource file system events.
///
/// We deliberately use DispatchSource (kqueue on macOS, the iOS-supported subset on iOS)
/// instead of FSEvents because:
///   1. It works on both macOS and iOS.
///   2. It avoids the FSEvents daemon permission requirement (which doesn't exist on iOS).
///   3. It's easier to scope to a single folder than managing an FSEventStream.
///
/// Limitation: DispatchSource only reports events on the exact file descriptor we watch.
/// For recursive watching we open one watcher per subdirectory, rebuilt whenever contents
/// change. This is more expensive than FSEvents but is reliable and sandbox-friendly.
actor FolderWatcher {
    struct ChangeBatch: Sendable {
        let folderURL: URL
        let detectedAt: Date
    }

    private let rootURL: URL
    private let debounceInterval: TimeInterval
    private let onChange: @Sendable (ChangeBatch) async -> Void

    private var sources: [String: DispatchSourceFileSystemObject] = [:]
    private var debounceTask: Task<Void, Never>?
    private var isRunning = false
    private var lastFiredAt: Date?

    init(
        rootURL: URL,
        debounceInterval: TimeInterval,
        onChange: @escaping @Sendable (ChangeBatch) async -> Void
    ) {
        self.rootURL = rootURL
        self.debounceInterval = max(1, debounceInterval)
        self.onChange = onChange
    }

    /// Start watching. Safe to call more than once — redundant calls are ignored.
    func start() {
        guard !isRunning else { return }
        isRunning = true
        installWatcher(for: rootURL)
        installRecursive(at: rootURL)
    }

    /// Stop watching and release all file descriptors.
    func stop() {
        guard isRunning else { return }
        isRunning = false
        debounceTask?.cancel()
        debounceTask = nil
        // Cancelling a source runs its cancel handler, which is what closes the
        // descriptor — the one place it is closed. stop() used to close every
        // descriptor itself as well, so each was closed TWICE: once here and
        // again, asynchronously, by the cancel handler. By the second close the
        // number had often been handed out again — to whatever file the app
        // opened next — and the stale close pulled that file out from under it
        // (FolderWatcherTests.stopSilences: the write right after stop() lost
        // its descriptor).
        for source in sources.values {
            source.cancel()
        }
        sources.removeAll()
    }

    // MARK: - Private

    private func installRecursive(at url: URL) {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return
        }

        while let nextURL = enumerator.nextObject() as? URL {
            let isDir = (try? nextURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                // Same rule as the scan (see ProtectedLocations). Desktop/Documents/Downloads ARE
                // watched — they're legitimate targets. What's refused is managed state: watching
                // every folder inside the Apple Music library or ~/Library would burn descriptors
                // on a database that Sami must never rewrite anyway.
                if ProtectedLocations.shouldSkip(nextURL, scanRoot: url) {
                    enumerator.skipDescendants()
                    continue
                }
                installWatcher(for: nextURL)
            }
        }
    }

    private func installWatcher(for url: URL) {
        let path = url.path
        if sources[path] != nil { return }

        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend],
            queue: DispatchQueue.global(qos: .utility)
        )

        source.setEventHandler { [weak self] in
            Task { [weak self] in
                await self?.handleEvent(path: path)
            }
        }

        source.setCancelHandler {
            close(fd)
        }

        sources[path] = source
        source.resume()
    }

    private func handleEvent(path: String) {
        guard isRunning else { return }

        // Debounce: coalesce bursts of events into a single callback. Filesystem writes
        // often produce many events in rapid succession (tmp-write → rename → extend).
        debounceTask?.cancel()
        let interval = debounceInterval
        let url = rootURL
        debounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            await self.fireBatch(url: url)
        }
    }

    private func fireBatch(url: URL) async {
        // A debounce already past its cancellation check when stop() ran must
        // not re-install watchers on a stopped watcher, or report.
        guard isRunning else { return }
        let now = Date()
        lastFiredAt = now
        // Rescan topology: a subdirectory may have been created. This is cheap relative to
        // the optimization work that follows.
        installRecursive(at: rootURL)
        await onChange(ChangeBatch(folderURL: url, detectedAt: now))
    }

    deinit {
        // Explicitly tear down sources — actor isolation makes a clean stop() call safer,
        // but this guards against leaks if the owner forgets.
        // The cancel handlers close the descriptors (see stop()).
        for source in sources.values {
            source.cancel()
        }
    }
}
