//
//  AppIntentsTests.swift
//  SamiTests
//
//  Hermetic tests for Sami's App Intents: the job store, optimizer,
//  settings store, and Shortcuts queue are all mocked — no Keychain,
//  no Photos, no encoders, no UserDefaults.standard.
//

import Foundation
import Testing
import AppIntents
import UniformTypeIdentifiers
@testable import Sami

// MARK: - Mocks

final class MockJobStore: JobStoring {
    var jobs: [TaskDefinition] = []
    private(set) var saveCallCount = 0

    func loadAll() -> [TaskDefinition] { jobs }
    func saveAll(_ jobs: [TaskDefinition]) {
        self.jobs = jobs
        saveCallCount += 1
    }
}

final class MockOptimizer: OnTheFlyOptimizing {
    var error: Error?
    var outputData = Data([0xAA, 0xBB])
    /// Predicted conversion seconds per filename (safety-valve tests);
    /// missing entry → nil, i.e. "not a video / fast".
    var predictedSeconds: [String: TimeInterval] = [:]
    /// Invoked with the caller's live progress callback before each file
    /// returns, so tests can script mid-conversion emissions.
    var progressScript: (@Sendable (Double) -> Void) -> Void = { _ in }
    private(set) var calls: [(filename: String, settings: OptimizationSettings)] = []

    func optimize(
        data: Data,
        filename: String,
        settings: OptimizationSettings,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> (data: Data, filename: String) {
        calls.append((filename, settings))
        if let error { throw error }
        progressScript(onProgress)
        return (outputData, "\((filename as NSString).deletingPathExtension) (optimized).jpg")
    }

    func predictedConversionSeconds(data: Data, filename: String, settings: OptimizationSettings) async -> TimeInterval? {
        predictedSeconds[filename]
    }
}

/// Installs mock services for the duration of one test, restoring
/// production wiring afterwards.
@MainActor
final class IntentTestHarness {
    let store = MockJobStore()
    let optimizer = MockOptimizer()
    var settings = OptimizationSettings()
    var queuedIDs: Set<UUID> = []
    private(set) var savedSettings: [OptimizationSettings] = []

    /// Safety-valve fallback recordings: filenames + settings + fallback
    /// reason handed to the one-off job seam, in call order. A non-nil
    /// `fallbackReason` means the queueing fell back from a refused
    /// continued-processing submission (QA round 2, bug 1).
    private(set) var enqueuedLongJobs: [(filenames: [String], settings: OptimizationSettings, fallbackReason: String?)] = []
    var longJobName = "Shortcuts Optimize (Test)"

    /// Continued-processing seam recordings. Defaults: unsupported (so the
    /// pre-iOS-26 safety-valve tests stay deterministic on any host) and an
    /// empty activity board.
    var continuedProcessingAvailable = false
    var startContinuedError: Error?
    var continuedJobName = "Shortcuts Optimize (Continued)"
    private(set) var startedContinuedJobs: [(filenames: [String], settings: OptimizationSettings)] = []
    var activities: [UUID: ShortcutJobActivity] = [:]

    private let originalContinuedSupported = SamiIntentServices.continuedProcessingSupported
    private let originalStartContinued = SamiIntentServices.startContinuedOptimization
    private let originalJobActivity = SamiIntentServices.jobActivity

    init() {
        SamiIntentServices.jobStore = store
        SamiIntentServices.makeOptimizer = { [unowned self] in self.optimizer }
        SamiIntentServices.loadSettings = { [unowned self] in self.settings }
        SamiIntentServices.saveSettings = { [unowned self] newValue in
            self.settings = newValue
            self.savedSettings.append(newValue)
        }
        SamiIntentServices.queuedJobIDs = { [unowned self] in self.queuedIDs }
        SamiIntentServices.enqueueLongConversionJob = { [unowned self] files, settings, fallbackReason in
            self.enqueuedLongJobs.append((files.map(\.filename), settings, fallbackReason))
            return TaskDefinition(name: self.longJobName)
        }
        SamiIntentServices.continuedProcessingSupported = { [unowned self] in
            self.continuedProcessingAvailable
        }
        SamiIntentServices.startContinuedOptimization = { [unowned self] files, settings in
            if let error = self.startContinuedError { throw error }
            self.startedContinuedJobs.append((files.map(\.filename), settings))
            return TaskDefinition(name: self.continuedJobName)
        }
        SamiIntentServices.jobActivity = { [unowned self] in self.activities[$0] }
    }

    func restore() {
        SamiIntentServices.jobStore = KeychainJobStore()
        SamiIntentServices.makeOptimizer = { SamiOnTheFlyOptimizer() }
        SamiIntentServices.loadSettings = { OptimizationSettings.load() }
        SamiIntentServices.saveSettings = { $0.save() }
        SamiIntentServices.queuedJobIDs = { Set(ShortcutTaskQueue.shared.getQueue().map(\.taskId)) }
        SamiIntentServices.enqueueLongConversionJob = { files, settings, fallbackReason in
            try OneOffShortcutJobFactory.makeAndEnqueue(files: files, settings: settings, fallbackReason: fallbackReason)
        }
        SamiIntentServices.continuedProcessingSupported = originalContinuedSupported
        SamiIntentServices.startContinuedOptimization = originalStartContinued
        SamiIntentServices.jobActivity = originalJobActivity
    }
}

// MARK: - Job intents

@MainActor
@Suite("Job intents", .serialized)
struct JobIntentTests {

    @Test func createJobPersistsConfiguredTaskDefinition() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }

        let intent = CreateOptimizationJobIntent()
        intent.name = "  Shrink Old Videos  "
        intent.includePhotos = false
        intent.includeVideos = true
        intent.includePDFs = false
        intent.olderThan = .threeMonths
        intent.minFileSizeMB = 50
        intent.imageQualityPercent = 90
        intent.videoCodec = .h264
        intent.maxVideoResolution = .hd720
        intent.maxFrameRate = .fps30
        intent.requirePreview = false
        intent.enabled = true

        let result = try await intent.perform()

        #expect(harness.store.saveCallCount == 1)
        let saved = try #require(harness.store.jobs.first)
        #expect(saved.name == "Shrink Old Videos")
        #expect(saved.sourceType == .photosLibrary)
        #expect(saved.mediaTypeFilter.includePhotos == false)
        #expect(saved.mediaTypeFilter.includeVideos == true)
        #expect(saved.mediaTypeFilter.includePDFs == false)
        #expect(saved.mediaTypeFilter.olderThan == .threeMonths)
        #expect(saved.mediaTypeFilter.minFileSize == 50 * 1024 * 1024)
        #expect(saved.optimizationConfig.imageQuality == 0.9)
        #expect(saved.optimizationConfig.videoCodec == .h264)
        #expect(saved.optimizationConfig.maxVideoResolution == .hd720)
        #expect(saved.optimizationConfig.maxFrameRate == .fps30)
        #expect(saved.requirePreviewBeforeOptimization == false)
        #expect(saved.isEnabled == true)
        #expect(result.value?.id == saved.id.uuidString)
    }

    @Test func createJobRejectsEmptyName() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }

        let intent = CreateOptimizationJobIntent()
        intent.name = "   "
        intent.includePhotos = true
        intent.includeVideos = true
        intent.includePDFs = true
        intent.olderThan = .oneMonth
        intent.minFileSizeMB = 5
        intent.imageQualityPercent = 85
        intent.videoCodec = .hevc
        intent.maxVideoResolution = .fhd1080
        intent.maxFrameRate = .unlimited
        intent.requirePreview = true
        intent.enabled = true

        await #expect(throws: SamiIntentError.self) {
            _ = try await intent.perform()
        }
        #expect(harness.store.saveCallCount == 0)
    }

    @Test func listJobsReturnsAllAndFiltersEnabled() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }

        var enabled = TaskDefinition(name: "Enabled Job")
        enabled.isEnabled = true
        var disabled = TaskDefinition(name: "Disabled Job")
        disabled.isEnabled = false
        harness.store.jobs = [enabled, disabled]

        let listAll = ListJobsIntent()
        listAll.enabledOnly = false
        let all = try await listAll.perform()
        #expect(all.value?.map(\.name) == ["Enabled Job", "Disabled Job"])

        let listEnabled = ListJobsIntent()
        listEnabled.enabledOnly = true
        let onlyEnabled = try await listEnabled.perform()
        #expect(onlyEnabled.value?.map(\.name) == ["Enabled Job"])
    }

    @Test func jobStatusReportsQueuedDisabledLastRunAndNeverRun() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }

        let queued = TaskDefinition(name: "Queued Job")
        var disabled = TaskDefinition(name: "Disabled Job")
        disabled.isEnabled = false
        var ran = TaskDefinition(name: "Ran Job")
        ran.lastRunDate = Date().addingTimeInterval(-3600)
        let fresh = TaskDefinition(name: "Fresh Job")
        harness.store.jobs = [queued, disabled, ran, fresh]
        harness.queuedIDs = [queued.id]

        func status(of job: TaskDefinition) async throws -> String? {
            let intent = GetJobStatusIntent()
            intent.job = TaskEntity(id: job.id.uuidString, name: job.name, taskDefinition: job)
            return try await intent.perform().value
        }

        #expect(try await status(of: queued) == "Queued")
        #expect(try await status(of: disabled) == "Disabled")
        #expect(try await status(of: ran)?.hasPrefix("Idle — last ran") == true)
        #expect(try await status(of: fresh) == "Never run")
    }

    @Test func jobStatusThrowsForDeletedJob() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }

        let ghost = TaskDefinition(name: "Ghost")
        let intent = GetJobStatusIntent()
        intent.job = TaskEntity(id: ghost.id.uuidString, name: ghost.name, taskDefinition: ghost)

        await #expect(throws: SamiIntentError.self) {
            _ = try await intent.perform()
        }
    }
}

// MARK: - Optimize Media On the Fly

@MainActor
@Suite("Optimize media intent", .serialized)
struct OptimizeMediaIntentTests {

    @Test func optimizesEachFileWithProfileSettings() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }

        var profileSettings = OptimizationSettings()
        profileSettings.imageQuality = 0.62
        let profile = PreferenceProfileEntity(
            id: "custom",
            name: "Custom",
            summary: "test",
            settings: profileSettings
        )

        let intent = OptimizeMediaOnTheFlyIntent()
        intent.media = [
            IntentFile(data: Data([0x01]), filename: "a.jpg", type: .jpeg),
            IntentFile(data: Data([0x02]), filename: "b.png", type: .png),
        ]
        intent.profile = profile

        let result = try await intent.perform()

        #expect(harness.optimizer.calls.map(\.filename) == ["a.jpg", "b.png"])
        #expect(harness.optimizer.calls.allSatisfy { $0.settings.imageQuality == 0.62 })
        let files = try #require(result.value)
        #expect(files.count == 2)
        #expect(files.allSatisfy { $0.data == Data([0xAA, 0xBB]) })
        #expect(files.allSatisfy { $0.filename.contains("(optimized)") })
    }

    @Test func usesGlobalSettingsWhenNoProfileGiven() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }
        harness.settings.imageQuality = 0.77

        let intent = OptimizeMediaOnTheFlyIntent()
        intent.media = [IntentFile(data: Data([0x01]), filename: "a.jpg", type: .jpeg)]
        intent.profile = nil

        _ = try await intent.perform()

        #expect(harness.optimizer.calls.first?.settings.imageQuality == 0.77)
    }

    @Test func emptyMediaThrows() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }

        let intent = OptimizeMediaOnTheFlyIntent()
        intent.media = []

        await #expect(throws: SamiIntentError.self) {
            _ = try await intent.perform()
        }
    }

    // MARK: Progress reporting (timeout fix)

    @Test func videoEncoderProgressFlowsIntoIntentProgress() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }

        let progress = Progress()
        var snapshots: [Int64] = []
        harness.optimizer.progressScript = { report in
            report(0.42); snapshots.append(progress.completedUnitCount)
            report(0.90); snapshots.append(progress.completedUnitCount)
            report(0.50); snapshots.append(progress.completedUnitCount) // must never move backwards
        }

        let media = [
            IntentFile(data: Data([0x01]), filename: "a.mp4", type: .mpeg4Movie),
            IntentFile(data: Data([0x02]), filename: "b.mov", type: .quickTimeMovie),
        ]
        let results = try await OptimizeMediaOnTheFlyIntent.optimizeAll(
            media: media,
            settings: OptimizationSettings(),
            optimizer: harness.optimizer,
            progress: progress
        )

        #expect(progress.totalUnitCount == 200)
        // File 1 (base 0): 42, 90, monotonic hold at 90.
        // File 2 (base 100, completed snapped to 100 between files): 142, 190, hold.
        #expect(snapshots == [42, 90, 90, 142, 190, 190])
        #expect(progress.completedUnitCount == 200)
        #expect(results.count == 2)
    }

    @Test func imagesAndPDFsReportPerFileSteps() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }

        let progress = Progress()
        var unitsAtFileStart: [Int64] = []
        // Images/PDFs never call onProgress — only the per-file step advances.
        harness.optimizer.progressScript = { _ in
            unitsAtFileStart.append(progress.completedUnitCount)
        }

        let media = [
            IntentFile(data: Data([0x01]), filename: "a.jpg", type: .jpeg),
            IntentFile(data: Data([0x02]), filename: "b.png", type: .png),
            IntentFile(data: Data([0x03]), filename: "c.pdf", type: .pdf),
        ]
        _ = try await OptimizeMediaOnTheFlyIntent.optimizeAll(
            media: media,
            settings: OptimizationSettings(),
            optimizer: harness.optimizer,
            progress: progress
        )

        #expect(progress.totalUnitCount == 300)
        #expect(unitsAtFileStart == [0, 100, 200])
        #expect(progress.completedUnitCount == 300)
    }

    // MARK: Safety valve (long conversions → job queue)

    @Test func predictedLongVideoFallsBackToQueuedJob() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }
        harness.optimizer.predictedSeconds["movie.mp4"] = SamiIntentServices.longConversionThreshold + 1

        let intent = OptimizeMediaOnTheFlyIntent()
        intent.media = [
            IntentFile(data: Data([0x01]), filename: "photo.jpg", type: .jpeg),
            IntentFile(data: Data([0x02]), filename: "movie.mp4", type: .mpeg4Movie),
        ]
        let result = try await intent.perform()

        #expect(harness.enqueuedLongJobs.count == 1)
        #expect(harness.enqueuedLongJobs.first?.filenames == ["photo.jpg", "movie.mp4"])
        #expect(harness.optimizer.calls.isEmpty) // nothing converted inline
        #expect(result.value?.isEmpty == true)
    }

    @Test func predictionAtThresholdStaysInline() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }
        harness.optimizer.predictedSeconds["movie.mp4"] = SamiIntentServices.longConversionThreshold

        let intent = OptimizeMediaOnTheFlyIntent()
        intent.media = [IntentFile(data: Data([0x01]), filename: "movie.mp4", type: .mpeg4Movie)]
        let result = try await intent.perform()

        #expect(harness.enqueuedLongJobs.isEmpty)
        #expect(harness.optimizer.calls.map(\.filename) == ["movie.mp4"])
        #expect(result.value?.count == 1)
    }

    @Test func imagePathNeverTriggersSafetyValve() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }
        // No predictions registered: every file predicts nil, exactly like
        // images/PDFs in production.

        let intent = OptimizeMediaOnTheFlyIntent()
        intent.media = [
            IntentFile(data: Data([0x01]), filename: "a.jpg", type: .jpeg),
            IntentFile(data: Data([0x02]), filename: "b.pdf", type: .pdf),
        ]
        let result = try await intent.perform()

        #expect(harness.enqueuedLongJobs.isEmpty)
        #expect(harness.optimizer.calls.map(\.filename) == ["a.jpg", "b.pdf"])
        #expect(result.value?.count == 2)
    }

    @Test func profileEntitiesIncludeGlobalAndPerJobProfiles() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }

        var job = TaskDefinition(name: "Vacation Cleanup")
        job.optimizationConfig.imageQuality = 0.55
        harness.store.jobs = [job]
        harness.settings.imageQuality = 0.99

        let profiles = try await PreferenceProfileQuery().allEntities()

        #expect(profiles.map(\.id) == [PreferenceProfileEntity.globalID, job.id.uuidString])
        #expect(profiles[0].settings.imageQuality == 0.99)
        #expect(profiles[1].name == "Vacation Cleanup Profile")
        #expect(profiles[1].settings.imageQuality == 0.55)
    }
}

// MARK: - Settings intents

@MainActor
@Suite("Settings intents", .serialized)
struct SettingsIntentTests {

    private func get(_ option: SamiSettingOption) async throws -> String? {
        let intent = GetSamiSettingIntent()
        intent.setting = option
        return try await intent.perform().value
    }

    private func set(_ option: SamiSettingOption, _ value: String) async throws -> String? {
        let intent = SetSamiSettingIntent()
        intent.setting = option
        intent.value = value
        return try await intent.perform().value
    }

    @Test func getReportsDefaults() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }

        #expect(try await get(.imageQuality) == "85")
        #expect(try await get(.videoCodec) == "H.265 / HEVC")
        #expect(try await get(.maxVideoResolution) == "1080p")
        #expect(try await get(.autoVideoQuality) == "on")
        #expect(try await get(.createBackup) == "off")
    }

    @Test func setRoundTripsValues() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }

        #expect(try await set(.imageQuality, "70") == "70")
        #expect(harness.settings.imageQuality == 0.7)

        #expect(try await set(.videoCodec, "h.264") == "H.264")
        #expect(harness.settings.videoCodec == .h264)

        #expect(try await set(.maxVideoResolution, "720p") == "720p")
        #expect(harness.settings.maxVideoResolution == .hd720)

        #expect(try await set(.timeWindow, "3 months") == "3 Months")
        #expect(harness.settings.timeWindow == .threeMonths)

        #expect(try await set(.resourceUsageLevel, "low") == "low")
        #expect(harness.settings.resourceUsageLevel == .low)

        #expect(try await set(.autoVideoQuality, "off") == "off")
        #expect(harness.settings.autoVideoQuality == false)

        #expect(harness.savedSettings.count == 6)
    }

    @Test func setRejectsInvalidValues() async throws {
        let harness = IntentTestHarness()
        defer { harness.restore() }

        await #expect(throws: SamiIntentError.self) { _ = try await set(.imageQuality, "150") }
        await #expect(throws: SamiIntentError.self) { _ = try await set(.imageQuality, "abc") }
        await #expect(throws: SamiIntentError.self) { _ = try await set(.videoCodec, "vp9") }
        await #expect(throws: SamiIntentError.self) { _ = try await set(.autoVideoQuality, "maybe") }
        #expect(harness.savedSettings.isEmpty)
    }
}

// MARK: - On-the-fly optimizer routing (real implementation, no encoders)

@MainActor
@Suite("SamiOnTheFlyOptimizer routing")
struct OnTheFlyOptimizerRoutingTests {

    @Test func unsupportedExtensionThrows() async throws {
        let optimizer = SamiOnTheFlyOptimizer()
        await #expect(throws: SamiIntentError.self) {
            _ = try await optimizer.optimize(data: Data([0x01]), filename: "doc.txt", settings: OptimizationSettings())
        }
    }

    @Test func heifIsReportedAsAlreadyOptimized() async throws {
        let optimizer = SamiOnTheFlyOptimizer()
        do {
            _ = try await optimizer.optimize(data: Data([0x01]), filename: "photo.heic", settings: OptimizationSettings())
            Issue.record("Expected alreadyOptimized")
        } catch let error as SamiIntentError {
            guard case .alreadyOptimized = error else {
                Issue.record("Wrong error: \(error)")
                return
            }
        }
    }

    @Test func conversionPredictionIsNilForNonVideos() async throws {
        let optimizer = SamiOnTheFlyOptimizer()
        let settings = OptimizationSettings()
        #expect(await optimizer.predictedConversionSeconds(data: Data([0x01]), filename: "a.jpg", settings: settings) == nil)
        #expect(await optimizer.predictedConversionSeconds(data: Data([0x01]), filename: "doc.pdf", settings: settings) == nil)
        #expect(await optimizer.predictedConversionSeconds(data: Data([0x01]), filename: "img.heic", settings: settings) == nil)
    }

    @Test func conversionPredictionIsNilForUnreadableVideoBytes() async throws {
        // Garbage bytes with a video extension: the duration probe fails and
        // the prediction degrades to nil (run inline) rather than throwing.
        let optimizer = SamiOnTheFlyOptimizer()
        let garbage = Data(repeating: 0x42, count: 256)
        #expect(await optimizer.predictedConversionSeconds(data: garbage, filename: "clip.mp4", settings: OptimizationSettings()) == nil)
    }
}
