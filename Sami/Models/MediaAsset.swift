import Foundation
import Photos
import ImageIO
import AVFoundation
import UniformTypeIdentifiers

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
    /// Appended rather than slotted in beside the other stills: raw values are
    /// persisted, order is not, but a new case at the end is the one that
    /// cannot be mistaken for a rename.
    case webp = "WebP"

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
        case .webp: return "globe"
        }
    }

    var canOptimize: Bool {
        switch self {
        case .raw, .jpeg, .png, .gif, .video, .pdf, .webp:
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
        case .webp: return "Re-encode as WebP (animated WebP is kept as it is)"
        case .unknown: return "Cannot optimize"
        }
    }

    nonisolated static func from(uniformTypeIdentifier: String) -> MediaResourceType {
        // Prefer UTType conformance over substring matching — substring checks miss
        // common UTIs (e.g., public.mpeg-4 for MP4 doesn't contain "mp4" or "video",
        // so every MP4 was falling through to .unknown).
        if let utType = UTType(uniformTypeIdentifier) {
            // RAW first — it's a specialization of .image, so check it before the
            // general image branches. Fall back to substring matching for vendor RAW
            // UTIs the system doesn't know about.
            if utType.conforms(to: .rawImage) {
                return .raw
            }

            if utType.conforms(to: .heic) || utType.conforms(to: .heif) {
                return .heif
            }

            if utType.conforms(to: .jpeg) {
                return .jpeg
            }

            if utType.conforms(to: .png) {
                return .png
            }

            // TIFF and BMP ride the PNG path — CoreImage reads all three identically,
            // so we save a switch-cascade by reusing the PNG case.
            if utType.conforms(to: .tiff) || utType.conforms(to: .bmp) {
                return .png
            }

            if utType.conforms(to: .gif) {
                return .gif
            }

            // Before the generic image fallback below, which used to catch it
            // and send a WebP down the PNG path — out the other side as HEIF,
            // a web file turned into one the web cannot show.
            if utType.conforms(to: .webP) {
                return .webp
            }

            // Movie / video covers mp4, mov, m4v, avi, mkv, webm, etc. — this is the
            // fix for the reported MP4 bug.
            if utType.conforms(to: .movie) || utType.conforms(to: .video) {
                return .video
            }

            if utType.conforms(to: .pdf) {
                return .pdf
            }

            // Generic image fallback (e.g. unusual camera formats that aren't tagged
            // as .rawImage). Treated as PNG to get a best-effort optimize rather than
            // a skip.
            if utType.conforms(to: .image) {
                return .png
            }
        }

        // Substring fallback for UTIs UTType couldn't parse (rare — some camera
        // vendors still emit non-standard identifiers).
        let uti = uniformTypeIdentifier.lowercased()

        if uti.contains("raw") || uti.contains("dng") || uti.contains("arw") ||
           uti.contains("cr2") || uti.contains("cr3") || uti.contains("nef") ||
           uti.contains("orf") || uti.contains("rw2") {
            return .raw
        }
        if uti.contains("heif") || uti.contains("heic") { return .heif }
        if uti.contains("jpeg") || uti.contains("jpg") { return .jpeg }
        if uti.contains("png") { return .png }
        if uti.contains("tiff") || uti.contains("bmp") { return .png }
        if uti.contains("gif") { return .gif }
        if uti.contains("webp") { return .webp }
        if uti.contains("video") || uti.contains("movie") || uti.contains("mpeg") ||
           uti.contains("mp4") || uti.contains("mov") || uti.contains("m4v") ||
           uti.contains("avi") || uti.contains("mkv") || uti.contains("matroska") ||
           uti.contains("webm") {
            return .video
        }
        if uti.contains("pdf") { return .pdf }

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
    var creationDate: Date?

    var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    nonisolated init(url: URL) throws {
        self.id = UUID()
        self.url = url
        self.fileName = url.lastPathComponent

        let resourceValues = try url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey, .typeIdentifierKey])
        self.fileSize = Int64(resourceValues.fileSize ?? 0)

        // Determine resource type first
        if let typeIdentifier = resourceValues.typeIdentifier {
            self.resourceType = MediaResourceType.from(uniformTypeIdentifier: typeIdentifier)
        } else {
            self.resourceType = .unknown
        }

        // Read creation date based on file type
        // For images, try EXIF; for videos/others, use file system date
        // (Video metadata requires async APIs, so use enrichCreationDate() if needed)
        if self.resourceType.isImage {
            self.creationDate = Self.readEXIFCreationDate(from: url) ?? resourceValues.creationDate
        } else {
            self.creationDate = resourceValues.creationDate
        }
    }

    /// Asynchronously enrich creation date with video metadata if available
    /// Call this after init for video files to get accurate metadata dates
    mutating func enrichCreationDate() async {
        guard resourceType == .video else { return }

        if let metadataDate = await Self.readVideoCreationDate(from: url) {
            self.creationDate = metadataDate
        }
    }

    // MARK: - Metadata Reading Helpers

    /// Read EXIF creation date from image file
    private nonisolated static func readEXIFCreationDate(from url: URL) -> Date? {
        guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }

        guard let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [String: Any] else {
            return nil
        }

        // Try EXIF DateTimeOriginal first (most accurate for photos)
        if let exifDict = properties[kCGImagePropertyExifDictionary as String] as? [String: Any],
           let dateTimeOriginal = exifDict[kCGImagePropertyExifDateTimeOriginal as String] as? String {
            return Self.parseEXIFDate(dateTimeOriginal)
        }

        // Try TIFF DateTime as fallback
        if let tiffDict = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any],
           let dateTime = tiffDict[kCGImagePropertyTIFFDateTime as String] as? String {
            return Self.parseEXIFDate(dateTime)
        }

        return nil
    }

    /// Parse EXIF date string (format: "YYYY:MM:DD HH:MM:SS")
    private nonisolated static func parseEXIFDate(_ dateString: String) -> Date? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        return formatter.date(from: dateString)
    }

    /// Read creation date from video file metadata (modern async API)
    static func readVideoCreationDate(from url: URL) async -> Date? {
        let asset = AVURLAsset(url: url)

        // Try QuickTime creation date metadata
        let metadataFormats = [
            AVMetadataFormat.quickTimeMetadata,
            AVMetadataFormat.id3Metadata
        ]

        for format in metadataFormats {
            guard let metadata = try? await asset.loadMetadata(for: format) else {
                continue
            }

            // Look for creation date keys
            for item in metadata {
                // QuickTime creation date
                if item.commonKey?.rawValue == "creationDate" {
                    // Try to load string value
                    if let dateString = try? await item.load(.stringValue) {
                        // Try ISO 8601 format first
                        let isoFormatter = ISO8601DateFormatter()
                        if let date = isoFormatter.date(from: dateString) {
                            return date
                        }

                        // Try common date formats
                        let formatter = DateFormatter()
                        formatter.locale = Locale(identifier: "en_US_POSIX")

                        let formats = [
                            "yyyy-MM-dd'T'HH:mm:ssZ",
                            "yyyy-MM-dd HH:mm:ss",
                            "yyyy:MM:dd HH:mm:ss"
                        ]

                        for format in formats {
                            formatter.dateFormat = format
                            if let date = formatter.date(from: dateString) {
                                return date
                            }
                        }
                    }

                    // Try to load date value directly
                    if let date = try? await item.load(.dateValue) {
                        return date
                    }
                }
            }
        }

        return nil
    }

}
