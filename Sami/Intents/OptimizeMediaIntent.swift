//
//  OptimizeMediaIntent.swift
//  Sami
//
//  Optimize Media On the Fly — runs files straight through Sami's real
//  optimizers (ImageOptimizer / VideoOptimizer / PDFOptimizer) using a
//  preference profile (the global settings or any job's profile), and
//  returns the optimized files for chaining.
//
//  Long videos are the timeout hazard: Shortcuts kills a foreground app
//  intent that goes silent for too long. Three defenses here:
//  1. Real progress — the encoder's fraction is piped into the intent's
//     `progress` (100 sub-units per file), so Shortcuts sees steady
//     forward movement for the entire encode.
//  2. Continued processing (iOS 26) — a conversion *predicted* to exceed
//     `SamiIntentServices.longConversionThreshold` (150 s) is run inside
//     a BGContinuedProcessingTask: the system shows its progress pill,
//     the intent returns immediately, and a notification fires when the
//     encode finishes. If the intent is running backgrounded it first
//     hops to the foreground (`continueInForeground`) because continued-
//     processing requests are submitted on behalf of the foreground app.
//  3. Safety valve — when continued processing is unavailable (macOS, the
//     system refuses the submission, or the foreground hop is declined),
//     the request is staged into a one-off job on the Shortcuts task
//     queue (build-34 behavior) and the intent returns immediately.
//

import AppIntents
import Foundation
import os
import UniformTypeIdentifiers

/// Foundation.Progress is documented thread-safe but isn't
/// Sendable-annotated; encoders deliver progress from worker threads.
private struct UncheckedProgress: @unchecked Sendable {
    let progress: Progress
}

struct OptimizeMediaOnTheFlyIntent: AppIntent, ProgressReportingIntent {
    static let title: LocalizedStringResource = "Optimize Media"
    static let description = IntentDescription(
        "Optimizes images (JPEG, PNG, GIF, RAW), videos, and PDFs with a Sami preference profile and returns the optimized files. HEIF files are skipped — they're already optimized. Very long video conversions continue in the background as a Sami job (watch the progress pill in the status bar; you'll get a notification when they finish).",
        categoryName: "Optimization",
        resultValueName: "Optimized Files"
    )

    /// Runs in the background like before, but may dynamically continue in
    /// the foreground: submitting a BGContinuedProcessingTask (the long-
    /// video path) must happen on behalf of the foregrounded app.
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]

    /// Progress sub-units per file: lets a single video report fractional,
    /// mid-encode progress (whole percent granularity).
    static let progressUnitsPerFile: Int64 = 100

    @Parameter(
        title: "Media",
        description: "The files to optimize: images, videos, or PDFs.",
        supportedContentTypes: [.image, .jpeg, .png, .gif, .webP, .rawImage, .movie, .mpeg4Movie, .quickTimeMovie, .pdf]
    )
    var media: [IntentFile]

    @Parameter(
        title: "Profile",
        description: "The preference profile to optimize with. Defaults to your global settings."
    )
    var profile: PreferenceProfileEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Optimize \(\.$media) with \(\.$profile)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> & ProvidesDialog {
        guard !media.isEmpty else { throw SamiIntentError.noMedia }

        // Free tier: the commit point for an intent is here, where its files are accepted for optimizing. Only
        // what fits the month's free allowance goes ahead; the rest is reported, not silently dropped.
        let admission = await SamiSuite.shared.admitBatch(media.map { SamiItemID.data($0.data) })
        guard !admission.admitted.isEmpty else { throw SamiItemLimitError() }
        let admittedMedia = Self.admittedFiles(media, admitted: admission)
        let skippedForLimit = media.count - admittedMedia.count

        let settings = profile?.settings ?? SamiIntentServices.loadSettings()
        let optimizer = SamiIntentServices.makeOptimizer()

        // Safety valve: a conversion predicted to outlive Shortcuts' time
        // budget is never run inline (SIGKILL mid-encode). Preferred path is
        // an iOS 26 continued-processing task (system progress pill +
        // completion notification); fallback is the build-34 queued job. The
        // whole batch goes together so the user gets one job with all files.
        for file in admittedMedia {
            if let predicted = await optimizer.predictedConversionSeconds(
                data: file.data, filename: file.filename, settings: settings
            ), predicted > SamiIntentServices.longConversionThreshold {
                let mode = systemContext.currentMode
                shortcutJobLog.info("Long conversion predicted (\(Int(predicted))s) for \(file.filename, privacy: .public); mode=\(String(describing: mode), privacy: .public)")
                let dialog = try await Self.handleLongConversion(
                    // Source URL captured for output delivery (bug 3): a
                    // Photos-sourced file goes back to Photos when done.
                    files: admittedMedia.map { (data: $0.data, filename: $0.filename, sourceURL: $0.fileURL) },
                    settings: settings,
                    predictedSeconds: predicted,
                    isForeground: mode == .foreground,
                    canContinueInForeground: mode.canContinueInForeground,
                    requestForegroundHop: {
                        try await continueInForeground(
                            IntentDialog(stringLiteral: "Sami needs to open to continue optimizing in the background."),
                            alwaysConfirm: false
                        )
                    }
                )
                return .result(value: [], dialog: skippedForLimit > 0
                    ? IntentDialog(stringLiteral: "Optimizing \(admittedMedia.count) in the background. " + SamiSuite.itemLimitNote(skipped: skippedForLimit))
                    : dialog)
            }
        }

        let results = try await Self.optimizeAll(
            media: admittedMedia,
            settings: settings,
            optimizer: optimizer,
            progress: progress
        )
        let summary = results.count == 1 ? "Optimized 1 file." : "Optimized \(results.count) files."
        let note = skippedForLimit > 0 ? " " + SamiSuite.itemLimitNote(skipped: skippedForLimit) : ""
        return .result(value: results, dialog: IntentDialog(stringLiteral: summary + note))
    }

    /// The files whose ids were admitted, in order. A repeated id is the same item, so every copy goes through.
    static func admittedFiles(_ files: [IntentFile], admitted: SamiItemAllowance.Split) -> [IntentFile] {
        let skipped = admitted.skipped
        guard !skipped.isEmpty else { return files }
        var remainingSkips = skipped.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        return files.filter { file in
            let id = SamiItemID.data(file.data)
            if let left = remainingSkips[id], left > 0 { remainingSkips[id] = left - 1; return false }
            return true
        }
    }

    /// Long-conversion dispatch. Static with the execution-mode flags and
    /// the foreground hop injected so tests can exercise the full decision
    /// matrix hermetically (`systemContext`/`continueInForeground` can't be
    /// mocked). Side effects go through the SamiIntentServices seams.
    ///
    /// Order of preference:
    /// 1. Continued processing (after a foreground hop if needed) — system
    ///    progress pill, completion notification.
    /// 2. Queued one-off job (build-34 path) whenever the hop is declined,
    ///    the submission is rejected, or the platform has no continued
    ///    processing. Only this path's errors propagate: there is no
    ///    further fallback behind it.
    @MainActor
    static func handleLongConversion(
        files: [(data: Data, filename: String, sourceURL: URL?)],
        settings: OptimizationSettings,
        predictedSeconds: TimeInterval,
        isForeground: Bool,
        canContinueInForeground: Bool,
        requestForegroundHop: () async throws -> Void
    ) async throws -> IntentDialog {
        let decision = LongEncodePolicy.decision(
            predictedSeconds: predictedSeconds,
            threshold: SamiIntentServices.longConversionThreshold,
            continuedProcessingSupported: SamiIntentServices.continuedProcessingSupported(),
            isForeground: isForeground,
            canContinueInForeground: canContinueInForeground
        )
        shortcutJobLog.info("Long-conversion decision: \(String(describing: decision), privacy: .public)")

        // Why the queued path was taken, in user-facing words. nil = queued
        // by policy (not a failure) — no fallback notification then.
        var fallbackReason: String?

        if case .continuedProcessing(let needsForegroundHop) = decision {
            var hopSucceeded = true
            if needsForegroundHop {
                do {
                    try await requestForegroundHop()
                    shortcutJobLog.info("Foreground hop succeeded")
                } catch {
                    hopSucceeded = false
                    fallbackReason = "Sami couldn't open"
                    shortcutJobLog.error("Foreground hop declined/failed: \(error, privacy: .public)")
                }
            }
            if hopSucceeded {
                do {
                    let job = try SamiIntentServices.startContinuedOptimization(files, settings)
                    let what = files.count == 1 ? "“\(files[0].filename)”" : "\(files.count) files"
                    return IntentDialog(stringLiteral:
                        "Optimizing \(what) in the background — progress shows in the status bar, and you'll get a notification when it's done. The job is listed in Sami as “\(job.name)”."
                    )
                } catch {
                    // System refused the task (simulator/unsupported device,
                    // load, rate limit, registration race, …) — degrade to
                    // the queued job below, VISIBLY: the reason lands on the
                    // activity board and in a notification.
                    fallbackReason = Self.fallbackReason(for: error)
                }
            }
        }

        let job = try SamiIntentServices.enqueueLongConversionJob(files, settings, fallbackReason)
        if fallbackReason != nil {
            return IntentDialog(stringLiteral:
                "Sami couldn't start this in the background, so it was queued as “\(job.name)” and will run in Sami — open Sami to watch its progress."
            )
        }
        return IntentDialog(stringLiteral:
            "This is a long conversion, so it was saved in Sami as “\(job.name)”. It runs the next time you open Sami — you can check it there or with the Get Job Status action."
        )
    }

    /// Short, user-facing reason a continued-processing submission failed.
    static func fallbackReason(for error: Error) -> String {
        switch error {
        case ContinuedProcessingError.registrationFailed:
            return "task registration was refused"
        case ContinuedProcessingError.unsupported:
            return "not supported on this device"
        default:
            let ns = error as NSError
            return "\(ns.domain) \(ns.code)"
        }
    }

    /// Drives the optimizer over every file, mapping each file's encoder
    /// fraction (0...1) onto `progress` as 100 sub-units per file. Static
    /// and Progress-injected so tests can observe the exact units reported
    /// mid-conversion.
    @MainActor
    static func optimizeAll(
        media: [IntentFile],
        settings: OptimizationSettings,
        optimizer: any OnTheFlyOptimizing,
        progress: Progress
    ) async throws -> [IntentFile] {
        progress.totalUnitCount = progressUnitsPerFile * Int64(media.count)
        progress.completedUnitCount = 0

        var results: [IntentFile] = []
        for (index, file) in media.enumerated() {
            let base = Int64(index) * progressUnitsPerFile
            let box = UncheckedProgress(progress: progress)
            let optimized = try await optimizer.optimize(
                data: file.data,
                filename: file.filename,
                settings: settings,
                onProgress: { fraction in
                    let clamped = min(max(fraction, 0), 1)
                    let units = base + Int64(clamped * Double(progressUnitsPerFile))
                    // Monotonic, and at most one update per whole unit:
                    // encoders can call back hundreds of times a second,
                    // while Shortcuts only needs steady forward movement
                    // to keep the intent alive.
                    if units > box.progress.completedUnitCount {
                        box.progress.completedUnitCount = units
                    }
                }
            )
            results.append(IntentFile(data: optimized.data, filename: optimized.filename))
            await CloudStatsService.record(
                original: file.data.count, optimized: optimized.data.count, filename: file.filename)
            progress.completedUnitCount = base + progressUnitsPerFile
        }
        return results
    }
}
