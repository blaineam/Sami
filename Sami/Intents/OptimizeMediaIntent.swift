//
//  OptimizeMediaIntent.swift
//  Sami
//
//  Optimize Media On the Fly — runs files straight through Sami's real
//  optimizers (ImageOptimizer / VideoOptimizer / PDFOptimizer) using a
//  preference profile (the global settings or any job's profile), and
//  returns the optimized files for chaining.
//

import AppIntents
import Foundation
import UniformTypeIdentifiers

struct OptimizeMediaOnTheFlyIntent: AppIntent, ProgressReportingIntent {
    static let title: LocalizedStringResource = "Optimize Media"
    static let description = IntentDescription(
        "Optimizes images (JPEG, PNG, GIF, RAW), videos, and PDFs with a Sami preference profile and returns the optimized files. HEIF files are skipped — they're already optimized.",
        categoryName: "Optimization",
        resultValueName: "Optimized Files"
    )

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
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        guard !media.isEmpty else { throw SamiIntentError.noMedia }

        let settings = profile?.settings ?? SamiIntentServices.loadSettings()
        let optimizer = SamiIntentServices.makeOptimizer()
        progress.totalUnitCount = Int64(media.count)

        var results: [IntentFile] = []
        for file in media {
            let optimized = try await optimizer.optimize(
                data: file.data,
                filename: file.filename,
                settings: settings
            )
            results.append(IntentFile(data: optimized.data, filename: optimized.filename))
            progress.completedUnitCount += 1
        }
        return .result(value: results)
    }
}
