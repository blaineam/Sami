import Foundation
import Photos

/// Wrapper around PHAsset with additional optimization-related metadata
struct MediaAsset: Identifiable, Equatable, Hashable, @unchecked Sendable {
    let id: String
    let phAsset: PHAsset
    let resourceType: MediaResourceType
    let fileSize: Int64
    let fileName: String
    let creationDate: Date?
    let isFavorite: Bool
    let isInAlbum: Bool
    let isLivePhoto: Bool

    // MARK: - Computed Properties
    nonisolated var mediaType: PHAssetMediaType {
        phAsset.mediaType
    }

    nonisolated var isVideo: Bool {
        phAsset.mediaType == .video
    }

    nonisolated var isImage: Bool {
        phAsset.mediaType == .image
    }

    nonisolated var pixelWidth: Int {
        phAsset.pixelWidth
    }

    nonisolated var pixelHeight: Int {
        phAsset.pixelHeight
    }

    nonisolated var duration: TimeInterval {
        phAsset.duration
    }

    var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    var resolution: String {
        "\(pixelWidth) x \(pixelHeight)"
    }

    // MARK: - Equatable & Hashable
    static func == (lhs: MediaAsset, rhs: MediaAsset) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

// MARK: - Media Resource Type
enum MediaResourceType: String, CaseIterable, Identifiable, Sendable, Codable {
    case raw = "RAW"
    case heif = "HEIF"
    case jpeg = "JPEG"
    case png = "PNG"
    case gif = "GIF"
    case video = "Video"
    case pdf = "PDF"
    case unknown = "Unknown"

    var id: String { rawValue }

    nonisolated var icon: String {
        switch self {
        case .raw: return "camera.aperture"
        case .heif: return "photo"
        case .jpeg: return "photo"
        case .png: return "photo.artframe"
        case .gif: return "play.square.stack"
        case .video: return "video"
        case .pdf: return "doc.richtext"
        case .unknown: return "questionmark.square"
        }
    }

    var canOptimize: Bool {
        switch self {
        case .raw, .jpeg, .png, .gif, .video, .pdf:
            return true
        case .heif, .unknown:
            return false
        }
    }

    var compressionDescription: String {
        switch self {
        case .raw: return "Convert to HEIF MAX"
        case .heif: return "Already optimized"
        case .jpeg: return "Re-encode with quality optimization"
        case .png: return "Lossy compression with palette reduction"
        case .gif: return "Optimize with gifski/palette reduction"
        case .video: return "Transcode with HEVC"
        case .pdf: return "Compress embedded images"
        case .unknown: return "Cannot optimize"
        }
    }

    nonisolated static func from(uniformTypeIdentifier: String) -> MediaResourceType {
        let uti = uniformTypeIdentifier.lowercased()

        if uti.contains("raw") || uti.contains("dng") || uti.contains("arw") ||
           uti.contains("cr2") || uti.contains("cr3") || uti.contains("nef") ||
           uti.contains("orf") || uti.contains("rw2") {
            return .raw
        }

        if uti.contains("heif") || uti.contains("heic") {
            return .heif
        }

        if uti.contains("jpeg") || uti.contains("jpg") {
            return .jpeg
        }

        if uti.contains("png") {
            return .png
        }

        if uti.contains("gif") {
            return .gif
        }

        if uti.contains("video") || uti.contains("movie") || uti.contains("mp4") ||
           uti.contains("mov") || uti.contains("m4v") || uti.contains("avi") {
            return .video
        }

        if uti.contains("pdf") {
            return .pdf
        }

        return .unknown
    }
}

// MARK: - File Asset (for folder scanning)
struct FileAsset: Identifiable, Equatable, Hashable, Sendable {
    let id: UUID
    let url: URL
    let resourceType: MediaResourceType
    let fileSize: Int64
    let fileName: String
    let creationDate: Date?

    var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    nonisolated init(url: URL) throws {
        self.id = UUID()
        self.url = url
        self.fileName = url.lastPathComponent

        let resourceValues = try url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey, .typeIdentifierKey])
        self.fileSize = Int64(resourceValues.fileSize ?? 0)
        self.creationDate = resourceValues.creationDate

        if let typeIdentifier = resourceValues.typeIdentifier {
            self.resourceType = MediaResourceType.from(uniformTypeIdentifier: typeIdentifier)
        } else {
            self.resourceType = .unknown
        }
    }
}
