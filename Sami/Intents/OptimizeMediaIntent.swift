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
//  intent that goes silent for too long. Two defenses here:
//  1. Real progress — the encoder's fraction is piped into the intent's
//     `progress` (100 sub-units per file), so Shortcuts sees steady
//     forward movement for the entire encode.
//  2. Safety valve — a conversion *predicted* to exceed
//     `SamiIntentServices.longConversionThreshold` (150 s) is not run
//     inline at all; the request is staged into a one-off job on the
//     Shortcuts task queue and the intent returns immediately.
//

import AppIntents
import Foundation
import UniformTypeIdentifiers

/// Foundation.Progress is documented thread-safe but isn't
/// Sendable-annotated; encoders deliver progress from worker threads.
private struct UncheckedProgress: @unchecked Sendable {
    let progress: Progress
}

struct OptimizeMediaOnTheFlyIntent: AppIntent, ProgressReportingIntent {
    static let title: LocalizedStringResource = "Optimize Media"
    static let description = IntentDescription(
        "Optimizes images (JPEG, PNG, GIF, RAW), videos, and PDFs with a Sami preference profile and returns the optimized files. HEIF files are skipped — they're already optimized. Very long video conversions are queued as a Sami job instead.",
        categoryName: "Optimization",
        resultValueName: "Optimized Files"
    )

    /// Progress sub-units per file: lets a single video report fractional,
    /// mid-encode progress (whole percent granularity).
    static let progressUnitsPerFile: Int64 = 100

    @Parameter(
        title: "Media",
        description: "The files to optimize: images, videos, or PDFs.",
        supportedContentTypes: [.image, .jpeg, .png, .gif, .rawImage, .movie, .mpeg4Movie, .quickTimeMovie, .pdf]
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

        let settings = profile?.settings ?? SamiIntentServices.loadSettings()
        let optimizer = SamiIntentServices.makeOptimizer()

        // Safety valve: a conversion predicted to outlive Shortcuts' time
        // budget is handed to the job queue instead of risking a SIGKILL
        // mid-encode. The whole batch goes together so the user gets one
        // job with all their files.
        for file in media {
            if let predicted = await optimizer.predictedConversionSeconds(
                data: file.data, filename: file.filename, settings: settings
            ), predicted > SamiIntentServices.longConversionThreshold {
                let job = try SamiIntentServices.enqueueLongConversionJob(
                    media.map { (data: $0.data, filename: $0.filename) },
                    settings
                )
                return .result(
                    value: [],
                    dialog: IntentDialog(stringLiteral: "Optimizing in Sami — check Job Status for “\(job.name)”.")
                )
            }
        }

        let results = try await Self.optimizeAll(
            media: media,
            settings: settings,
            optimizer: optimizer,
            progress: progress
        )
        let summary = results.count == 1 ? "Optimized 1 file." : "Optimized \(results.count) files."
        return .result(value: results, dialog: IntentDialog(stringLiteral: summary))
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
            progress.completedUnitCount = base + progressUnitsPerFile
        }
        return results
    }
}
