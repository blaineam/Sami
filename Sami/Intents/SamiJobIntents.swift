//
//  SamiJobIntents.swift
//  Sami
//
//  Job-level App Intents: create an optimization job, list jobs, and
//  query a job's status. (Running a job is RunTaskIntent in
//  SamiShortcuts.swift.)
//
//  Jobs created from Shortcuts always use the Photos Library source:
//  local-folder jobs need a security-scoped folder bookmark that can
//  only be granted through the app's folder picker.
//

import AppIntents
import Foundation

// MARK: - Create Optimization Job

struct CreateOptimizationJobIntent: AppIntent {
    static let title: LocalizedStringResource = "Create Optimization Job"
    static let description = IntentDescription(
        "Creates a new Sami optimization job for your Photos Library with the given filters and optimization settings.",
        categoryName: "Jobs",
        resultValueName: "Job"
    )

    @Parameter(title: "Name", description: "The job's name.")
    var name: String

    @Parameter(title: "Include Photos", default: true)
    var includePhotos: Bool

    @Parameter(title: "Include Videos", default: true)
    var includeVideos: Bool

    @Parameter(title: "Include PDFs", default: true)
    var includePDFs: Bool

    @Parameter(title: "Older Than", description: "Only optimize media older than this.", default: .oneMonth)
    var olderThan: TimeWindow

    @Parameter(title: "Minimum File Size (MB)", description: "Skip files smaller than this.", default: 5, inclusiveRange: (0, 10_000))
    var minFileSizeMB: Int

    @Parameter(title: "Image Quality (%)", description: "Image compression quality.", default: 85, inclusiveRange: (50, 100))
    var imageQualityPercent: Int

    @Parameter(title: "Video Codec", default: .hevc)
    var videoCodec: VideoCodec

    @Parameter(title: "Max Video Resolution", default: .fhd1080)
    var maxVideoResolution: VideoResolution

    @Parameter(title: "Max Frame Rate", default: .unlimited)
    var maxFrameRate: MaxFrameRate

    @Parameter(title: "Require Preview Before Optimizing", description: "When on, the job waits for your review in the app before changing anything.", default: true)
    var requirePreview: Bool

    @Parameter(title: "Enabled", default: true)
    var enabled: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Create job \(\.$name)") {
            \.$includePhotos
            \.$includeVideos
            \.$includePDFs
            \.$olderThan
            \.$minFileSizeMB
            \.$imageQualityPercent
            \.$videoCodec
            \.$maxVideoResolution
            \.$maxFrameRate
            \.$requirePreview
            \.$enabled
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<TaskEntity> {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw SamiIntentError.invalidValue(name, hint: "The job name can't be empty.")
        }

        // AV1 video is a Miller Suite feature: say so now, not when the job runs.
        if videoCodec == .av1 { try await SamiSuite.requireEntitled(.av1Video) }

        var job = TaskDefinition(name: trimmedName, sourceType: .photosLibrary)
        job.isEnabled = enabled
        job.requirePreviewBeforeOptimization = requirePreview

        job.mediaTypeFilter.includePhotos = includePhotos
        job.mediaTypeFilter.includeVideos = includeVideos
        job.mediaTypeFilter.includePDFs = includePDFs
        job.mediaTypeFilter.olderThan = olderThan
        job.mediaTypeFilter.minFileSize = Int64(minFileSizeMB) * 1024 * 1024

        job.optimizationConfig.imageQuality = Double(imageQualityPercent) / 100.0
        job.optimizationConfig.videoCodec = videoCodec
        job.optimizationConfig.maxVideoResolution = maxVideoResolution
        job.optimizationConfig.maxFrameRate = maxFrameRate

        let store = SamiIntentServices.jobStore
        store.saveAll(store.loadAll() + [job])
        SamiIndexer.reindex()

        return .result(value: TaskEntity(id: job.id.uuidString, name: job.name, taskDefinition: job))
    }
}

// MARK: - List Jobs

struct ListJobsIntent: AppIntent {
    static let title: LocalizedStringResource = "List Jobs"
    static let description = IntentDescription(
        "Returns all of Sami's optimization jobs.",
        categoryName: "Jobs",
        resultValueName: "Jobs"
    )

    @Parameter(title: "Enabled Only", default: false)
    var enabledOnly: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("List jobs") {
            \.$enabledOnly
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[TaskEntity]> {
        let jobs = SamiIntentServices.jobStore.loadAll()
            .filter { enabledOnly ? $0.isEnabled : true }
            .map { TaskEntity(id: $0.id.uuidString, name: $0.name, taskDefinition: $0) }
        return .result(value: jobs)
    }
}

// MARK: - Get Job Status

struct GetJobStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Job Status"
    static let description = IntentDescription(
        "Reports a job's current status: queued, idle with its last run date, disabled, or never run.",
        categoryName: "Jobs",
        resultValueName: "Status"
    )

    @Parameter(title: "Job")
    var job: TaskEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Get status of \(\.$job)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let stored = SamiIntentServices.jobStore.loadAll().first(where: { $0.id.uuidString == job.id }) else {
            throw SamiIntentError.jobNotFound
        }

        let status: String
        let jobUUID = UUID(uuidString: job.id)
        // Shortcut-initiated jobs (continued-processing or staged one-offs)
        // report from the activity board first: it's the only place that
        // knows about a live background encode's progress.
        if let jobUUID, let activity = SamiIntentServices.jobActivity(jobUUID),
           activity.state == .running {
            let percent = Int((activity.progressFraction * 100).rounded())
            if let detail = activity.detail, !detail.isEmpty {
                status = "Optimizing — \(percent)% (\(detail))"
            } else {
                status = "Optimizing — \(percent)%"
            }
        } else if let jobUUID, let activity = SamiIntentServices.jobActivity(jobUUID),
                  activity.state == .resumable {
            // The continued task expired mid-encode (backgrounding/locking);
            // it resumes the next time Sami is opened.
            status = "Paused — resumes when you open Sami"
        } else if let jobUUID, SamiIntentServices.queuedJobIDs().contains(jobUUID) {
            status = "Queued"
        } else if let jobUUID, let activity = SamiIntentServices.jobActivity(jobUUID),
                  activity.state == .failed,
                  (stored.lastRunDate ?? .distantPast) < activity.updatedAt {
            // A background (continued-processing) run failed and the job
            // hasn't run since — report that, not "Never run"/"Idle".
            if let detail = activity.detail, !detail.isEmpty {
                status = "Failed — \(detail)"
            } else {
                status = "Failed"
            }
        } else if !stored.isEnabled {
            status = "Disabled"
        } else if let lastRun = stored.lastRunDate {
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .full
            status = "Idle — last ran \(formatter.localizedString(for: lastRun, relativeTo: Date()))"
        } else {
            status = "Never run"
        }
        return .result(value: status)
    }
}
