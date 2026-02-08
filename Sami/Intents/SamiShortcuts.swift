import AppIntents
import SwiftUI
import SwiftData

// MARK: - App Shortcuts Provider

struct SamiShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OptimizeLibraryIntent(),
            phrases: [
                "Optimize photos with \(.applicationName)",
                "Compress photos in \(.applicationName)",
                "Free up space with \(.applicationName)"
            ],
            shortTitle: "Optimize Photos",
            systemImageName: "photo.stack"
        )

        AppShortcut(
            intent: AnalyzeLibraryIntent(),
            phrases: [
                "Analyze photos with \(.applicationName)",
                "Check photo storage with \(.applicationName)",
                "How much space can \(.applicationName) save"
            ],
            shortTitle: "Analyze Library",
            systemImageName: "chart.bar"
        )
    }
}

// MARK: - Time Window Enum for Intents

enum TimeWindowEnum: String, AppEnum {
    case oneWeek = "1 Week"
    case twoWeeks = "2 Weeks"
    case oneMonth = "1 Month"
    case threeMonths = "3 Months"
    case sixMonths = "6 Months"
    case oneYear = "1 Year"

    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Time Window")
    }

    static var caseDisplayRepresentations: [TimeWindowEnum: DisplayRepresentation] {
        [
            .oneWeek: "1 Week",
            .twoWeeks: "2 Weeks",
            .oneMonth: "1 Month",
            .threeMonths: "3 Months",
            .sixMonths: "6 Months",
            .oneYear: "1 Year"
        ]
    }

    var toTimeWindow: TimeWindow {
        switch self {
        case .oneWeek: return .oneWeek
        case .twoWeeks: return .twoWeeks
        case .oneMonth: return .oneMonth
        case .threeMonths: return .threeMonths
        case .sixMonths: return .sixMonths
        case .oneYear: return .oneYear
        }
    }
}

// MARK: - Optimize Library Intent

struct OptimizeLibraryIntent: AppIntent {
    static var title: LocalizedStringResource = "Optimize Photo Library"
    static var description = IntentDescription("Compress large photos and videos to save storage space")

    @Parameter(title: "Time Window", default: .oneMonth)
    var timeWindow: TimeWindowEnum

    @Parameter(title: "Include Videos", default: true)
    var includeVideos: Bool

    @Parameter(title: "Dry Run (Analysis Only)", default: false)
    var dryRun: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Optimize media older than \(\.$timeWindow)") {
            \.$includeVideos
            \.$dryRun
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        var settings = await MainActor.run { OptimizationSettings.load() }
        settings.timeWindow = timeWindow.toTimeWindow

        let photosService = PhotosService()
        let store = try await createStore()
        let optimizedIdentifiers = try await store.getOptimizedIdentifiers()

        let assets = try await photosService.fetchOptimizableAssets(
            settings: settings,
            optimizedIdentifiers: optimizedIdentifiers
        )

        // Filter videos if needed
        let filteredAssets = includeVideos ? assets : assets.filter { $0.isImage }

        if filteredAssets.isEmpty {
            return .result(value: "No media found to optimize")
        }

        if dryRun {
            // Just analyze
            let totalSize = filteredAssets.reduce(0) { $0 + $1.fileSize }
            let estimatedSavings = Int64(Double(totalSize) * 0.4) // Rough estimate
            let formattedSavings = ByteCountFormatter.string(fromByteCount: estimatedSavings, countStyle: .file)
            return .result(value: "Found \(filteredAssets.count) items. Estimated savings: \(formattedSavings)")
        }

        // Perform optimization
        let imageOptimizer = ImageOptimizer()
        let videoOptimizer = VideoOptimizer()

        var successCount = 0
        var totalSaved: Int64 = 0

        for asset in filteredAssets {
            do {
                if asset.isImage {
                    let (data, _) = try await photosService.requestImageData(for: asset.phAsset)
                    let optimizedData = try await imageOptimizer.optimizeImage(
                        data: data,
                        sourceType: asset.resourceType,
                        settings: settings
                    )
                    try await photosService.replaceAsset(asset.phAsset, withImageData: optimizedData)
                    totalSaved += asset.fileSize - Int64(optimizedData.count)

                    try await store.recordOptimization(
                        assetIdentifier: asset.id,
                        originalSize: asset.fileSize,
                        optimizedSize: Int64(optimizedData.count),
                        compressionType: asset.resourceType
                    )

                } else if asset.isVideo && includeVideos {
                    let videoURL = try await photosService.requestVideoURL(for: asset.phAsset)
                    let outputDir = FileManager.default.temporaryDirectory
                    let optimizedURL = try await videoOptimizer.optimizeVideo(
                        at: videoURL,
                        settings: settings,
                        outputDirectory: outputDir
                    )

                    let optimizedSize = try FileManager.default.attributesOfItem(atPath: optimizedURL.path)[.size] as? Int64 ?? 0
                    try await photosService.replaceAsset(asset.phAsset, withVideoURL: optimizedURL)
                    totalSaved += asset.fileSize - optimizedSize

                    try await store.recordOptimization(
                        assetIdentifier: asset.id,
                        originalSize: asset.fileSize,
                        optimizedSize: optimizedSize,
                        compressionType: .video
                    )

                    try? FileManager.default.removeItem(at: optimizedURL)
                }

                successCount += 1
            } catch {
                // Continue with next asset
                print("Failed to optimize asset: \(error)")
            }
        }

        let formattedSaved = ByteCountFormatter.string(fromByteCount: totalSaved, countStyle: .file)
        return .result(value: "Optimized \(successCount) items. Saved \(formattedSaved)")
    }

    private func createStore() async throws -> OptimizedAssetStore {
        let schema = Schema([OptimizedAssetRecord.self])
        let config = ModelConfiguration(schema: schema)
        let container = try ModelContainer(for: schema, configurations: [config])
        return OptimizedAssetStore(modelContainer: container)
    }
}

// MARK: - Analyze Library Intent

struct AnalyzeLibraryIntent: AppIntent {
    static var title: LocalizedStringResource = "Analyze Photo Library"
    static var description = IntentDescription("Check how much storage space can be saved by optimizing media")

    @Parameter(title: "Time Window", default: .oneMonth)
    var timeWindow: TimeWindowEnum

    @Parameter(title: "Include Videos", default: true)
    var includeVideos: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Analyze media older than \(\.$timeWindow)") {
            \.$includeVideos
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        var settings = await MainActor.run { OptimizationSettings.load() }
        settings.timeWindow = timeWindow.toTimeWindow

        let photosService = PhotosService()
        let store = try await createStore()
        let optimizedIdentifiers = try await store.getOptimizedIdentifiers()

        let assets = try await photosService.fetchOptimizableAssets(
            settings: settings,
            optimizedIdentifiers: optimizedIdentifiers
        )

        let filteredAssets = includeVideos ? assets : assets.filter { $0.isImage }

        if filteredAssets.isEmpty {
            return .result(value: "No media found that can be optimized")
        }

        let totalSize = filteredAssets.reduce(0) { $0 + $1.fileSize }
        let imageCount = filteredAssets.filter { $0.isImage }.count
        let videoCount = filteredAssets.filter { $0.isVideo }.count

        // Estimate savings
        var estimatedSavings: Int64 = 0
        for asset in filteredAssets {
            switch asset.resourceType {
            case .raw:
                estimatedSavings += Int64(Double(asset.fileSize) * 0.85)
            case .jpeg:
                estimatedSavings += Int64(Double(asset.fileSize) * 0.3)
            case .png:
                estimatedSavings += Int64(Double(asset.fileSize) * 0.6)
            case .gif:
                estimatedSavings += Int64(Double(asset.fileSize) * 0.4)
            case .video:
                estimatedSavings += Int64(Double(asset.fileSize) * 0.5)
            default:
                break
            }
        }

        let formattedSize = ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file)
        let formattedSavings = ByteCountFormatter.string(fromByteCount: estimatedSavings, countStyle: .file)

        var summary = "Found \(filteredAssets.count) items (\(formattedSize))"
        if imageCount > 0 { summary += "\n• \(imageCount) images" }
        if videoCount > 0 { summary += "\n• \(videoCount) videos" }
        summary += "\nEstimated savings: \(formattedSavings)"

        return .result(value: summary)
    }

    private func createStore() async throws -> OptimizedAssetStore {
        let schema = Schema([OptimizedAssetRecord.self])
        let config = ModelConfiguration(schema: schema)
        let container = try ModelContainer(for: schema, configurations: [config])
        return OptimizedAssetStore(modelContainer: container)
    }
}

// MARK: - Optimize Folder Intent

struct OptimizeFolderIntent: AppIntent {
    static var title: LocalizedStringResource = "Optimize Folder"
    static var description = IntentDescription("Compress media files in a selected folder")

    @Parameter(title: "Folder")
    var folder: IntentFile?

    @Parameter(title: "Dry Run (Analysis Only)", default: false)
    var dryRun: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Optimize media in \(\.$folder)") {
            \.$dryRun
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let folder = folder, let url = folder.fileURL else {
            return .result(value: "No folder selected")
        }

        let settings = await MainActor.run { OptimizationSettings.load() }
        let folderService = FolderService()

        let assets = try await folderService.scanFolder(
            at: url,
            settings: settings,
            optimizedPaths: []
        )

        if assets.isEmpty {
            return .result(value: "No optimizable files found in folder")
        }

        let totalSize = assets.reduce(0) { $0 + $1.fileSize }

        if dryRun {
            let formattedSize = ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file)
            let estimatedSavings = Int64(Double(totalSize) * 0.4)
            let formattedSavings = ByteCountFormatter.string(fromByteCount: estimatedSavings, countStyle: .file)
            return .result(value: "Found \(assets.count) files (\(formattedSize)). Estimated savings: \(formattedSavings)")
        }

        // Perform optimization
        let imageOptimizer = ImageOptimizer()
        let videoOptimizer = VideoOptimizer()
        let pdfOptimizer = PDFOptimizer()

        var successCount = 0
        var totalSaved: Int64 = 0

        for asset in assets {
            do {
                let result = try await folderService.optimizeFileInPlace(
                    at: asset.url,
                    settings: settings,
                    imageOptimizer: imageOptimizer,
                    videoOptimizer: videoOptimizer,
                    pdfOptimizer: pdfOptimizer,
                    backupService: nil
                )

                if result.success {
                    successCount += 1
                    totalSaved += result.bytesSaved
                }
            } catch {
                print("Failed to optimize \(asset.fileName): \(error)")
            }
        }

        let formattedSaved = ByteCountFormatter.string(fromByteCount: totalSaved, countStyle: .file)
        return .result(value: "Optimized \(successCount) files. Saved \(formattedSaved)")
    }
}
