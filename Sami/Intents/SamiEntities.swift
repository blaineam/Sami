//
//  SamiEntities.swift
//  Sami
//
//  Preference profiles for App Intents, plus Spotlight indexing of
//  Sami's user content (jobs and profiles).
//
//  A "preference profile" is real model data: the global
//  OptimizationSettings ("Global Settings") plus each job's
//  per-task TaskOptimizationConfig.
//

import AppIntents
import CoreSpotlight
import Foundation

// MARK: - Preference Profile Entity

struct PreferenceProfileEntity: AppEntity, IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: "Preference Profile",
        numericFormat: "\(placeholder: .int) preference profiles"
    )
    static let defaultQuery = PreferenceProfileQuery()

    /// "global" for the app-wide settings, or a job's UUID for that job's config.
    var id: String
    var name: String
    var summary: String
    /// The fully resolved settings this profile represents.
    var settings: OptimizationSettings

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(summary)")
    }

    static let globalID = "global"

    @MainActor
    static func global() -> PreferenceProfileEntity {
        let settings = SamiIntentServices.loadSettings()
        return PreferenceProfileEntity(
            id: globalID,
            name: "Global Settings",
            summary: Self.summarize(settings),
            settings: settings
        )
    }

    @MainActor
    static func forJob(_ job: TaskDefinition) -> PreferenceProfileEntity {
        let settings = job.optimizationConfig.toOptimizationSettings(baseSettings: SamiIntentServices.loadSettings())
        return PreferenceProfileEntity(
            id: job.id.uuidString,
            name: "\(job.name) Profile",
            summary: Self.summarize(settings),
            settings: settings
        )
    }

    @MainActor
    static func all() -> [PreferenceProfileEntity] {
        [global()] + SamiIntentServices.jobStore.loadAll().map { forJob($0) }
    }

    static func summarize(_ settings: OptimizationSettings) -> String {
        let imagePct = Int((settings.imageQuality * 100).rounded())
        return "Images \(imagePct)% \(settings.rawOutputFormat.rawValue) · Video \(settings.videoCodec.rawValue) ≤\(settings.maxVideoResolution.rawValue)"
    }
}

struct PreferenceProfileQuery: EntityQuery, EnumerableEntityQuery {
    @MainActor
    func allEntities() async throws -> [PreferenceProfileEntity] {
        PreferenceProfileEntity.all()
    }

    @MainActor
    func entities(for identifiers: [String]) async throws -> [PreferenceProfileEntity] {
        PreferenceProfileEntity.all().filter { identifiers.contains($0.id) }
    }

    @MainActor
    func suggestedEntities() async throws -> [PreferenceProfileEntity] {
        PreferenceProfileEntity.all()
    }

    func defaultResult() async -> PreferenceProfileEntity? {
        await PreferenceProfileEntity.global()
    }
}

// MARK: - Spotlight indexing (jobs + profiles)

extension TaskEntity: IndexedEntity {}

/// Seam over Core Spotlight's App Entity index so tests can donate to a
/// mock instead of the real on-device index.
nonisolated protocol AppEntityIndexing: Sendable {
    func deleteAppEntities<Entity: IndexedEntity>(ofType type: Entity.Type) async throws
    func indexAppEntities<Entity: IndexedEntity>(_ entities: [Entity]) async throws
}

/// Production index — forwards to `CSSearchableIndex.default()`.
nonisolated struct CoreSpotlightAppEntityIndex: AppEntityIndexing {
    func deleteAppEntities<Entity: IndexedEntity>(ofType type: Entity.Type) async throws {
        try await CSSearchableIndex.default().deleteAppEntities(ofType: type)
    }
    func indexAppEntities<Entity: IndexedEntity>(_ entities: [Entity]) async throws {
        try await CSSearchableIndex.default().indexAppEntities(entities)
    }
}

enum SamiIndexer {
    /// Test seam — production donates to the real Core Spotlight index.
    @MainActor static var makeIndex: () -> any AppEntityIndexing = { CoreSpotlightAppEntityIndex() }

    /// Donates jobs and preference profiles to Spotlight. Call on launch
    /// and whenever jobs change. Returns the donation task so tests can
    /// await completion; production call sites fire-and-forget. Tests may
    /// pass `into:` to target a private mock without touching the seam.
    @MainActor
    @discardableResult
    static func reindex(into override: (any AppEntityIndexing)? = nil) -> Task<Void, Never> {
        // A UI-test launch's tasks are fixtures; they never reach Spotlight.
        if override == nil, SamiUITestMode.isActive { return Task {} }
        let jobs = SamiIntentServices.jobStore.loadAll()
        let taskEntities = jobs.map { TaskEntity(id: $0.id.uuidString, name: $0.name, taskDefinition: $0) }
        let profiles = PreferenceProfileEntity.all()
        let index = override ?? makeIndex()
        // .utility, not .background: background QoS can be throttled for tens
        // of seconds (sim + low-power), delaying donations and stalling tests.
        return Task.detached(priority: .utility) {
            try? await index.deleteAppEntities(ofType: TaskEntity.self)
            try? await index.deleteAppEntities(ofType: PreferenceProfileEntity.self)
            if !taskEntities.isEmpty {
                try? await index.indexAppEntities(taskEntities)
            }
            try? await index.indexAppEntities(profiles)
        }
    }
}
