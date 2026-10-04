import Foundation
import SwiftData

// MARK: - Task Run Record

/// Persistent record of each optimization run (last 100 kept)
@Model
final class TaskRunRecord {
    var taskId: UUID
    var taskName: String
    var runDate: Date
    var totalAssets: Int
    var successfulOptimizations: Int
    var failedOptimizations: Int
    var totalOriginalSize: Int64
    var totalOptimizedSize: Int64
    var duration: TimeInterval
    /// Individual results stored as JSON data for detail review
    var resultsData: Data?

    init(
        taskId: UUID,
        taskName: String,
        runDate: Date = Date(),
        totalAssets: Int,
        successfulOptimizations: Int,
        failedOptimizations: Int,
        totalOriginalSize: Int64,
        totalOptimizedSize: Int64,
        duration: TimeInterval,
        resultsData: Data? = nil
    ) {
        self.taskId = taskId
        self.taskName = taskName
        self.runDate = runDate
        self.totalAssets = totalAssets
        self.successfulOptimizations = successfulOptimizations
        self.failedOptimizations = failedOptimizations
        self.totalOriginalSize = totalOriginalSize
        self.totalOptimizedSize = totalOptimizedSize
        self.duration = duration
        self.resultsData = resultsData
    }

    var totalSavings: Int64 {
        totalOriginalSize - totalOptimizedSize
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
}

/// SwiftData model for tracking which assets have been optimized
@Model
final class OptimizedAssetRecord {
    /// The PHAsset.localIdentifier
    @Attribute(.unique) var assetLocalIdentifier: String

    /// When the optimization was performed
    var optimizedDate: Date

    /// Original file size in bytes
    var originalSize: Int64

    /// Optimized file size in bytes
    var optimizedSize: Int64

    /// Type of compression applied (raw, jpeg, video, etc.)
    var compressionType: String

    /// Path to backup copy if one was created
    var backupPath: String?

    /// Version of the optimization algorithm used (for future re-optimization)
    var optimizationVersion: Int

    /// The library asset that took this one's place, when the original was
    /// replaced by a compressed copy. Lets the two be matched later, and keeps
    /// the copy from being picked up and compressed again by the next run.
    var replacementLocalIdentifier: String?

    /// The backup at `backupPath` was read back and its checksum matched the
    /// library's original before anything was replaced.
    var backupVerified: Bool = false

    init(
        assetLocalIdentifier: String,
        originalSize: Int64,
        optimizedSize: Int64,
        compressionType: String,
        backupPath: String? = nil,
        optimizationVersion: Int = 1,
        replacementLocalIdentifier: String? = nil,
        backupVerified: Bool = false
    ) {
        self.assetLocalIdentifier = assetLocalIdentifier
        self.optimizedDate = Date()
        self.originalSize = originalSize
        self.optimizedSize = optimizedSize
        self.compressionType = compressionType
        self.backupPath = backupPath
        self.optimizationVersion = optimizationVersion
        self.replacementLocalIdentifier = replacementLocalIdentifier
        self.backupVerified = backupVerified
    }

    nonisolated var bytesSaved: Int64 {
        originalSize - optimizedSize
    }

    nonisolated var compressionRatio: Double {
        guard originalSize > 0 else { return 0 }
        return Double(optimizedSize) / Double(originalSize)
    }
}

// MARK: - Store Actor for Thread-Safe Access
@ModelActor
actor OptimizedAssetStore {
    /// Check if an asset has already been optimized
    func isOptimized(assetIdentifier: String) -> Bool {
        let descriptor = FetchDescriptor<OptimizedAssetRecord>(
            predicate: #Predicate { $0.assetLocalIdentifier == assetIdentifier }
        )
        do {
            let count = try modelContext.fetchCount(descriptor)
            return count > 0
        } catch {
            return false
        }
    }

    /// Get optimization record for an asset
    func getRecord(for assetIdentifier: String) -> OptimizedAssetRecord? {
        let descriptor = FetchDescriptor<OptimizedAssetRecord>(
            predicate: #Predicate { $0.assetLocalIdentifier == assetIdentifier }
        )
        do {
            return try modelContext.fetch(descriptor).first
        } catch {
            return nil
        }
    }

    /// Record a successful optimization
    func recordOptimization(
        assetIdentifier: String,
        originalSize: Int64,
        optimizedSize: Int64,
        compressionType: MediaResourceType,
        backupPath: String? = nil,
        replacementIdentifier: String? = nil,
        backupVerified: Bool = false
    ) throws {
        // Unique on the identifier: a second run over the same asset (one
        // restored and re-optimized, say) replaces the old record.
        try deleteRecord(for: assetIdentifier)
        let record = OptimizedAssetRecord(
            assetLocalIdentifier: assetIdentifier,
            originalSize: originalSize,
            optimizedSize: optimizedSize,
            compressionType: compressionType.rawValue,
            backupPath: backupPath,
            replacementLocalIdentifier: replacementIdentifier,
            backupVerified: backupVerified
        )
        modelContext.insert(record)
        try modelContext.save()

        // Update cloud stats
        Task { @MainActor in
            CloudStatsService.shared.recordOptimization(
                itemsSaved: 1,
                originalSize: originalSize,
                optimizedSize: optimizedSize,
                type: compressionType.rawValue
            )
        }
    }

    /// Get optimization record for an asset
    func getOptimizationRecord(for assetIdentifier: String) throws -> OptimizedAssetRecord? {
        let descriptor = FetchDescriptor<OptimizedAssetRecord>(
            predicate: #Predicate { $0.assetLocalIdentifier == assetIdentifier }
        )
        return try modelContext.fetch(descriptor).first
    }

    /// Delete optimization record (useful if asset is deleted or needs re-optimization)
    func deleteRecord(for assetIdentifier: String) throws {
        let descriptor = FetchDescriptor<OptimizedAssetRecord>(
            predicate: #Predicate { $0.assetLocalIdentifier == assetIdentifier }
        )
        let records = try modelContext.fetch(descriptor)
        for record in records {
            modelContext.delete(record)
        }
        try modelContext.save()
    }

    /// Remove optimization record (alias for deleteRecord for clarity in restore operations)
    func removeOptimizationRecord(for assetIdentifier: String) throws {
        try deleteRecord(for: assetIdentifier)
    }

    /// Clear all optimization records (useful for resetting task history)
    func clearAllRecords() throws {
        let descriptor = FetchDescriptor<OptimizedAssetRecord>()
        let records = try modelContext.fetch(descriptor)
        for record in records {
            modelContext.delete(record)
        }
        try modelContext.save()
        #if DEBUG
        print("🗑️ Cleared \(records.count) optimization records")
        #endif
    }

    /// Get all optimization records
    func getAllRecords() throws -> [OptimizedAssetRecord] {
        let descriptor = FetchDescriptor<OptimizedAssetRecord>(
            sortBy: [SortDescriptor(\.optimizedDate, order: .reverse)]
        )
        return try modelContext.fetch(descriptor)
    }

    /// Get total statistics
    func getStatistics() async throws -> OptimizationStatistics {
        // This device's totals, plus every other device's when iCloud sync
        // is on. Read once: each property would add the devices up again.
        let totals = await MainActor.run { CloudStatsService.shared.totals }
        let totalOptimized = totals.items
        let totalOriginalSize = totals.originalBytes
        let totalOptimizedSize = totals.optimizedBytes
        let countByType = totals.byType

        return OptimizationStatistics(
            totalOptimized: totalOptimized,
            totalOriginalSize: totalOriginalSize,
            totalOptimizedSize: totalOptimizedSize,
            countByType: countByType
        )
    }

    /// Get identifiers of all optimized assets — and of the compressed copies
    /// that replaced them, which must not be compressed a second time.
    func getOptimizedIdentifiers() throws -> Set<String> {
        let descriptor = FetchDescriptor<OptimizedAssetRecord>()
        let records = try modelContext.fetch(descriptor)
        var identifiers = Set(records.map { $0.assetLocalIdentifier })
        identifiers.formUnion(records.compactMap { $0.replacementLocalIdentifier })
        return identifiers
    }

    /// The record whose original was replaced by `replacementIdentifier`.
    func record(forReplacement replacementIdentifier: String) throws -> OptimizedAssetRecord? {
        let descriptor = FetchDescriptor<OptimizedAssetRecord>(
            predicate: #Predicate { $0.replacementLocalIdentifier == replacementIdentifier }
        )
        return try modelContext.fetch(descriptor).first
    }

    /// Identifiers of originals whose backup was verified — the ones safe to
    /// delete from the library.
    func verifiedBackupIdentifiers() throws -> Set<String> {
        let descriptor = FetchDescriptor<OptimizedAssetRecord>(
            predicate: #Predicate { $0.backupVerified == true }
        )
        return Set(try modelContext.fetch(descriptor).map { $0.assetLocalIdentifier })
    }

    /// Keep an asset out of every future run without counting it as a saving:
    /// an original put back from a backup is there because someone wanted it
    /// as it was.
    func markHandled(assetIdentifier: String, size: Int64) throws {
        try deleteRecord(for: assetIdentifier)
        modelContext.insert(OptimizedAssetRecord(
            assetLocalIdentifier: assetIdentifier,
            originalSize: size,
            optimizedSize: size,
            compressionType: "Restored"
        ))
        try modelContext.save()
    }

    // MARK: - Run History

    /// Record a completed task run
    func recordTaskRun(
        taskId: UUID,
        taskName: String,
        totalAssets: Int,
        successfulOptimizations: Int,
        failedOptimizations: Int,
        totalOriginalSize: Int64,
        totalOptimizedSize: Int64,
        duration: TimeInterval,
        resultsData: Data? = nil
    ) throws {
        let record = TaskRunRecord(
            taskId: taskId,
            taskName: taskName,
            totalAssets: totalAssets,
            successfulOptimizations: successfulOptimizations,
            failedOptimizations: failedOptimizations,
            totalOriginalSize: totalOriginalSize,
            totalOptimizedSize: totalOptimizedSize,
            duration: duration,
            resultsData: resultsData
        )
        modelContext.insert(record)
        try modelContext.save()

        // Trim to last 100 records
        try trimRunHistory()
    }

    /// Get run history for a specific task
    func getRunHistory(for taskId: UUID) throws -> [TaskRunRecord] {
        let descriptor = FetchDescriptor<TaskRunRecord>(
            predicate: #Predicate { $0.taskId == taskId },
            sortBy: [SortDescriptor(\.runDate, order: .reverse)]
        )
        return try modelContext.fetch(descriptor)
    }

    /// Get all run history
    func getAllRunHistory() throws -> [TaskRunRecord] {
        let descriptor = FetchDescriptor<TaskRunRecord>(
            sortBy: [SortDescriptor(\.runDate, order: .reverse)]
        )
        return try modelContext.fetch(descriptor)
    }

    /// Trim run records beyond 100
    private func trimRunHistory() throws {
        let descriptor = FetchDescriptor<TaskRunRecord>(
            sortBy: [SortDescriptor(\.runDate, order: .reverse)]
        )
        let allRecords = try modelContext.fetch(descriptor)
        if allRecords.count > 100 {
            for record in allRecords.dropFirst(100) {
                modelContext.delete(record)
            }
            try modelContext.save()
        }
    }
}

// MARK: - Statistics
struct OptimizationStatistics {
    let totalOptimized: Int
    let totalOriginalSize: Int64
    let totalOptimizedSize: Int64
    let countByType: [String: Int]

    var totalSavings: Int64 {
        totalOriginalSize - totalOptimizedSize
    }

    var formattedSavings: String {
        ByteCountFormatter.string(fromByteCount: totalSavings, countStyle: .file)
    }

    var savingsPercentage: Double {
        guard totalOriginalSize > 0 else { return 0 }
        return Double(totalSavings) / Double(totalOriginalSize) * 100
    }
}
