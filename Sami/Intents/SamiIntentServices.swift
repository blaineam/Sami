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
import AVFoundation
import Foundation
import os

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
    /// `onProgress` receives the in-file conversion fraction (0...1):
    /// videos report the real encoder progress; single-step images and
    /// PDFs may never call it (the caller advances per file instead).
    func optimize(
        data: Data,
        filename: String,
        settings: OptimizationSettings,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> (data: Data, filename: String)

    /// Predicted wall-clock conversion time for this file, or nil when the
    /// file isn't a video (or its duration can't be probed). Drives the
    /// Optimize Media safety valve (`SamiIntentServices.longConversionThreshold`).
    func predictedConversionSeconds(data: Data, filename: String, settings: OptimizationSettings) async -> TimeInterval?
}

extension OnTheFlyOptimizing {
    /// Convenience for callers that don't track in-file progress.
    func optimize(data: Data, filename: String, settings: OptimizationSettings) async throws -> (data: Data, filename: String) {
        try await optimize(data: data, filename: filename, settings: settings, onProgress: { _ in })
    }
}

/// Production implementation — dispatches to the real ImageOptimizer /
/// VideoOptimizer / PDFOptimizer based on the file's extension.
final class SamiOnTheFlyOptimizer: OnTheFlyOptimizing {
    private static let rawExtensions: Set<String> = ["dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2"]
    private static let videoExtensions: Set<String> = ["mp4", "mov", "m4v"]

    // MARK: Conversion-time prediction (safety valve)

    /// Seconds of encoding per second of 1080p30 video.
    ///
    /// H.264 and HEVC run on the media engine — roughly real time on the
    /// slowest supported devices and several times faster on anything recent —
    /// so they stay at 1 and ignore resolution.
    ///
    /// AV1 has no hardware encoder on any Apple chip; SVT-AV1 runs on the CPU
    /// and its cost scales with pixels and frames. Measured on an M4 Pro at the
    /// default preset: about 1.2 s per second of synthetic 1080p30, so 2 on a
    /// Mac leaves room for real footage and older machines. A phone has fewer
    /// performance cores and a thermal ceiling, hence 5.
    nonisolated static let hardwareEncodeFactor = 1.0
    #if os(iOS)
    nonisolated static let av1SecondsPerSecondAt1080p30 = 5.0
    #else
    nonisolated static let av1SecondsPerSecondAt1080p30 = 2.0
    #endif

    func predictedConversionSeconds(data: Data, filename: String, settings: OptimizationSettings) async -> TimeInterval? {
        await Self.predictSeconds(data: data, filename: filename, settings: settings)
    }

    /// Off the main actor: it writes the bytes out to probe them.
    @concurrent
    nonisolated static func predictSeconds(
        data: Data, filename: String, settings: OptimizationSettings
    ) async -> TimeInterval? {
        let ext = (filename as NSString).pathExtension.lowercased()
        guard MediaTypes.videoExtensions.contains(ext), ["mp4", "mov", "m4v"].contains(ext) else {
            return nil
        }

        // Probe the container — a metadata read, not a decode.
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SamiIntentProbe-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        } catch { return nil }
        defer { try? FileManager.default.removeItem(at: workDir) }

        let probeURL = workDir.appendingPathComponent("probe.\(ext)")
        guard (try? data.write(to: probeURL)) != nil else { return nil }
        let asset = AVURLAsset(url: probeURL)
        guard let duration = try? await asset.load(.duration),
              duration.isNumeric else { return nil }

        guard settings.videoCodec == .av1 else {
            return duration.seconds * hardwareEncodeFactor
        }

        // Software AV1: cost follows the pixels and frames actually encoded,
        // after the resolution and frame-rate caps.
        var pixelRatio = 1.0
        var rateRatio = 1.0
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let natural = try? await track.load(.naturalSize),
           let transform = try? await track.load(.preferredTransform) {
            let shown = natural.applying(transform)
            let target = VideoOptimizer().calculateTargetResolution(
                source: CGSize(width: abs(shown.width), height: abs(shown.height)),
                maxResolution: settings.maxVideoResolution)
            pixelRatio = Double(target.width * target.height) / (1920 * 1080)
            if let fps = try? await track.load(.nominalFrameRate), fps > 0 {
                let capped = min(Double(fps), Double(settings.maxFrameRate.value ?? fps))
                rateRatio = capped / 30
            }
        }
        // Floors, because an encoder has fixed costs a tiny frame does not
        // shrink.
        return duration.seconds * av1SecondsPerSecondAt1080p30
            * max(0.15, pixelRatio) * max(0.5, rateRatio)
    }

    func optimize(
        data: Data,
        filename: String,
        settings: OptimizationSettings,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> (data: Data, filename: String) {
        let ext = (filename as NSString).pathExtension.lowercased()
        let base = (filename as NSString).deletingPathExtension
        let outBase = base.isEmpty ? "Media" : base

        switch ext {
        case "jpg", "jpeg":
            // Named from the result rather than the source: these returned a
            // .jpg holding HEIF bytes before, which Shortcuts then handed on.
            let out = try await ImageOptimizer().optimize(data: data, sourceType: .jpeg, settings: settings)
            return (out.data, "\(outBase) (optimized).\(out.fileExtension)")
        case "png":
            let out = try await ImageOptimizer().optimize(data: data, sourceType: .png, settings: settings)
            return (out.data, "\(outBase) (optimized).\(out.fileExtension)")
        case "gif":
            // GIF keeps its own container — the optimizer re-encodes it as GIF.
            let out = try await ImageOptimizer().optimizeImage(data: data, sourceType: .gif, settings: settings)
            return (out, "\(outBase) (optimized).gif")
        case "webp":
            // Stays WebP — still or animated — or is not touched at all; see
            // `ImageOptimizer.optimizeWebP`. A result that is not smaller is
            // refused as well as an unchanged one: an animated WebP is now
            // re-encoded, and a re-encode can come out larger than a file that
            // was already well compressed, which is not an optimization.
            let out = try await ImageOptimizer().optimize(data: data, sourceType: .webp, settings: settings)
            guard out.data != data, out.data.count < data.count else {
                throw SamiIntentError.alreadyOptimized(filename)
            }
            return (out.data, "\(outBase) (optimized).webp")
        case _ where Self.rawExtensions.contains(ext):
            let out = try await ImageOptimizer().optimize(data: data, sourceType: .raw, settings: settings)
            return (out.data, "\(outBase) (optimized).\(out.fileExtension)")
        case "pdf":
            let out = try await PDFOptimizer().optimizePDF(data: data, quality: settings.pdfImageQuality)
            return (out, "\(outBase) (optimized).pdf")
        case _ where Self.videoExtensions.contains(ext):
            return try await optimizeVideo(data: data, ext: ext, outBase: outBase, settings: settings, onProgress: onProgress)
        case "heic", "heif":
            throw SamiIntentError.alreadyOptimized(filename)
        default:
            throw SamiIntentError.unsupportedMediaType(ext)
        }
    }

    private func optimizeVideo(
        data: Data,
        ext: String,
        outBase: String,
        settings: OptimizationSettings,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> (data: Data, filename: String) {
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SamiIntent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let inputURL = workDir.appendingPathComponent("input.\(ext)")
        try data.write(to: inputURL)

        let outputURL = try await VideoOptimizer().optimizeVideo(
            at: inputURL,
            settings: settings,
            outputDirectory: workDir,
            progressCallback: onProgress
        )
        let outData = try Data(contentsOf: outputURL)
        // The optimizer names its output for its container — MP4 for H.264
        // and AV1, QuickTime for HEVC — so the name comes from there.
        let outExt = outputURL.pathExtension.isEmpty ? "mov" : outputURL.pathExtension
        return (outData, "\(outBase) (optimized).\(outExt)")
    }
}

// MARK: - Service locator (tests swap these)

enum SamiIntentServices {
    /// Safety-valve threshold for Optimize Media on the fly: when a single
    /// conversion is *predicted* to take longer than this, the whole request
    /// is handed to the job queue (a one-off folder job over staged copies)
    /// instead of converting inline. Shortcuts kills foreground app intents
    /// after roughly 3 minutes without completion; 2.5 minutes leaves margin
    /// for file I/O and the rest of the batch. Strictly greater-than: a
    /// prediction of exactly 150 s still runs inline.
    static let longConversionThreshold: TimeInterval = 150

    static var jobStore: JobStoring = KeychainJobStore()
    static var makeOptimizer: () -> OnTheFlyOptimizing = { SamiOnTheFlyOptimizer() }
    /// Safety-valve seam — stages the files, creates a one-off folder job,
    /// saves it, and enqueues it for the app. `fallbackReason` is non-nil
    /// when this queueing is the fallback from a refused continued-
    /// processing submission; it's recorded on the activity board and
    /// surfaced in a notification so the failure is never silent (QA
    /// round 2, bug 1). Tests record instead.
    @MainActor static var enqueueLongConversionJob: (
        _ files: [(data: Data, filename: String, sourceURL: URL?)],
        _ settings: OptimizationSettings,
        _ fallbackReason: String?
    ) throws -> TaskDefinition = { files, settings, fallbackReason in
        try OneOffShortcutJobFactory.makeAndEnqueue(files: files, settings: settings, fallbackReason: fallbackReason)
    }
    @MainActor static var loadSettings: () -> OptimizationSettings = { OptimizationSettings.load() }
    @MainActor static var saveSettings: (OptimizationSettings) -> Void = { $0.save() }
    @MainActor static var queuedJobIDs: () -> Set<UUID> = {
        Set(ShortcutTaskQueue.shared.getQueue().map(\.taskId))
    }

    // MARK: Continued processing (iOS 26 BGContinuedProcessingTask)

    /// Whether the platform can run the long-conversion path as a continued-
    /// processing task (system progress pill). True on iOS — the actual
    /// submission still uses `.fail` strategy, so a loaded system degrades to
    /// the queued-job path at submit time. BGContinuedProcessingTask is
    /// API_UNAVAILABLE on macOS.
    @MainActor static var continuedProcessingSupported: () -> Bool = {
        #if os(iOS)
        return true
        #else
        return false
        #endif
    }

    /// Stages the files as a one-off job and starts it inside a continued-
    /// processing task. Throws when the system rejects the submission — the
    /// staged job is rolled back first, so the caller can fall back to
    /// `enqueueLongConversionJob` without leaving a duplicate.
    @MainActor static var startContinuedOptimization: (
        _ files: [(data: Data, filename: String, sourceURL: URL?)],
        _ settings: OptimizationSettings
    ) throws -> TaskDefinition = { files, settings in
        #if os(iOS)
        let staged = try OneOffShortcutJobFactory.makeStagedJob(files: files, settings: settings)
        do {
            // Ask for notification permission while we're foregrounded —
            // the completion notification is the user's "it's done" signal.
            Task { _ = await NotificationService.shared.requestPermission() }
            try ContinuedOptimizationRunner.shared.start(
                job: staged.job,
                folder: staged.folder,
                files: staged.filenames,
                settings: settings
            )
            return staged.job
        } catch {
            shortcutJobLog.error("Continued-processing start failed for staged job \(staged.job.id, privacy: .public): \(error, privacy: .public) — rolling back the staged job")
            OneOffShortcutJobFactory.discardStagedJob(staged.job, folder: staged.folder)
            throw error
        }
        #else
        throw ContinuedProcessingError.unsupported
        #endif
    }

    /// Ad-hoc (shortcut-initiated) job activity for Get Job Status and the
    /// in-app job list. Tests inject recorded activities.
    @MainActor static var jobActivity: (UUID) -> ShortcutJobActivity? = {
        ShortcutJobActivityBoard.shared.activity(for: $0)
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
