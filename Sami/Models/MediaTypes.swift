import Foundation
import UniformTypeIdentifiers

/// The file types Sami takes in, in one place.
///
/// Before this there were half a dozen hand-written lists — the drop target,
/// the Open With filter, the quick task's own tests, the folder scan, the
/// Shortcuts intent — and they disagreed. WebP is the case that made it
/// matter: Sami could *write* WebP and not one of those lists would let a WebP
/// in. A list that has to be remembered in six places is a list that is wrong
/// in five.
///
/// By extension where the question is asked before a file is opened (a drop,
/// an Open With) — reading bytes on the main actor to classify a file freezes
/// the interface on a slow volume; see ``LatheMetadata``. By `UTType` where a
/// type identifier is already in hand.
nonisolated enum MediaTypes {

    /// Stills and animations Sami decodes.
    static let imageExtensions: Set<String> = rawExtensions.union([
        "jpg", "jpeg", "png", "gif", "heic", "heif", "heics", "tiff", "tif", "bmp",
        "webp", "avif",
    ])

    /// Camera RAW containers. Listed as well as asked of `UTType`, because an
    /// extension the system has no type for still has to be recognised.
    static let rawExtensions: Set<String> = [
        "raw", "dng", "cr2", "cr3", "crw", "nef", "nrw", "arw", "srf", "sr2",
        "orf", "rw2", "rwl", "raf", "pef", "srw", "3fr", "fff", "iiq", "mrw",
        "dcr", "kdc", "erf", "mef", "mos", "x3f", "gpr",
    ]

    /// Containers that can hold more than one timed frame. *Can*: whether a
    /// given `.png` or `.webp` actually animates is in its bytes.
    static let animatableExtensions: Set<String> = ["gif", "png", "apng", "webp", "heics", "heic"]

    static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "avi", "mkv", "webm", "3gp", "3g2"]

    static let audioExtensions: Set<String> = [
        "mp3", "m4a", "m4b", "aac", "wav", "aiff", "aif", "caf", "flac",
        "ogg", "opus", "wma", "alac",
    ]

    static let documentExtensions: Set<String> = ["pdf"]

    /// Everything a drop or an Open With may hand to a quick task.
    static let acceptedExtensions: Set<String> =
        imageExtensions.union(videoExtensions).union(audioExtensions).union(documentExtensions)

    /// For drag and drop and file importers. Order matters to a drop: the first
    /// type a provider conforms to is the representation loaded, so the
    /// specific image types come before the generic `.image`.
    static let importTypes: [UTType] = [
        .jpeg, .png, .heic, .gif, .webP, .rawImage, .tiff, .bmp,
        .image,
        .mpeg4Movie, .quickTimeMovie, .movie, .video,
        .mp3, .mpeg4Audio, .audio,
        .pdf,
    ]

    /// The still-image types a folder scan optimizes.
    static let scannableImageTypes: Set<UTType> = [
        .jpeg, .png, .gif, .heic, .rawImage, .tiff, .bmp, .webP,
    ]

    static func pathExtension(of url: URL) -> String { url.pathExtension.lowercased() }

    static func isRAW(_ url: URL) -> Bool {
        let ext = pathExtension(of: url)
        if rawExtensions.contains(ext) { return true }
        return UTType(filenameExtension: ext)?.conforms(to: .rawImage) ?? false
    }

    /// A type Sami reads: one it lists, or any the system knows to be a RAW.
    static func isAccepted(_ url: URL) -> Bool {
        acceptedExtensions.contains(pathExtension(of: url)) || isRAW(url)
    }

    static func isImage(_ url: URL) -> Bool { imageExtensions.contains(pathExtension(of: url)) }
    static func isVideo(_ url: URL) -> Bool { videoExtensions.contains(pathExtension(of: url)) }
    static func isAudio(_ url: URL) -> Bool { audioExtensions.contains(pathExtension(of: url)) }
    static func mayAnimate(_ url: URL) -> Bool { animatableExtensions.contains(pathExtension(of: url)) }
    static func isWebP(_ url: URL) -> Bool { pathExtension(of: url) == "webp" }
}
