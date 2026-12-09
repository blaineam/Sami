import Foundation
import Photos
import UniformTypeIdentifiers

/// One restorable thing found on a backup destination.
///
/// Either an asset Sami archived — a manifest and the files it lists — or a
/// plain photo or video with no manifest: an older Sami backup, a folder
/// task's backup, or anything else someone put there.
nonisolated struct ArchiveItem: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable {
        case photo
        case livePhoto
        case video
    }

    /// The manifest's path, or the media file's.
    let id: String
    let folder: URL
    let displayName: String
    let date: Date?
    let kind: Kind
    let size: Int64
    /// Something small to draw in a grid.
    let thumbnailURL: URL
    /// The picture to show large: the original photo, or a video.
    let primaryURL: URL
    /// A Live Photo's motion, or a video.
    let videoURL: URL?
    let manifest: ArchiveManifest?

    var isRAW: Bool { manifest?.file(.alternatePhoto) != nil || ArchiveCatalog.isRAW(primaryURL) }
    var hasEdits: Bool { manifest?.hasEdits ?? false }

    static func == (lhs: ArchiveItem, rhs: ArchiveItem) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

// MARK: - Finding items

nonisolated enum ArchiveCatalog {
    /// Every item under `root`, newest first.
    ///
    /// `progress` is told how many files have been looked at, because a big
    /// archive on a network share takes a while to walk.
    static func scan(
        root: URL, progress: @Sendable (Int) -> Void = { _ in }
    ) throws -> [ArchiveItem] {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .creationDateKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            throw ArchiveError.destinationUnavailable(root.lastPathComponent)
        }

        var byFolder: [URL: [URL]] = [:]
        var seen = 0
        for case let url as URL in enumerator {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else {
                continue
            }
            byFolder[url.deletingLastPathComponent(), default: []].append(url)
            seen += 1
            if seen % 200 == 0 { progress(seen) }
        }
        progress(seen)

        var items: [ArchiveItem] = []
        for (folder, files) in byFolder {
            items.append(contentsOf: folderItems(in: folder, files: files))
        }
        return items.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    private static func folderItems(in folder: URL, files: [URL]) -> [ArchiveItem] {
        var items: [ArchiveItem] = []
        var claimed = Set<String>()

        for manifestURL in files where manifestURL.lastPathComponent.hasSuffix(ArchiveManifest.fileSuffix) {
            guard let data = try? Data(contentsOf: manifestURL),
                  let manifest = try? ArchiveManifest.decoder.decode(ArchiveManifest.self, from: data),
                  // Names that lead out of this folder are never followed.
                  manifest.namesArePlain
            else { continue }
            claimed.insert(manifestURL.lastPathComponent)
            manifest.files.forEach { claimed.insert($0.name) }
            if let thumbnail = manifest.thumbnail { claimed.insert(thumbnail) }

            guard let primary = manifest.file(.photo) ?? manifest.file(.video)
                ?? manifest.file(.alternatePhoto) else { continue }
            let video = manifest.file(.pairedVideo) ?? manifest.file(.video)
            let primaryURL = folder.appendingPathComponent(primary.name)
            items.append(ArchiveItem(
                id: manifestURL.path,
                folder: folder,
                displayName: primary.originalFilename,
                date: manifest.creationDate,
                kind: ArchiveItem.Kind(rawValue: manifest.kind.rawValue) ?? .photo,
                size: manifest.totalSize,
                thumbnailURL: manifest.thumbnail.map { folder.appendingPathComponent($0) } ?? primaryURL,
                primaryURL: primaryURL,
                videoURL: video.map { folder.appendingPathComponent($0.name) },
                manifest: manifest))
        }

        // Plain media with no manifest. A photo and a .mov sharing a name are
        // treated as the two halves of a Live Photo, as the camera saves them.
        let loose = files.filter { !claimed.contains($0.lastPathComponent) && isMedia($0) }
        let byStem = Dictionary(grouping: loose) {
            $0.deletingPathExtension().lastPathComponent.lowercased()
        }
        for (_, group) in byStem {
            let stills = group.filter { !isVideo($0) }
            let videos = group.filter(isVideo)
            if stills.count == 1, videos.count == 1 {
                items.append(looseItem(stills[0], video: videos[0], folder: folder))
            } else {
                for url in group {
                    items.append(looseItem(url, video: isVideo(url) ? url : nil, folder: folder))
                }
            }
        }
        return items
    }

    private static func looseItem(_ url: URL, video: URL?, folder: URL) -> ArchiveItem {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey])
        let videoSize = video.flatMap { $0 == url ? nil : try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } ?? 0
        let kind: ArchiveItem.Kind = isVideo(url) ? .video : (video != nil ? .livePhoto : .photo)
        return ArchiveItem(
            id: url.path,
            folder: folder,
            displayName: url.lastPathComponent,
            date: dateFromPath(url) ?? values?.creationDate,
            kind: kind,
            size: Int64((values?.fileSize ?? 0) + videoSize),
            thumbnailURL: url,
            primaryURL: url,
            videoURL: video,
            manifest: nil)
    }

    /// Sami's backups sit in YYYY/MM/DD folders; that date beats the file's
    /// own, which is when the backup was written.
    private static func dateFromPath(_ url: URL) -> Date? {
        let parts = url.deletingLastPathComponent().pathComponents.suffix(3).compactMap { Int($0) }
        guard parts.count == 3, (1900...3000).contains(parts[0]),
              (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    static func isMedia(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image) || type.conforms(to: .movie)
    }

    static func isVideo(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) == true
    }

    static func isRAW(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .rawImage) == true
    }
}

// MARK: - Putting items back

nonisolated enum ArchiveRestorer {
    struct Result: Sendable {
        /// The restored asset.
        let localIdentifier: String
        /// Edits were asked for and could not be applied; the original was
        /// restored without them.
        let editsDropped: Bool
    }

    /// Where an item's original is now, if it is still in the library — in
    /// the Deletion Queue, typically, not yet deleted.
    static func originalInLibrary(for item: ArchiveItem) -> PHAsset? {
        guard let original = item.manifest?.original else { return nil }
        if let asset = PhotosService.assets(withIdentifiers: [original.localIdentifier]).first {
            return asset
        }
        if let cloud = original.cloudIdentifier,
           let local = CloudIdentifiers.localIdentifier(forCloud: cloud) {
            return PhotosService.assets(withIdentifiers: [local]).first
        }
        return nil
    }

    /// The compressed copy that replaced it, if it is in the library.
    static func replacementInLibrary(for item: ArchiveItem) -> PHAsset? {
        guard let replacement = item.manifest?.replacement else { return nil }
        if let asset = PhotosService.assets(withIdentifiers: [replacement.localIdentifier]).first {
            return asset
        }
        if let cloud = replacement.cloudIdentifier,
           let local = CloudIdentifiers.localIdentifier(forCloud: cloud) {
            return PhotosService.assets(withIdentifiers: [local]).first
        }
        return nil
    }

    /// Adds the item back to the library as it was archived.
    ///
    /// Every file is first copied off the destination and checked against
    /// the checksum written when it was archived, so a backup that has
    /// changed since is refused rather than restored.
    @concurrent
    static func restore(_ item: ArchiveItem, includeEdits: Bool) async throws -> Result {
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("SamiRestore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        let photos = PhotosService()
        guard let manifest = item.manifest else {
            return Result(
                localIdentifier: try await restoreLoose(item, staging: staging, photos: photos),
                editsDropped: false)
        }

        let metadata = PhotosService.LibraryMetadata(
            creationDate: manifest.creationDate,
            location: manifest.location?.clLocation,
            isFavorite: manifest.isFavorite,
            isHidden: manifest.isHidden)
        let albums = AlbumSnapshot.collections(for: manifest.albums)

        // The audio resource of a video is rebuilt by the library; adding it
        // back is refused, so only what a creation request accepts goes in.
        let originalRoles: [ArchiveManifest.Role] = [.photo, .alternatePhoto, .pairedVideo, .video]
        let editRoles: [ArchiveManifest.Role] = [.editedPhoto, .editedVideo, .editedPairedVideo, .adjustments]

        func staged(_ roles: [ArchiveManifest.Role]) async throws -> [PhotosService.NewResource] {
            var resources: [PhotosService.NewResource] = []
            for role in roles {
                guard let file = manifest.file(role) else { continue }
                guard ArchiveManifest.isPlainFileName(file.name) else {
                    throw ArchiveError.missingFile(file.name)
                }
                let source = item.folder.appendingPathComponent(file.name)
                guard FileManager.default.fileExists(atPath: source.path) else {
                    throw ArchiveError.missingFile(file.name)
                }
                let local = staging.appendingPathComponent(UUID().uuidString)
                    .appendingPathExtension(source.pathExtension)
                try await copyFromBackup(source, to: local, expectedSHA256: file.sha256)
                resources.append(.init(
                    type: role.resourceType, url: local, originalFilename: file.originalFilename))
            }
            return resources
        }

        let originals = try await staged(originalRoles)
        guard !originals.isEmpty else { throw ArchiveError.nothingToArchive }

        if includeEdits && manifest.hasEdits {
            let edits = try await staged(editRoles)
            do {
                let identifier = try await photos.createAsset(
                    resources: originals + edits, metadata: metadata,
                    albums: albums, moveFiles: false)
                return Result(localIdentifier: identifier, editsDropped: false)
            } catch {
                // Edits from another app or an older Photos can be refused.
                // The original still goes back.
            }
            let identifier = try await photos.createAsset(
                resources: originals, metadata: metadata, albums: albums, moveFiles: false)
            return Result(localIdentifier: identifier, editsDropped: true)
        }

        let identifier = try await photos.createAsset(
            resources: originals, metadata: metadata, albums: albums, moveFiles: false)
        return Result(localIdentifier: identifier, editsDropped: false)
    }

    /// Copies one backed-up file off the destination and checks it.
    ///
    /// A File Provider backup (Enter Space, Dropbox, …) can hold the file as
    /// a dataless placeholder; it is materialized explicitly first, with a
    /// bounded, reported failure, rather than leaving the read to stall.
    static func copyFromBackup(
        _ source: URL, to local: URL, expectedSHA256: String? = nil,
        materialize: @Sendable (URL) async throws -> Void = { try await RemoteFileCoordinator().materialize($0) }
    ) async throws {
        try await materialize(source)
        try await VerifiedCopy.copy(from: source, to: local, expectedSHA256: expectedSHA256)
    }

    /// A file with no manifest: nothing to check it against and no metadata
    /// beyond what is inside it, which the library reads for itself.
    private static func restoreLoose(
        _ item: ArchiveItem, staging: URL, photos: PhotosService
    ) async throws -> String {
        var resources: [PhotosService.NewResource] = []
        func stage(_ url: URL, as type: PHAssetResourceType) async throws {
            let local = staging.appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(url.pathExtension)
            try await copyFromBackup(url, to: local)
            resources.append(.init(type: type, url: local, originalFilename: url.lastPathComponent))
        }
        switch item.kind {
        case .video:
            try await stage(item.primaryURL, as: .video)
        case .photo:
            try await stage(item.primaryURL, as: .photo)
        case .livePhoto:
            try await stage(item.primaryURL, as: .photo)
            if let video = item.videoURL { try await stage(video, as: .pairedVideo) }
        }
        return try await photos.createAsset(
            resources: resources,
            metadata: PhotosService.LibraryMetadata(
                creationDate: nil, location: nil, isFavorite: false, isHidden: false),
            albums: [], moveFiles: false)
    }
}
