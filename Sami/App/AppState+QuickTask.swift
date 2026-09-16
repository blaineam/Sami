import Foundation

extension AppState {

    /// Files larger than this are left out of a quick task (2 GB).
    static let quickTaskMaxFileSize: Int64 = 2_000_000_000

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

            let destination = session.appendingPathComponent(url.lastPathComponent)
            try? FileManager.default.copyItem(at: url, to: destination)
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
              MediaTypes.acceptedExtensions.contains(url.pathExtension.lowercased())
        else { return false }
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int64,
           size > quickTaskMaxFileSize {
            return false
        }
        return true
    }
}
