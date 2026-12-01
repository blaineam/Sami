import Foundation

/// Result of an optimization operation
struct OptimizationResult: Identifiable, Equatable, Sendable {
    let id: UUID
    let assetIdentifier: String
    let fileName: String
    let resourceType: MediaResourceType
    let originalSize: Int64
    let optimizedSize: Int64
    let timestamp: Date
    let success: Bool
    let errorMessage: String?
    let backupPath: String?
    /// Where a video went, when it could not keep the original's name.
    let renamedPath: String?

    nonisolated var bytesSaved: Int64 {
        success ? originalSize - optimizedSize : 0
    }

    var compressionRatio: Double {
        guard originalSize > 0, success else { return 0 }
        return Double(optimizedSize) / Double(originalSize)
    }

    var savingsPercentage: Double {
        guard originalSize > 0, success else { return 0 }
        return (1.0 - compressionRatio) * 100
    }

    var formattedOriginalSize: String {
        ByteCountFormatter.string(fromByteCount: originalSize, countStyle: .file)
    }

    var formattedOptimizedSize: String {
        ByteCountFormatter.string(fromByteCount: optimizedSize, countStyle: .file)
    }

    var formattedSavings: String {
        ByteCountFormatter.string(fromByteCount: bytesSaved, countStyle: .file)
    }

    nonisolated init(
        assetIdentifier: String,
        fileName: String,
        resourceType: MediaResourceType,
        originalSize: Int64,
        optimizedSize: Int64,
        success: Bool = true,
        errorMessage: String? = nil,
        backupPath: String? = nil,
        renamedPath: String? = nil
    ) {
        self.id = UUID()
        self.assetIdentifier = assetIdentifier
        self.fileName = fileName
        self.resourceType = resourceType
        self.originalSize = originalSize
        self.optimizedSize = optimizedSize
        self.timestamp = Date()
        self.success = success
        self.errorMessage = errorMessage
        self.backupPath = backupPath
        self.renamedPath = renamedPath
    }

    nonisolated static func failure(
        assetIdentifier: String,
        fileName: String,
        resourceType: MediaResourceType,
        originalSize: Int64,
        error: String
    ) -> OptimizationResult {
        OptimizationResult(
            assetIdentifier: assetIdentifier,
            fileName: fileName,
            resourceType: resourceType,
            originalSize: originalSize,
            optimizedSize: originalSize,
            success: false,
            errorMessage: error,
            backupPath: nil
        )
    }
}

// MARK: - Codable Result (for JSON persistence in run history)

struct CodableOptimizationResult: Codable {
    let assetIdentifier: String
    let fileName: String
    let resourceType: MediaResourceType
    let originalSize: Int64
    let optimizedSize: Int64
    let success: Bool
    let errorMessage: String?
    let backupPath: String?

    init(from result: OptimizationResult) {
        self.assetIdentifier = result.assetIdentifier
        self.fileName = result.fileName
        self.resourceType = result.resourceType
        self.originalSize = result.originalSize
        self.optimizedSize = result.optimizedSize
        self.success = result.success
        self.errorMessage = result.errorMessage
        self.backupPath = result.backupPath
    }

    func toOptimizationResult() -> OptimizationResult {
        OptimizationResult(
            assetIdentifier: assetIdentifier,
            fileName: fileName,
            resourceType: resourceType,
            originalSize: originalSize,
            optimizedSize: optimizedSize,
            success: success,
            errorMessage: errorMessage,
            backupPath: backupPath
        )
    }
}

// MARK: - Optimization Summary
struct OptimizationSummary: Equatable, Codable, Sendable {
    var totalAssets: Int
    var successfulOptimizations: Int
    var failedOptimizations: Int
    var totalOriginalSize: Int64
    var totalOptimizedSize: Int64
    var duration: TimeInterval

    var totalSavings: Int64 {
        totalOriginalSize - totalOptimizedSize
    }

    var savingsPercentage: Double {
        guard totalOriginalSize > 0 else { return 0 }
        return Double(totalSavings) / Double(totalOriginalSize) * 100
    }

    var formattedSavings: String {
        ByteCountFormatter.string(fromByteCount: totalSavings, countStyle: .file)
    }

    var formattedDuration: String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .abbreviated
        return formatter.string(from: duration) ?? ""
    }

    static var empty: OptimizationSummary {
        OptimizationSummary(
            totalAssets: 0,
            successfulOptimizations: 0,
            failedOptimizations: 0,
            totalOriginalSize: 0,
            totalOptimizedSize: 0,
            duration: 0
        )
    }
}
