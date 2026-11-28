import Foundation

extension AppState {

    /// Files larger than this are left out of a quick task (2 GB), unless they
    /// are video, which is encoded straight from disk.
    nonisolated static let quickTaskMaxFileSize: Int64 = 2_000_000_000

    /// Opens the quick-task panel on copies of `urls`.
    ///
    /// Copied into a session directory for the same reason a drop is: the
    /// originals are reachable only while the grant that came with them is
    /// held, and a quick task outlives that. A folder contributes the images
    /// directly inside it, in reading order, and a folder of images opens on
    /// Combine — the reason to hand Sami a folder of pictures is nearly always
    /// to make one file of them.
    ///
    /// - Returns: whether anything usable was found. Nothing opens otherwise.
    @discardableResult
    func beginQuickTask(copying urls: [URL], named name: String) -> Bool {
        let session = FileManager.default.temporaryDirectory
            .appendingPathComponent("sami_open_\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)

        var copied: [URL] = []
        var sawFolder = false
        for url in urls {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }

            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }

            if isDirectory.boolValue {
                sawFolder = true
                let images = (try? FrameComposition.images(inFolder: url)) ?? []
                for (index, image) in images.enumerated() {
                    let name = String(format: "%@ %05d %@",
                                      url.lastPathComponent, index, image.lastPathComponent)
                    let destination = session.appendingPathComponent(name)
                    if (try? FileManager.default.copyItem(at: image, to: destination)) != nil {
                        copied.append(destination)
                    }
                }
                continue
            }

            // Two deliveries can name a file alike.
            let destination = Self.unusedURL(for: session.appendingPathComponent(url.lastPathComponent))
            Self.coordinatedCopy(from: url, to: destination)
            guard Self.isQuickTaskFile(destination) else {
                try? FileManager.default.removeItem(at: destination)
                continue
            }
            copied.append(destination)
        }

        guard !copied.isEmpty else {
            try? FileManager.default.removeItem(at: session)
            return false
        }

        temporaryFiles = copied
        quickTaskPrefersCombine = sawFolder && copied.filter(MediaTypes.isImage).count > 1
        temporaryTask = TaskDefinition(name: name, sourceType: .localFolder(bookmark: nil))
        showingQuickTask = true
        return true
    }

    /// A regular file of a type Sami reads, and not unreasonably large.
    static func isQuickTaskFile(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue,
              MediaTypes.isAccepted(url)
        else { return false }
        if !MediaTypes.isVideo(url),
           let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int64,
           size > quickTaskMaxFileSize {
            return false
        }
        return true
    }

    /// A coordinated copy, so that a file a provider has not downloaded yet —
    /// iCloud Drive, a file server — is fetched rather than found missing.
    private static func coordinatedCopy(from source: URL, to destination: URL) {
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(
            readingItemAt: source, options: [.withoutChanges], error: &coordinationError
        ) { readable in
            try? FileManager.default.copyItem(at: readable, to: destination)
        }
    }

    private static func unusedURL(for url: URL) -> URL {
        var candidate = url
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url.deletingLastPathComponent()
                .appendingPathComponent("\(url.deletingPathExtension().lastPathComponent) \(number)")
                .appendingPathExtension(url.pathExtension)
            number += 1
        }
        return candidate
    }

    // MARK: - Shared from other apps

    /// Opens a quick task on whatever the share extension has left.
    ///
    /// Left where it is while a quick task is open: adding to a task that may
    /// be running, or replacing one with unsaved results, would lose work. It
    /// is picked up when that one closes.
    func importSharedItems(from inbox: ShareInbox? = ShareInbox.shared) {
        guard let inbox, !showingQuickTask else { return }
        let batches = inbox.pendingBatches()
        guard !batches.isEmpty else { return }
        let opened = beginQuickTask(
            copying: batches.flatMap(\.files), named: String(localized: "Shared with Sami"))
        // The task has its own copies, and a batch nothing could be made of
        // would only fail again.
        batches.forEach(inbox.remove)
        if !opened {
            showError(String(localized: "Sami can't optimize what was shared."))
        }
    }
}
