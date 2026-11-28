import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One quick-task file, optimized.
///
/// Every file that goes in gets an answer — a smaller file, "already as small
/// as this would make it", or an error that says why. The loop this replaced
/// matched a short list of extensions and `continue`d past everything else, so
/// a RAW was accepted, listed, and then dropped without a word.
nonisolated enum QuickOptimizer {

    /// What a file is, which decides the pipeline it goes through.
    enum Kind: Equatable, Sendable {
        case raw
        /// A single still ImageIO reads, re-encoded in the chosen format.
        case still
        case png
        case gif
        case webp
        case video
        case audio
        case pdf
        case unsupported
    }

    static func kind(of url: URL) -> Kind {
        // RAW first: every RAW type is also an image.
        if MediaTypes.isRAW(url) { return .raw }
        switch MediaTypes.pathExtension(of: url) {
        case "png", "apng": return .png
        case "gif": return .gif
        case "webp": return .webp
        case "pdf": return .pdf
        default: break
        }
        if MediaTypes.isImage(url) { return .still }
        if MediaTypes.isVideo(url) { return .video }
        if MediaTypes.isAudio(url) { return .audio }
        return .unsupported
    }

    enum Outcome: Sendable {
        /// The smaller file. It may be named differently from the input, which
        /// is gone: always use this URL afterwards.
        case optimized(URL, originalSize: Int64, newSize: Int64)
        /// Nothing smaller came out; the input is untouched.
        case notSmaller(candidateSize: Int64, originalSize: Int64)
    }

    enum Failure: LocalizedError, Equatable {
        case unsupportedType(String)
        case audioNeedsConvert
        case multipleFrames
        case tooLarge

        var errorDescription: String? {
            switch self {
            case .unsupportedType(let ext):
                return String(localized: "Sami can't optimize .\(ext) files.")
            case .audioNeedsConvert:
                return String(localized: "Use Convert to compress audio.")
            case .multipleFrames:
                return String(localized: "This image has several frames, which optimizing would lose. It was left unchanged.")
            case .tooLarge:
                return String(localized: "This file is too large to optimize.")
            }
        }
    }

    /// Optimizes `file`, which must be a copy of the app's own: a successful
    /// result replaces it.
    static func optimize(
        _ file: URL,
        settings: OptimizationSettings,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Outcome {
        let kind = kind(of: file)
        let originalSize = size(of: file)

        switch kind {
        case .unsupported:
            throw Failure.unsupportedType(file.pathExtension)
        case .audio:
            throw Failure.audioNeedsConvert

        case .video:
            // Streamed from disk, so no size limit applies.
            let output = try await VideoOptimizer().optimizeVideo(
                at: file, settings: settings,
                outputDirectory: file.deletingLastPathComponent(),
                progressCallback: progress)
            let newSize = size(of: output)
            guard output != file, newSize > 0, newSize < originalSize else {
                if output != file { try? FileManager.default.removeItem(at: output) }
                return .notSmaller(candidateSize: newSize, originalSize: originalSize)
            }
            // Named for what it now is: an HEVC result is a .mov whatever the
            // input was called.
            let destination = try install(output, replacing: file, extension: output.pathExtension)
            return .optimized(destination, originalSize: originalSize, newSize: newSize)

        case .raw, .still, .png, .gif, .webp, .pdf:
            guard originalSize < AppState.quickTaskMaxFileSize else { throw Failure.tooLarge }
            let (data, fileExtension) = try await encode(file, kind: kind, settings: settings)
            let newSize = Int64(data.count)
            guard newSize > 0, newSize < originalSize else {
                return .notSmaller(candidateSize: newSize, originalSize: originalSize)
            }
            let staged = file.deletingLastPathComponent()
                .appendingPathComponent(".sami-\(UUID().uuidString)")
            try data.write(to: staged)
            let destination = try install(staged, replacing: file, extension: fileExtension)
            return .optimized(destination, originalSize: originalSize, newSize: newSize)
        }
    }

    private static func encode(
        _ file: URL, kind: Kind, settings: OptimizationSettings
    ) async throws -> (Data, String) {
        if kind == .pdf {
            let data = try Data(contentsOf: file, options: .mappedIfSafe)
            return (try await PDFOptimizer().optimizePDF(data: data, quality: settings.pdfImageQuality), "pdf")
        }
        let optimizer = ImageOptimizer()
        if kind == .raw {
            // From the file, not from its bytes: see `optimizeRAW(at:settings:)`.
            let output = try await optimizer.optimizeRAW(at: file, settings: settings)
            return (output.data, output.fileExtension)
        }
        if kind == .still, frameCount(of: file) > 1,
           ["gif", "heics", "avif"].contains(MediaTypes.pathExtension(of: file))
            || ["tif", "tiff"].contains(MediaTypes.pathExtension(of: file)) {
            throw Failure.multipleFrames
        }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        let type: MediaResourceType
        switch kind {
        case .png: type = .png
        case .gif: type = .gif
        case .webp: type = .webp
        default: type = .jpeg
        }
        let output = try await optimizer.optimize(data: data, sourceType: type, settings: settings)
        return (output.data, output.fileExtension)
    }

    private static func frameCount(of file: URL) -> Int {
        CGImageSourceCreateWithURL(file as CFURL, nil).map(CGImageSourceGetCount) ?? 0
    }

    private static func size(of file: URL) -> Int64 {
        // Asked of the file system each time: a URL caches its resource values.
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// Moves `staged` into place as `file`'s name with `fileExtension`, and
    /// removes `file`. Never lands on another file: `IMG.jpg` and `IMG.cr3`
    /// in one task both want to become `IMG.heic`.
    private static func install(
        _ staged: URL, replacing file: URL, extension fileExtension: String
    ) throws -> URL {
        let manager = FileManager.default
        let directory = file.deletingLastPathComponent()
        let base = file.deletingPathExtension().lastPathComponent
        var destination = directory.appendingPathComponent(base).appendingPathExtension(fileExtension)
        // Compared by name: the same directory can be spelled two ways.
        if destination.lastPathComponent.caseInsensitiveCompare(file.lastPathComponent) == .orderedSame {
            try manager.removeItem(at: file)
            try manager.moveItem(at: staged, to: destination)
            return destination
        }
        var number = 2
        while manager.fileExists(atPath: destination.path) {
            destination = directory.appendingPathComponent("\(base) \(number)")
                .appendingPathExtension(fileExtension)
            number += 1
        }
        try manager.moveItem(at: staged, to: destination)
        try? manager.removeItem(at: file)
        return destination
    }
}
