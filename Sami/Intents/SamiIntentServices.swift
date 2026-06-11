//
//  SamiIntentServices.swift
//  Sami
//
//  Testable façades the App Intents resolve their dependencies from:
//  the job (task) store, the global optimization settings, the
//  on-the-fly media optimizer, and the Shortcuts task queue. Tests
//  inject mocks; production uses the real services.
//

import AppIntents
import Foundation

// MARK: - Errors

enum SamiIntentError: Error, CustomLocalizedStringResourceConvertible {
    case noMedia
    case unsupportedMediaType(String)
    case alreadyOptimized(String)
    case optimizationFailed(String)
    case jobNotFound
    case invalidValue(String, hint: String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noMedia:
            return "No media files were provided."
        case .unsupportedMediaType(let ext):
            return "Sami can't optimize \".\(ext)\" files. Supported: JPEG, PNG, GIF, RAW, video, and PDF."
        case .alreadyOptimized(let name):
            return "\(name) is already in an optimized format (HEIF)."
        case .optimizationFailed(let name):
            return "Sami couldn't optimize \(name)."
        case .jobNotFound:
            return "That job no longer exists. Open Sami to see your current jobs."
        case .invalidValue(let value, let hint):
            return "\"\(value)\" isn't valid. \(hint)"
        }
    }
}

// MARK: - Job store

protocol JobStoring {
    func loadAll() -> [TaskDefinition]
    func saveAll(_ jobs: [TaskDefinition])
}

/// Production store — TaskDefinition's Keychain-backed persistence.
struct KeychainJobStore: JobStoring {
    func loadAll() -> [TaskDefinition] { TaskDefinition.loadAll() }
    func saveAll(_ jobs: [TaskDefinition]) { TaskDefinition.saveAll(jobs) }
}

// MARK: - On-the-fly optimizer

protocol OnTheFlyOptimizing {
    /// Optimizes a single media file's bytes with the given settings and
    /// returns the optimized bytes plus a suggested output filename.
    func optimize(data: Data, filename: String, settings: OptimizationSettings) async throws -> (data: Data, filename: String)
}

/// Production implementation — dispatches to the real ImageOptimizer /
/// VideoOptimizer / PDFOptimizer based on the file's extension.
final class SamiOnTheFlyOptimizer: OnTheFlyOptimizing {
    private static let rawExtensions: Set<String> = ["dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2"]
    private static let videoExtensions: Set<String> = ["mp4", "mov", "m4v"]

    func optimize(data: Data, filename: String, settings: OptimizationSettings) async throws -> (data: Data, filename: String) {
        let ext = (filename as NSString).pathExtension.lowercased()
        let base = (filename as NSString).deletingPathExtension
        let outBase = base.isEmpty ? "Media" : base

        switch ext {
        case "jpg", "jpeg":
            let out = try await ImageOptimizer().optimizeImage(data: data, sourceType: .jpeg, settings: settings)
            return (out, "\(outBase) (optimized).jpg")
        case "png":
            let out = try await ImageOptimizer().optimizeImage(data: data, sourceType: .png, settings: settings)
            return (out, "\(outBase) (optimized).png")
        case "gif":
            let out = try await ImageOptimizer().optimizeImage(data: data, sourceType: .gif, settings: settings)
            return (out, "\(outBase) (optimized).gif")
        case _ where Self.rawExtensions.contains(ext):
            let out = try await ImageOptimizer().optimizeImage(data: data, sourceType: .raw, settings: settings)
            return (out, "\(outBase) (optimized).heic")
        case "pdf":
            let out = try await PDFOptimizer().optimizePDF(data: data, quality: settings.pdfImageQuality)
            return (out, "\(outBase) (optimized).pdf")
        case _ where Self.videoExtensions.contains(ext):
            return try await optimizeVideo(data: data, ext: ext, outBase: outBase, settings: settings)
        case "heic", "heif":
            throw SamiIntentError.alreadyOptimized(filename)
        default:
            throw SamiIntentError.unsupportedMediaType(ext)
        }
    }

    private func optimizeVideo(data: Data, ext: String, outBase: String, settings: OptimizationSettings) async throws -> (data: Data, filename: String) {
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SamiIntent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let inputURL = workDir.appendingPathComponent("input.\(ext)")
        try data.write(to: inputURL)

        let outputURL = try await VideoOptimizer().optimizeVideo(
            at: inputURL,
            settings: settings,
            outputDirectory: workDir
        )
        let outData = try Data(contentsOf: outputURL)
        let outExt = settings.videoCodec == .h264 ? "mp4" : "mov"
        return (outData, "\(outBase) (optimized).\(outExt)")
    }
}

// MARK: - Service locator (tests swap these)

enum SamiIntentServices {
    static var jobStore: JobStoring = KeychainJobStore()
    static var makeOptimizer: () -> OnTheFlyOptimizing = { SamiOnTheFlyOptimizer() }
    @MainActor static var loadSettings: () -> OptimizationSettings = { OptimizationSettings.load() }
    @MainActor static var saveSettings: (OptimizationSettings) -> Void = { $0.save() }
    @MainActor static var queuedJobIDs: () -> Set<UUID> = {
        Set(ShortcutTaskQueue.shared.getQueue().map(\.taskId))
    }
}

// MARK: - AppEnum conformances for Sami's real model enums
//
// The project's default actor isolation is MainActor; AppEnum requires a
// nonisolated (Sendable) conformance, hence `nonisolated extension`.

nonisolated extension TimeWindow: AppEnum {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { TypeDisplayRepresentation(name: "Time Window") }
    static var caseDisplayRepresentations: [TimeWindow: DisplayRepresentation] {
        [
            .immediately: "No Minimum", .oneWeek: "1 Week", .twoWeeks: "2 Weeks",
            .oneMonth: "1 Month", .threeMonths: "3 Months", .sixMonths: "6 Months", .oneYear: "1 Year",
        ]
    }
}

nonisolated extension VideoCodec: AppEnum {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { TypeDisplayRepresentation(name: "Video Codec") }
    static var caseDisplayRepresentations: [VideoCodec: DisplayRepresentation] {
        [.h264: "H.264", .hevc: "H.265 / HEVC", .av1: "AV1"]
    }
}

nonisolated extension VideoResolution: AppEnum {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { TypeDisplayRepresentation(name: "Max Video Resolution") }
    static var caseDisplayRepresentations: [VideoResolution: DisplayRepresentation] {
        [.uhd8k: "8K", .uhd4k: "4K", .fhd1080: "1080p", .hd720: "720p", .sd480: "480p"]
    }
}

nonisolated extension MaxFrameRate: AppEnum {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { TypeDisplayRepresentation(name: "Max Frame Rate") }
    static var caseDisplayRepresentations: [MaxFrameRate: DisplayRepresentation] {
        [.unlimited: "Unlimited", .fps120: "120 fps", .fps60: "60 fps", .fps30: "30 fps", .fps24: "24 fps"]
    }
}

nonisolated extension ResourceUsageLevel: AppEnum {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { TypeDisplayRepresentation(name: "Resource Usage") }
    static var caseDisplayRepresentations: [ResourceUsageLevel: DisplayRepresentation] {
        [.low: "Low", .normal: "Normal", .unlimited: "Maximum"]
    }
}
