//
//  OutputDelivery.swift
//  Sami
//
//  Where do the Optimize Media shortcut's outputs go? (QA round 2, bug 3:
//  "stored phantomly on my iPhone?!")
//
//  One-off shortcut jobs stage their inputs in the app's hidden
//  Application Support container (`ShortcutsOneOffJobs/<job UUID>/`) and —
//  before build 36 — left the optimized outputs right there, invisible to
//  the user. This file makes every completed one-off job deliver its
//  outputs somewhere the user can actually see:
//
//  - Photos-sourced media goes BACK to the Photos library (add-only
//    authorization; a denial falls back to Files with a clear note).
//  - Everything else (Files/share-sheet sources, PDFs) lands in
//    Documents/Optimized, which is user-visible in the Files app via
//    UIFileSharingEnabled + LSSupportsOpeningDocumentsInPlace.
//
//  Provenance is captured at intent time (the IntentFile's source URL +
//  camera-roll filename heuristics) into a hidden per-job manifest that
//  both execution paths (continued-processing runner and in-app queued
//  run) read at delivery time. Everything here is hermetically testable:
//  the destination policy and manifest are pure, and the delivery service
//  takes an injected Photos adder + documents root.
//

import Foundation
import Photos

// MARK: - Destination policy (pure)

/// Where an optimized output should be delivered so the user can find it.
enum OutputDestination: String, Codable, Equatable, Sendable {
    /// Save into the Photos library (add-only).
    case photosLibrary
    /// Move into the app's user-visible Documents/Optimized folder.
    case files
}

enum OutputDestinationPolicy {
    /// File extensions the Photos library can ingest. PDFs and anything
    /// unrecognized always go to Files.
    private static let photosCompatibleExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "heic", "heif", "webp",
        "dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2",
        "mp4", "mov", "m4v",
    ]

    /// Path fragments that identify a Photos-library source URL.
    private static let photosPathMarkers = [
        "/dcim/", ".photoslibrary", "photolibrary", "/mobile/media/",
    ]

    /// Best-effort provenance: Shortcuts doesn't say where an IntentFile
    /// came from, so we combine (a) the source URL's path (DCIM / photo
    /// library containers) and (b) the camera-roll filename convention
    /// (IMG_1234.HEIC and friends). Media we can't trace to Photos goes to
    /// the visible Documents/Optimized folder — never somewhere hidden.
    static func destination(filename: String, sourceURL: URL?) -> OutputDestination {
        let ext = (filename as NSString).pathExtension.lowercased()
        guard photosCompatibleExtensions.contains(ext) else { return .files }

        if let path = sourceURL?.path.lowercased(),
           photosPathMarkers.contains(where: { path.contains($0) }) {
            return .photosLibrary
        }

        let base = (filename as NSString).lastPathComponent
        if base.range(of: #"^IMG_\d{3,5}\."#, options: [.regularExpression, .caseInsensitive]) != nil {
            return .photosLibrary
        }
        return .files
    }

    static func isVideo(filename: String) -> Bool {
        ["mp4", "mov", "m4v"].contains((filename as NSString).pathExtension.lowercased())
    }
}

// MARK: - Per-job delivery manifest

/// Persisted next to the staged inputs (hidden dot-file, so folder scans
/// skip it) and read back at delivery time — by whichever path actually
/// ran the job.
// Pure Sendable value type — keep it nonisolated so its synthesized
// Equatable conformance can be used from nonisolated contexts (e.g. tests),
// even though the module defaults to MainActor isolation.
nonisolated struct StagedJobManifest: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var filename: String
        var destination: OutputDestination
    }

    var entries: [Entry]

    static let filename = ".sami-delivery.json"

    /// Destination for an output file. Outputs may be renamed by the
    /// optimizers ("movie.mp4" → "movie (optimized).mov", "photo.dng" →
    /// "photo.heic"), so match on the base name with any " (optimized)"
    /// suffix stripped. Unknown outputs go to Files (always visible).
    func destination(forOutput filename: String) -> OutputDestination {
        let outputBase = Self.canonicalBase(of: filename)
        for entry in entries where Self.canonicalBase(of: entry.filename) == outputBase {
            return entry.destination
        }
        return .files
    }

    private static func canonicalBase(of filename: String) -> String {
        var base = ((filename as NSString).lastPathComponent as NSString).deletingPathExtension
        if base.hasSuffix(" (optimized)") {
            base = String(base.dropLast(" (optimized)".count))
        }
        return base.lowercased()
    }

    func save(to folder: URL) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: folder.appendingPathComponent(Self.filename), options: .atomic)
    }

    static func load(from folder: URL) -> StagedJobManifest? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(Self.filename)),
              let manifest = try? JSONDecoder().decode(StagedJobManifest.self, from: data) else {
            return nil
        }
        return manifest
    }
}

// MARK: - Photos adding seam

enum OutputDeliveryError: Error, Equatable {
    /// Add-only Photos authorization was denied or restricted.
    case photosAccessDenied
}

@MainActor
protocol PhotoLibraryAdding {
    /// Adds the file to the Photos library (requests add-only authorization
    /// first). Throws `OutputDeliveryError.photosAccessDenied` on denial.
    func addToPhotoLibrary(fileURL: URL, isVideo: Bool) async throws
}

/// Production adder — PHPhotoLibrary with add-only authorization.
@MainActor
struct PHPhotoLibraryAdder: PhotoLibraryAdding {
    /// Nonisolated so it can serve as a default-argument expression
    /// (evaluated outside the main actor); the struct is stateless.
    nonisolated init() {}

    func addToPhotoLibrary(fileURL: URL, isVideo: Bool) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw OutputDeliveryError.photosAccessDenied
        }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: isVideo ? .video : .photo, fileURL: fileURL, options: nil)
        }
    }
}

// MARK: - Delivery report

/// Where a job's outputs ended up, in user-facing words. Stored in the
/// job's activity-board detail and the completion notification.
struct DeliveryReport: Equatable, Sendable {
    var photosCount = 0
    var filesCount = 0
    /// Human-readable problems (Photos denied, move failed, …).
    var failureNotes: [String] = []
    /// True when nothing is left behind in the hidden staging folder.
    var stagingFolderEmptied = false

    static let filesLocationDescription = "Files ▸ Sami ▸ Optimized"

    var locationSummary: String {
        var parts: [String] = []
        if photosCount > 0 {
            parts.append("\(photosCount) saved to Photos")
        }
        if filesCount > 0 {
            parts.append("\(filesCount) in \(Self.filesLocationDescription)")
        }
        var summary = parts.isEmpty ? "no output files" : parts.joined(separator: ", ")
        if !failureNotes.isEmpty {
            summary += " — " + failureNotes.joined(separator: "; ")
        }
        return summary
    }
}

// MARK: - Delivery service

/// Moves every (non-hidden) file out of a completed job's staging folder
/// to its user-visible destination.
@MainActor
final class OutputDeliveryService {
    static let optimizedFolderName = String(localized: "Optimized")

    private let photoAdder: any PhotoLibraryAdding
    private let documentsRoot: URL

    init(
        photoAdder: any PhotoLibraryAdding = PHPhotoLibraryAdder(),
        documentsRoot: URL? = nil
    ) {
        self.photoAdder = photoAdder
        self.documentsRoot = documentsRoot
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }

    /// Delivers all visible files in `folder` according to the manifest
    /// (or the bare destination policy when no manifest survives). Photos
    /// failures fall back to Files so nothing is ever stranded invisibly.
    func deliverOutputs(from folder: URL, manifest: StagedJobManifest?) async -> DeliveryReport {
        var report = DeliveryReport()
        let fileManager = FileManager.default

        let contents = (try? fileManager.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        var photosDenied = false
        for fileURL in contents {
            if (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { continue }
            let name = fileURL.lastPathComponent
            let destination = manifest?.destination(forOutput: name)
                ?? OutputDestinationPolicy.destination(filename: name, sourceURL: nil)

            if destination == .photosLibrary, !photosDenied {
                do {
                    try await photoAdder.addToPhotoLibrary(
                        fileURL: fileURL,
                        isVideo: OutputDestinationPolicy.isVideo(filename: name)
                    )
                    try? fileManager.removeItem(at: fileURL)
                    report.photosCount += 1
                    continue
                } catch OutputDeliveryError.photosAccessDenied {
                    photosDenied = true
                    report.failureNotes.append("Photos access denied — saved to \(DeliveryReport.filesLocationDescription) instead (allow \"Add Photos Only\" in Settings ▸ Privacy ▸ Photos)")
                } catch {
                    report.failureNotes.append("Couldn't add \(name) to Photos — saved to \(DeliveryReport.filesLocationDescription) instead")
                }
            }

            // Files destination (or the Photos fallback).
            do {
                try moveToOptimizedFolder(fileURL)
                report.filesCount += 1
            } catch {
                report.failureNotes.append("Couldn't move \(name) out of the staging folder")
            }
        }

        // Clean up: drop the manifest and the folder itself once nothing
        // visible remains, so no hidden bytes survive a delivered job.
        let remaining = (try? fileManager.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? []
        if remaining.isEmpty {
            try? fileManager.removeItem(at: folder)
            report.stagingFolderEmptied = true
        }
        return report
    }

    /// The user-visible destination folder (Documents/Optimized).
    var optimizedFolderURL: URL {
        documentsRoot.appendingPathComponent(Self.optimizedFolderName, isDirectory: true)
    }

    private func moveToOptimizedFolder(_ fileURL: URL) throws {
        let fileManager = FileManager.default
        let destinationFolder = optimizedFolderURL
        try fileManager.createDirectory(at: destinationFolder, withIntermediateDirectories: true)

        let base = (fileURL.lastPathComponent as NSString).deletingPathExtension
        let ext = fileURL.pathExtension
        var candidate = destinationFolder.appendingPathComponent(fileURL.lastPathComponent)
        var counter = 2
        while fileManager.fileExists(atPath: candidate.path) {
            let name = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
            candidate = destinationFolder.appendingPathComponent(name)
            counter += 1
        }
        try fileManager.moveItem(at: fileURL, to: candidate)
    }
}
