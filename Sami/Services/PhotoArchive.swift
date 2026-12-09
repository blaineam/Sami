import Foundation
import Photos
import CryptoKit
import ImageIO
import AVFoundation
import UniformTypeIdentifiers
import CoreLocation

/// Original files of a library asset, copied to a backup destination and
/// checked there before Sami changes anything in the library.
///
/// # What "verified" means here
///
/// Every file is exported from the library as stored — through
/// `PHAssetResourceManager`, never `requestImageData`, which hands back a
/// rendered image with edits applied and a RAW developed into a JPEG — and
/// hashed. It is then written beside its final name, flushed with `fsync`,
/// read back **with the cache bypassed** (`F_NOCACHE`), and hashed again. Only
/// a matching checksum lets it take its real name. The manifest is written
/// last and read back the same way, so a manifest on the destination means
/// every file it lists was there and correct when it was written.
///
/// A destination that cannot be reached, is out of space, or returns
/// different bytes throws. The caller replaces nothing when it does.
///
/// # Layout
///
/// ```
/// <destination>/2026/10/04/IMG_1234.HEIC        the original photo
/// <destination>/2026/10/04/IMG_1234.MOV         its Live Photo video
/// <destination>/2026/10/04/IMG_1234.DNG         its RAW, when shot RAW+JPEG
/// <destination>/2026/10/04/IMG_1234-edited.HEIC the edited version, if edited
/// <destination>/2026/10/04/IMG_1234.aae         the edits themselves
/// <destination>/2026/10/04/IMG_1234.sami.json   what all of the above is
/// <destination>/2026/10/04/IMG_1234.sami.jpg    a small preview for browsing
/// ```
///
/// Plain files with their own names, so the backup is usable without Sami.
nonisolated struct PhotoArchive: Sendable {
    let root: URL
    /// How a File Provider destination proves it holds a file. Replaced in tests.
    let confirmation: DestinationConfirmation

    init(root: URL, confirmation: DestinationConfirmation = .system) {
        self.root = root
        self.confirmation = confirmation
    }

    // MARK: - Reachability

    /// Proves the destination can be written and read right now, and has room.
    ///
    /// Called before a run touches anything, so an unmounted share or a full
    /// disk stops the run with nothing changed rather than failing per photo.
    func checkReachable(needingBytes bytes: Int64 = 0) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw ArchiveError.destinationUnavailable(root.lastPathComponent)
        }
        try confirmation.preflight(root)

        let probe = root.appendingPathComponent(".sami-probe-\(UUID().uuidString)")
        let payload = Data(UUID().uuidString.utf8)
        do {
            try payload.write(to: probe)
            defer { try? FileManager.default.removeItem(at: probe) }
            let readBack = try VerifiedCopy.readUncached(probe)
            guard readBack == payload else {
                throw ArchiveError.destinationUnavailable(root.lastPathComponent)
            }
        } catch let error as ArchiveError {
            throw error
        } catch {
            throw ArchiveError.destinationUnavailable(root.lastPathComponent)
        }

        if bytes > 0, let available = availableCapacity(), available < bytes {
            throw ArchiveError.notEnoughSpace(needed: bytes, available: available)
        }
    }

    private func availableCapacity() -> Int64? {
        let values = try? root.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
        ])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 {
            return important
        }
        if let plain = values?.volumeAvailableCapacity, plain > 0 {
            return Int64(plain)
        }
        // Many network shares report nothing. Unknown is not "full".
        return nil
    }

    // MARK: - Archiving

    /// Copies every original file of `asset` to the destination and verifies it.
    ///
    /// Running it again for an asset already archived reuses the same names
    /// and rewrites the files, so an interrupted run can simply be repeated.
    @concurrent
    func archive(
        _ asset: PHAsset, uploadProgress: (@Sendable (UploadStatus) -> Void)? = nil
    ) async throws -> ArchivedAsset {
        let resources = PHAssetResource.assetResources(for: asset)
            .compactMap { resource -> (PHAssetResource, ArchiveManifest.Role)? in
                guard let role = ArchiveManifest.Role(resource.type) else { return nil }
                return (resource, role)
            }
        guard let primary = resources.first(where: { $0.1.isOriginal }) else {
            throw ArchiveError.nothingToArchive
        }

        let expectedBytes = resources.reduce(Int64(0)) { $0 + Self.size(of: $1.0) }
        try checkReachable(needingBytes: expectedBytes)

        let folder = try dateFolder(for: asset.creationDate)
        let stem = try chooseStem(
            in: folder,
            base: (primary.0.originalFilename as NSString).deletingPathExtension,
            localIdentifier: asset.localIdentifier,
            plannedExtensions: resources.map { Self.pathExtension(of: $0.0) }
        )

        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("SamiArchive", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        var usedNames = Set<String>()
        var files: [ArchiveManifest.File] = []
        var written: [URL] = []
        do {
            for (resource, role) in resources {
                let name = Self.uniqueName(
                    stem: stem, suffix: role.fileSuffix,
                    ext: Self.pathExtension(of: resource), used: &usedNames)
                let staged = staging.appendingPathComponent(name)
                try await Self.export(resource, to: staged)

                let destination = folder.appendingPathComponent(name)
                let (digest, size) = try await VerifiedCopy.copy(
                    from: staged, to: destination,
                    confirmation: confirmation, uploadProgress: uploadProgress)
                written.append(destination)
                files.append(ArchiveManifest.File(
                    role: role,
                    name: name,
                    originalFilename: resource.originalFilename,
                    uniformTypeIdentifier: resource.uniformTypeIdentifier,
                    size: size,
                    sha256: digest
                ))
            }

            // A preview to browse by. Losing it costs a slower browser, not a
            // backup, so a failure here is not a failure of the archive.
            var thumbnailName: String?
            if let source = files.first(where: { $0.role == .photo || $0.role == .video }) {
                let staged = staging.appendingPathComponent(stem + ArchiveManifest.thumbnailSuffix)
                if await Thumbnailer.writeJPEG(
                    from: staging.appendingPathComponent(source.name), to: staged, maxPixel: 512) {
                    let destination = folder.appendingPathComponent(staged.lastPathComponent)
                    if (try? await VerifiedCopy.copy(
                        from: staged, to: destination,
                        confirmation: confirmation, uploadProgress: uploadProgress)) != nil {
                        thumbnailName = staged.lastPathComponent
                        written.append(destination)
                    }
                }
            }

            let manifest = ArchiveManifest(
                asset: asset,
                files: files,
                thumbnail: thumbnailName,
                albums: AlbumSnapshot.albums(containing: asset),
                cloudIdentifier: CloudIdentifiers.cloudIdentifier(for: asset.localIdentifier)
            )
            let manifestURL = folder.appendingPathComponent(stem + ArchiveManifest.fileSuffix)
            try await writeManifest(
                manifest, to: manifestURL, staging: staging, uploadProgress: uploadProgress)
            // Every file is confirmed stored on the destination, so the
            // local replica need not keep a second copy of each original.
            await Self.evictFromReplica(written + [manifestURL])
            return ArchivedAsset(manifest: manifest, manifestURL: manifestURL)
        } catch {
            // Half a backup must not look like a whole one. The manifest is
            // the last thing written, so without it these are just files —
            // but they are removed anyway, to leave the folder as it was.
            for url in written { try? FileManager.default.removeItem(at: url) }
            throw error
        }
    }

    /// Drops the local copies of files a File Provider destination has
    /// confirmed it holds, leaving the placeholders.
    ///
    /// A backup to a cloud folder is meant to move the original off this
    /// device; without this, every original stayed materialised in the
    /// provider's local replica and the device lost nothing. Only after the
    /// whole asset is on the destination — the manifest last — and best
    /// effort: an eviction the provider refuses leaves a local copy, not a
    /// missing backup. A location that is not a File Provider's is left
    /// alone, and on iOS a third-party provider's items cannot be evicted
    /// from here, so there it is iCloud Drive only.
    private static func evictFromReplica(_ urls: [URL]) async {
        guard let first = urls.first, VolumeInfo.classify(first).mayRequireMaterialization else { return }
        let coordinator = RemoteFileCoordinator()
        for url in urls { await coordinator.evictIfPossible(url) }
    }

    /// Records the compressed copy that replaced the original, so the two can
    /// be matched from the backup alone.
    ///
    /// Best effort: the same link is kept in Sami's own records, and a share
    /// that dropped between the backup and this point must not undo a
    /// replacement that already happened.
    @concurrent
    func recordReplacement(
        _ replacement: ArchiveManifest.Replacement, in archived: ArchivedAsset
    ) async -> ArchivedAsset {
        var manifest = archived.manifest
        manifest.replacement = replacement
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("SamiArchive", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        do {
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            try await writeManifest(manifest, to: archived.manifestURL, staging: staging)
            return ArchivedAsset(manifest: manifest, manifestURL: archived.manifestURL)
        } catch {
            return archived
        }
    }

    private func writeManifest(
        _ manifest: ArchiveManifest, to destination: URL, staging: URL,
        uploadProgress: (@Sendable (UploadStatus) -> Void)? = nil
    ) async throws {
        let staged = staging.appendingPathComponent(destination.lastPathComponent)
        try ArchiveManifest.encoder.encode(manifest).write(to: staged)
        _ = try await VerifiedCopy.copy(
            from: staged, to: destination,
            confirmation: confirmation, uploadProgress: uploadProgress)
        // The copy was checked byte for byte; decoding proves it is also a
        // manifest this version of Sami can read back.
        let readBack = try VerifiedCopy.readUncached(destination)
        guard (try? ArchiveManifest.decoder.decode(ArchiveManifest.self, from: readBack)) != nil else {
            throw ArchiveError.verificationFailed(destination.lastPathComponent)
        }
    }

    // MARK: - Names

    private func dateFolder(for date: Date?) throws -> URL {
        let components = Calendar.current.dateComponents([.year, .month, .day], from: date ?? Date())
        let folder = root
            .appendingPathComponent(String(format: "%04d", components.year ?? 0), isDirectory: true)
            .appendingPathComponent(String(format: "%02d", components.month ?? 0), isDirectory: true)
            .appendingPathComponent(String(format: "%02d", components.day ?? 0), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// A stem no other asset's files use in this folder, or the one this
    /// asset was archived under before.
    func chooseStem(
        in folder: URL, base: String, localIdentifier: String, plannedExtensions: [String]
    ) throws -> String {
        let cleaned = Self.sanitize(base)
        for attempt in 1...1000 {
            let stem = attempt == 1 ? cleaned : "\(cleaned) (\(attempt))"
            let manifestURL = folder.appendingPathComponent(stem + ArchiveManifest.fileSuffix)
            if FileManager.default.fileExists(atPath: manifestURL.path) {
                if let data = try? Data(contentsOf: manifestURL),
                   let existing = try? ArchiveManifest.decoder.decode(ArchiveManifest.self, from: data),
                   existing.original.localIdentifier == localIdentifier {
                    return stem
                }
                continue
            }
            let taken = plannedExtensions.contains { ext in
                FileManager.default.fileExists(
                    atPath: folder.appendingPathComponent("\(stem).\(ext)").path)
            }
            if !taken { return stem }
        }
        return UUID().uuidString
    }

    private static func uniqueName(
        stem: String, suffix: String, ext: String, used: inout Set<String>
    ) -> String {
        var candidate = "\(stem)\(suffix).\(ext)"
        var counter = 2
        while used.contains(candidate.lowercased()) {
            candidate = "\(stem)\(suffix)-\(counter).\(ext)"
            counter += 1
        }
        used.insert(candidate.lowercased())
        return candidate
    }

    static func sanitize(_ name: String) -> String {
        let cleaned = name
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !cleaned.hasPrefix(".") else { return "Photo" }
        return cleaned
    }

    private static func pathExtension(of resource: PHAssetResource) -> String {
        let ext = (resource.originalFilename as NSString).pathExtension
        if !ext.isEmpty { return ext }
        return UTType(resource.uniformTypeIdentifier)?.preferredFilenameExtension ?? "dat"
    }

    static func size(of resource: PHAssetResource) -> Int64 {
        // The same key the library scan sizes assets with.
        (resource.value(forKey: "fileSize") as? CLong).map(Int64.init) ?? 0
    }

    private static func export(_ resource: PHAssetResource, to url: URL) async throws {
        let options = PHAssetResourceRequestOptions()
        // An original kept only in iCloud has to be downloaded to be backed up.
        options.isNetworkAccessAllowed = true
        do {
            try await PHAssetResourceManager.default().writeData(
                for: resource, toFile: url, options: options)
        } catch {
            throw ArchiveError.resourceUnavailable(resource.originalFilename)
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 0 else { throw ArchiveError.resourceUnavailable(resource.originalFilename) }
    }
}

/// An asset whose originals are on the destination, and where its manifest is.
nonisolated struct ArchivedAsset: Sendable {
    var manifest: ArchiveManifest
    var manifestURL: URL

    var folder: URL { manifestURL.deletingLastPathComponent() }

    func url(of file: ArchiveManifest.File) -> URL {
        folder.appendingPathComponent(file.name)
    }
}

// MARK: - Manifest

/// The `.sami.json` written beside an asset's archived files.
///
/// Everything needed to put the asset back the way it was — and to find the
/// compressed copy that replaced it — without Sami's own records, which live
/// on one device and are gone if the app is deleted.
nonisolated struct ArchiveManifest: Codable, Sendable, Equatable {
    static let currentVersion = 1
    static let fileSuffix = ".sami.json"
    static let thumbnailSuffix = ".sami.jpg"

    var version: Int
    var archivedAt: Date
    var appVersion: String?

    var original: Identity
    var replacement: Replacement?

    var kind: Kind
    var creationDate: Date?
    var modificationDate: Date?
    var location: Location?
    var isFavorite: Bool
    var isHidden: Bool
    var pixelWidth: Int
    var pixelHeight: Int
    var duration: Double
    var albums: [Album]
    var files: [File]
    var thumbnail: String?

    nonisolated struct Identity: Codable, Sendable, Equatable {
        /// Valid on the device that wrote the manifest.
        var localIdentifier: String
        /// The same asset on every device signed in to the same iCloud Photos
        /// library, when there is one.
        var cloudIdentifier: String?
    }

    nonisolated struct Replacement: Codable, Sendable, Equatable {
        var localIdentifier: String
        var cloudIdentifier: String?
        var replacedAt: Date
        var size: Int64
        /// What the library holds now: "Live Photo", "Photo", "Video".
        var kind: Kind
    }

    nonisolated enum Kind: String, Codable, Sendable {
        case photo
        case livePhoto
        case video
    }

    nonisolated struct Location: Codable, Sendable, Equatable {
        var latitude: Double
        var longitude: Double
        var altitude: Double?
        var horizontalAccuracy: Double?
        var timestamp: Date?

        init(_ location: CLLocation) {
            latitude = location.coordinate.latitude
            longitude = location.coordinate.longitude
            altitude = location.verticalAccuracy >= 0 ? location.altitude : nil
            horizontalAccuracy = location.horizontalAccuracy >= 0 ? location.horizontalAccuracy : nil
            timestamp = location.timestamp
        }

        var clLocation: CLLocation {
            CLLocation(
                coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                altitude: altitude ?? 0,
                horizontalAccuracy: horizontalAccuracy ?? 0,
                verticalAccuracy: altitude == nil ? -1 : 0,
                timestamp: timestamp ?? Date())
        }
    }

    nonisolated struct Album: Codable, Sendable, Equatable {
        var localIdentifier: String
        var title: String?
    }

    /// Whether `name` is one plain file name, as a manifest must list its files.
    ///
    /// A manifest is read back from the backup destination, which can be a
    /// share, a synced folder or a drive someone else wrote to, so what it
    /// names is untrusted. A name that is not a single path component would
    /// make a restore read a file from outside the backup folder.
    static func isPlainFileName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("\0")
            && !name.contains("/") && !name.contains("\\")
    }

    /// Every file name the manifest asks the reader to open is a plain one.
    var namesArePlain: Bool {
        files.allSatisfy { Self.isPlainFileName($0.name) }
            && (thumbnail.map(Self.isPlainFileName) ?? true)
    }

    nonisolated struct File: Codable, Sendable, Equatable {
        var role: Role
        /// The file's name beside the manifest.
        var name: String
        var originalFilename: String
        var uniformTypeIdentifier: String
        var size: Int64
        var sha256: String
    }

    /// Which stored file of the asset this is.
    nonisolated enum Role: String, Codable, Sendable, Equatable {
        case photo
        /// The RAW of a RAW+JPEG pair.
        case alternatePhoto
        case pairedVideo
        case video
        case audio
        case editedPhoto
        case editedVideo
        case editedPairedVideo
        case adjustments

        init?(_ type: PHAssetResourceType) {
            switch type {
            case .photo: self = .photo
            case .alternatePhoto: self = .alternatePhoto
            case .pairedVideo: self = .pairedVideo
            case .video: self = .video
            case .audio: self = .audio
            case .fullSizePhoto: self = .editedPhoto
            case .fullSizeVideo: self = .editedVideo
            case .fullSizePairedVideo: self = .editedPairedVideo
            case .adjustmentData: self = .adjustments
            // Proxies and the bases edits were rendered from are derived
            // files the library rebuilds; they are not part of what was shot.
            default: return nil
            }
        }

        var resourceType: PHAssetResourceType {
            switch self {
            case .photo: return .photo
            case .alternatePhoto: return .alternatePhoto
            case .pairedVideo: return .pairedVideo
            case .video: return .video
            case .audio: return .audio
            case .editedPhoto: return .fullSizePhoto
            case .editedVideo: return .fullSizeVideo
            case .editedPairedVideo: return .fullSizePairedVideo
            case .adjustments: return .adjustmentData
            }
        }

        /// Part of what was captured, as opposed to an edit of it.
        var isOriginal: Bool {
            switch self {
            case .photo, .alternatePhoto, .pairedVideo, .video, .audio: return true
            case .editedPhoto, .editedVideo, .editedPairedVideo, .adjustments: return false
            }
        }

        var fileSuffix: String {
            switch self {
            case .photo, .alternatePhoto, .pairedVideo, .video, .adjustments: return ""
            case .audio: return "-audio"
            case .editedPhoto, .editedVideo: return "-edited"
            case .editedPairedVideo: return "-edited-video"
            }
        }
    }

    init(
        asset: PHAsset, files: [File], thumbnail: String?, albums: [Album],
        cloudIdentifier: String?
    ) {
        version = Self.currentVersion
        archivedAt = Date()
        appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        original = Identity(localIdentifier: asset.localIdentifier, cloudIdentifier: cloudIdentifier)
        kind = asset.mediaType == .video ? .video
            : asset.mediaSubtypes.contains(.photoLive) ? .livePhoto : .photo
        creationDate = asset.creationDate
        modificationDate = asset.modificationDate
        location = asset.location.map(Location.init)
        isFavorite = asset.isFavorite
        isHidden = asset.isHidden
        pixelWidth = asset.pixelWidth
        pixelHeight = asset.pixelHeight
        duration = asset.duration
        self.albums = albums
        self.files = files
        self.thumbnail = thumbnail
    }

    func file(_ role: Role) -> File? {
        files.first { $0.role == role }
    }

    var hasEdits: Bool {
        files.contains { !$0.role.isOriginal }
    }

    var totalSize: Int64 {
        files.reduce(0) { $0 + $1.size }
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

// MARK: - Errors

nonisolated enum ArchiveError: LocalizedError, Equatable {
    case destinationUnavailable(String)
    case notEnoughSpace(needed: Int64, available: Int64)
    case verificationFailed(String)
    case resourceUnavailable(String)
    case nothingToArchive
    case missingFile(String)
    /// A File Provider destination whose uploads Sami can't observe.
    case uploadNotConfirmable(String)
    /// The provider reported that the upload failed.
    case uploadFailed(String, String)
    /// The upload hadn't finished when Sami stopped waiting.
    case uploadTimedOut(String)

    /// Every item after this one would fail the same way.
    var stopsTheRun: Bool {
        switch self {
        case .destinationUnavailable, .notEnoughSpace, .uploadNotConfirmable,
             .uploadFailed, .uploadTimedOut: return true
        default: return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .destinationUnavailable(let name):
            return String(localized: "The backup destination “\(name)” can't be reached, so nothing was changed. Check that the drive or network share is connected, then run the task again.")
        case .notEnoughSpace(let needed, let available):
            let neededText = ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)
            let availableText = ByteCountFormatter.string(fromByteCount: available, countStyle: .file)
            return String(localized: "The backup destination has \(availableText) free and this needs \(neededText), so nothing was changed.")
        case .verificationFailed(let name):
            return String(localized: "The backup of \(name) didn't match the original when it was read back, so the original was left as it is.")
        case .resourceUnavailable(let name):
            return String(localized: "The original of \(name) couldn't be read from your library. If it's stored in iCloud, check that you're online.")
        case .nothingToArchive:
            return String(localized: "This item has no original file to back up.")
        case .missingFile(let name):
            return String(localized: "\(name) is missing from the backup.")
        case .uploadNotConfirmable(let name):
            return String(localized: "Sami can't confirm that “\(name)” has been uploaded to its cloud storage, so nothing was changed and your originals were kept. Choose a backup folder on this device or a network share, or in the task's backup settings allow backups to cloud locations Sami can't verify.")
        case .uploadFailed(let name, let message):
            return String(localized: "“\(name)” couldn't be uploaded to the backup destination (\(message)), so the original was left as it is. Fix the upload in the Files app, then run the task again.")
        case .uploadTimedOut(let name):
            return String(localized: "“\(name)” hadn't finished uploading to the backup destination, so the original was left as it is. Check your connection and run the task again — files already uploaded are reused.")
        }
    }
}

// MARK: - Verified copies

/// Copies that are read back and checksummed before they are trusted.
nonisolated enum VerifiedCopy {
    static let chunkSize = 4 * 1024 * 1024

    /// The hidden name a copy is written under until it has been read back.
    ///
    /// Public because a File Provider that records uploads by name sees the
    /// upload under this name, not the final one; see
    /// `EnterSpaceLedgerStatusProvider`.
    static func partialURL(for destination: URL) -> URL {
        destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).sami-partial")
    }

    /// Copies `source` to `destination` and proves the copy.
    ///
    /// Written beside the destination under a hidden name, flushed to the
    /// device, read back with the cache bypassed and hashed. Only then is it
    /// moved over the destination. When `expectedSHA256` is given the source
    /// must match it too — that is how a restore notices a backup that has
    /// rotted since it was written.
    ///
    /// - Returns: the hex SHA-256 and the size of what was written.
    @discardableResult
    @concurrent
    static func copy(
        from source: URL, to destination: URL, expectedSHA256: String? = nil,
        confirmation: DestinationConfirmation = .system,
        uploadProgress: (@Sendable (UploadStatus) -> Void)? = nil
    ) async throws -> (sha256: String, size: Int64) {
        let partial = partialURL(for: destination)
        try? FileManager.default.removeItem(at: partial)
        defer { try? FileManager.default.removeItem(at: partial) }

        let yieldNanos: UInt64 = {
            switch VolumeInfo.classify(destination) {
            case .network: return 20_000_000
            case .fileProvider: return 10_000_000
            default: return 0
            }
        }()

        guard FileManager.default.createFile(atPath: partial.path, contents: nil) else {
            throw ArchiveError.destinationUnavailable(destination.deletingLastPathComponent().lastPathComponent)
        }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: partial)

        var hasher = SHA256()
        var total: Int64 = 0
        do {
            while let chunk = try input.read(upToCount: chunkSize), !chunk.isEmpty {
                hasher.update(data: chunk)
                try output.write(contentsOf: chunk)
                total += Int64(chunk.count)
                if yieldNanos > 0 {
                    try await Task.sleep(nanoseconds: yieldNanos)
                } else {
                    await Task.yield()
                }
            }
            try output.synchronize()
            try output.close()
        } catch {
            try? output.close()
            throw error
        }

        let sourceDigest = hex(hasher.finalize())
        if let expectedSHA256, expectedSHA256.lowercased() != sourceDigest {
            throw ArchiveError.verificationFailed(source.lastPathComponent)
        }

        let (writtenDigest, writtenSize) = try sha256(of: partial)
        guard writtenDigest == sourceDigest, writtenSize == total else {
            throw ArchiveError.verificationFailed(destination.lastPathComponent)
        }

        let existed = FileManager.default.fileExists(atPath: destination.path)
        if existed {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: partial)
        } else {
            try FileManager.default.moveItem(at: partial, to: destination)
        }
        // Readable here is not stored there: a File Provider destination
        // keeps the file in a local replica and uploads it later.
        do {
            try await confirmation.confirmStored(
                at: destination, expecting: ExpectedContent(size: total, sha256: sourceDigest),
                progress: uploadProgress)
        } catch {
            // An unconfirmed file is not a backup, and left in place it would
            // make a repeat of the run pick another name for the same asset.
            if !existed { try? FileManager.default.removeItem(at: destination) }
            throw error
        }
        return (sourceDigest, total)
    }

    /// The SHA-256 and size of a file, read past the cache.
    static func sha256(of url: URL) throws -> (String, Int64) {
        let handle = try uncachedHandle(url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var total: Int64 = 0
        while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
            hasher.update(data: chunk)
            total += Int64(chunk.count)
        }
        return (hex(hasher.finalize()), total)
    }

    /// A whole small file, read past the cache.
    static func readUncached(_ url: URL) throws -> Data {
        let handle = try uncachedHandle(url)
        defer { try? handle.close() }
        return try handle.readToEnd() ?? Data()
    }

    /// A read handle with `F_NOCACHE` set, so what comes back is what the
    /// device (or the server) holds rather than the page cache's copy of what
    /// was just written.
    private static func uncachedHandle(_ url: URL) throws -> FileHandle {
        let descriptor = open(url.path, O_RDONLY)
        guard descriptor >= 0 else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: url.path])
        }
        _ = fcntl(descriptor, F_NOCACHE, 1)
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Albums and identifiers

nonisolated enum AlbumSnapshot {
    /// The user's own albums holding `asset` — not smart albums, which the
    /// library fills itself, and not Sami's Deletion Queue.
    static func albums(containing asset: PHAsset) -> [ArchiveManifest.Album] {
        collections(containing: asset).map {
            ArchiveManifest.Album(localIdentifier: $0.localIdentifier, title: $0.localizedTitle)
        }
    }

    static func collections(containing asset: PHAsset) -> [PHAssetCollection] {
        let fetched = PHAssetCollection.fetchAssetCollectionsContaining(
            asset, with: .album, options: nil)
        var result: [PHAssetCollection] = []
        fetched.enumerateObjects { collection, _, _ in
            guard collection.localizedTitle != PhotosService.deletionQueueAlbumTitle else { return }
            result.append(collection)
        }
        return result
    }

    /// The albums named in a manifest that still exist and take new photos:
    /// by identifier first, then — on another device, or after the album was
    /// recreated — by title.
    static func collections(for albums: [ArchiveManifest.Album]) -> [PHAssetCollection] {
        guard !albums.isEmpty else { return [] }
        var result: [PHAssetCollection] = []
        var seen = Set<String>()
        let byIdentifier = PHAssetCollection.fetchAssetCollections(
            withLocalIdentifiers: albums.map(\.localIdentifier), options: nil)
        byIdentifier.enumerateObjects { collection, _, _ in
            if collection.canPerform(.addContent), seen.insert(collection.localIdentifier).inserted {
                result.append(collection)
            }
        }
        let found = Set(result.map(\.localIdentifier))
        let missingTitles = albums
            .filter { !found.contains($0.localIdentifier) }
            .compactMap(\.title)
        for title in missingTitles {
            let options = PHFetchOptions()
            options.predicate = NSPredicate(format: "title == %@", title)
            let matches = PHAssetCollection.fetchAssetCollections(
                with: .album, subtype: .albumRegular, options: options)
            if let match = matches.firstObject, match.canPerform(.addContent),
               seen.insert(match.localIdentifier).inserted {
                result.append(match)
            }
        }
        return result
    }
}

nonisolated enum CloudIdentifiers {
    /// The iCloud Photos identifier for a local one, when the library syncs.
    static func cloudIdentifier(for localIdentifier: String) -> String? {
        let mappings = PHPhotoLibrary.shared().cloudIdentifierMappings(
            forLocalIdentifiers: [localIdentifier])
        guard case .success(let identifier)? = mappings[localIdentifier] else { return nil }
        return identifier.stringValue
    }

    /// The local identifier on this device for an iCloud Photos identifier.
    static func localIdentifier(forCloud cloudIdentifier: String) -> String? {
        let mappings = PHPhotoLibrary.shared().localIdentifierMappings(
            for: [PHCloudIdentifier(stringValue: cloudIdentifier)])
        guard case .success(let identifier)? = mappings.values.first else { return nil }
        return identifier
    }
}

// MARK: - Thumbnails

nonisolated enum Thumbnailer {
    /// A small JPEG of a photo or of a video's first frame.
    @concurrent
    static func writeJPEG(from source: URL, to destination: URL, maxPixel: Int) async -> Bool {
        guard let image = await cgImage(from: source, maxPixel: maxPixel) else { return false }
        guard let output = CGImageDestinationCreateWithURL(
            destination as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(
            output, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        return CGImageDestinationFinalize(output)
    }

    /// A thumbnail of an image held in memory, such as embedded cover art.
    @concurrent
    static func cgImage(from data: Data, maxPixel: Int) async -> CGImage? {
        guard let imageSource = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(imageSource) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary)
    }

    @concurrent
    static func cgImage(from source: URL, maxPixel: Int) async -> CGImage? {
        if let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil),
           CGImageSourceGetCount(imageSource) > 0,
           let type = CGImageSourceGetType(imageSource),
           UTType(type as String)?.conforms(to: .image) == true {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ]
            return CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary)
        }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: source))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        return try? await generator.image(at: .zero).image
    }
}
