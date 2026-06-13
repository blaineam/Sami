//
//  OutputDeliveryAndMaintenanceTests.swift
//  SamiTests
//
//  QA round 2 coverage:
//  - Bug 3 (phantom outputs): OutputDestinationPolicy, StagedJobManifest,
//    and OutputDeliveryService — Photos-sourced media goes back to Photos
//    (with a visible Files fallback on denial), everything else lands in
//    the user-visible Documents/Optimized folder, and the hidden staging
//    folder is emptied.
//  - Bug 2 (stale rows): ShortcutJobPruner retention rules.
//  - Bug 3c (orphans): StagedJobJanitor sweep decisions.
//  All hermetic — temp folders, fake Photos adder, injected clocks.
//

import Foundation
import Testing
@testable import Sami

// MARK: - Destination policy

@Suite("Output destination policy")
struct OutputDestinationPolicyTests {

    @Test func cameraRollFilenamesGoToPhotos() {
        #expect(OutputDestinationPolicy.destination(filename: "IMG_0970.MOV", sourceURL: nil) == .photosLibrary)
        #expect(OutputDestinationPolicy.destination(filename: "IMG_1234.heic", sourceURL: nil) == .photosLibrary)
        #expect(OutputDestinationPolicy.destination(filename: "img_555.jpg", sourceURL: nil) == .photosLibrary)
    }

    @Test func photosContainerSourceURLsGoToPhotos() {
        let dcim = URL(fileURLWithPath: "/var/mobile/Media/DCIM/100APPLE/clip.mp4")
        #expect(OutputDestinationPolicy.destination(filename: "clip.mp4", sourceURL: dcim) == .photosLibrary)
    }

    @Test func filesSourcedAndUnknownMediaGoToFiles() {
        #expect(OutputDestinationPolicy.destination(filename: "vacation cut.mp4", sourceURL: nil) == .files)
        let icloud = URL(fileURLWithPath: "/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs/clip.mov")
        #expect(OutputDestinationPolicy.destination(filename: "clip.mov", sourceURL: icloud) == .files)
    }

    @Test func photosIncompatibleTypesAlwaysGoToFiles() {
        // Even with a camera-roll name or DCIM source, Photos can't ingest a PDF.
        #expect(OutputDestinationPolicy.destination(filename: "IMG_0001.pdf", sourceURL: nil) == .files)
        let dcim = URL(fileURLWithPath: "/var/mobile/Media/DCIM/100APPLE/scan.pdf")
        #expect(OutputDestinationPolicy.destination(filename: "scan.pdf", sourceURL: dcim) == .files)
    }
}

// MARK: - Manifest

@Suite("Staged job manifest")
struct StagedJobManifestTests {

    @Test func matchesOptimizerRenamedOutputs() {
        let manifest = StagedJobManifest(entries: [
            .init(filename: "IMG_0970.MOV", destination: .photosLibrary),
            .init(filename: "report.pdf", destination: .files),
        ])
        // Video rename: extension changes AND " (optimized)" is appended.
        #expect(manifest.destination(forOutput: "IMG_0970 (optimized).mov") == .photosLibrary)
        // In-place name (queued path optimizes without renaming).
        #expect(manifest.destination(forOutput: "IMG_0970.MOV") == .photosLibrary)
        #expect(manifest.destination(forOutput: "report (optimized).pdf") == .files)
        // Unknown outputs degrade to the always-visible Files folder.
        #expect(manifest.destination(forOutput: "mystery.mp4") == .files)
    }

    @Test func roundTripsThroughItsHiddenFile() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ManifestTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let manifest = StagedJobManifest(entries: [.init(filename: "a.mp4", destination: .photosLibrary)])
        manifest.save(to: folder)

        #expect(StagedJobManifest.load(from: folder) == manifest)
        // Hidden file — folder scans with .skipsHiddenFiles must not see it.
        let visible = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )
        #expect(visible.isEmpty)
    }
}

// MARK: - Delivery service

@MainActor
final class FakePhotoAdder: PhotoLibraryAdding {
    var denyAccess = false
    private(set) var added: [(filename: String, isVideo: Bool)] = []

    func addToPhotoLibrary(fileURL: URL, isVideo: Bool) async throws {
        if denyAccess { throw OutputDeliveryError.photosAccessDenied }
        added.append((fileURL.lastPathComponent, isVideo))
    }
}

@MainActor
@Suite("Output delivery service")
struct OutputDeliveryServiceTests {

    private func makeStage() throws -> (staging: URL, documents: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeliveryTests-\(UUID().uuidString)", isDirectory: true)
        let staging = root.appendingPathComponent("staging", isDirectory: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        return (staging, documents)
    }

    @Test func splitsOutputsBetweenPhotosAndFilesAndEmptiesStaging() async throws {
        let (staging, documents) = try makeStage()
        defer { try? FileManager.default.removeItem(at: staging.deletingLastPathComponent()) }
        try Data([0x01]).write(to: staging.appendingPathComponent("IMG_0970 (optimized).mov"))
        try Data([0x02]).write(to: staging.appendingPathComponent("report (optimized).pdf"))
        let manifest = StagedJobManifest(entries: [
            .init(filename: "IMG_0970.MOV", destination: .photosLibrary),
            .init(filename: "report.pdf", destination: .files),
        ])
        manifest.save(to: staging)

        let adder = FakePhotoAdder()
        let service = OutputDeliveryService(photoAdder: adder, documentsRoot: documents)
        let report = await service.deliverOutputs(from: staging, manifest: manifest)

        #expect(report.photosCount == 1)
        #expect(report.filesCount == 1)
        #expect(report.failureNotes.isEmpty)
        #expect(adder.added.map(\.filename) == ["IMG_0970 (optimized).mov"])
        #expect(adder.added.first?.isVideo == true)
        let optimized = documents.appendingPathComponent(OutputDeliveryService.optimizedFolderName)
        #expect(FileManager.default.fileExists(atPath: optimized.appendingPathComponent("report (optimized).pdf").path))
        // Nothing user-visible (or hidden) survives in the staging folder.
        #expect(report.stagingFolderEmptied)
        #expect(!FileManager.default.fileExists(atPath: staging.path))
        #expect(report.locationSummary.contains("1 saved to Photos"))
        #expect(report.locationSummary.contains(DeliveryReport.filesLocationDescription))
    }

    @Test func photosDenialFallsBackToFilesWithVisibleNote() async throws {
        let (staging, documents) = try makeStage()
        defer { try? FileManager.default.removeItem(at: staging.deletingLastPathComponent()) }
        try Data([0x01]).write(to: staging.appendingPathComponent("IMG_0001.heic"))
        let manifest = StagedJobManifest(entries: [
            .init(filename: "IMG_0001.heic", destination: .photosLibrary)
        ])

        let adder = FakePhotoAdder()
        adder.denyAccess = true
        let service = OutputDeliveryService(photoAdder: adder, documentsRoot: documents)
        let report = await service.deliverOutputs(from: staging, manifest: manifest)

        #expect(report.photosCount == 0)
        #expect(report.filesCount == 1) // never stranded invisibly
        #expect(report.failureNotes.count == 1)
        #expect(report.failureNotes.first?.contains("Photos access denied") == true)
        let optimized = documents.appendingPathComponent(OutputDeliveryService.optimizedFolderName)
        #expect(FileManager.default.fileExists(atPath: optimized.appendingPathComponent("IMG_0001.heic").path))
    }

    @Test func nameCollisionsInOptimizedFolderAreDeduplicated() async throws {
        let (staging, documents) = try makeStage()
        defer { try? FileManager.default.removeItem(at: staging.deletingLastPathComponent()) }
        let optimized = documents.appendingPathComponent(OutputDeliveryService.optimizedFolderName)
        try FileManager.default.createDirectory(at: optimized, withIntermediateDirectories: true)
        try Data([0xFF]).write(to: optimized.appendingPathComponent("clip.mp4"))
        try Data([0x01]).write(to: staging.appendingPathComponent("clip.mp4"))

        let service = OutputDeliveryService(photoAdder: FakePhotoAdder(), documentsRoot: documents)
        let report = await service.deliverOutputs(from: staging, manifest: nil)

        #expect(report.filesCount == 1)
        #expect(FileManager.default.fileExists(atPath: optimized.appendingPathComponent("clip 2.mp4").path))
        // The pre-existing file is untouched.
        #expect(try Data(contentsOf: optimized.appendingPathComponent("clip.mp4")) == Data([0xFF]))
    }
}

// MARK: - Pruner

@MainActor
@Suite("Shortcut job pruner")
struct ShortcutJobPrunerTests {

    private func oneOffJob(name: String = "Shortcuts Optimize") -> TaskDefinition {
        var job = TaskDefinition(name: name)
        job.sourceType = .localFolder(
            bookmark: Data((OneOffShortcutJobFactory.bookmarkKeyPrefix + job.id.uuidString).utf8)
        )
        return job
    }

    private func activity(for job: TaskDefinition, state: ShortcutJobActivity.State, age: TimeInterval, now: Date) -> ShortcutJobActivity {
        ShortcutJobActivity(
            jobID: job.id, name: job.name, state: state,
            progressFraction: 0, fileCount: 1, detail: nil,
            updatedAt: now.addingTimeInterval(-age)
        )
    }

    @Test func completedJobsPruneAfterAnHourFailedAfterADay() {
        let now = Date()
        let freshDone = oneOffJob(), oldDone = oneOffJob()
        let freshFailed = oneOffJob(), oldFailed = oneOffJob()
        let jobs = [freshDone, oldDone, freshFailed, oldFailed]
        let activities: [UUID: ShortcutJobActivity] = [
            freshDone.id: activity(for: freshDone, state: .completed, age: 60, now: now),
            oldDone.id: activity(for: oldDone, state: .completed, age: ShortcutJobPruner.completedRetention + 1, now: now),
            freshFailed.id: activity(for: freshFailed, state: .failed, age: 60 * 60 * 2, now: now),
            oldFailed.id: activity(for: oldFailed, state: .failed, age: ShortcutJobPruner.failedRetention + 1, now: now),
        ]

        let pruned = ShortcutJobPruner.jobIDsToPrune(jobs: jobs, activities: activities, queuedIDs: [], now: now)
        #expect(Set(pruned) == [oldDone.id, oldFailed.id])
    }

    @Test func queuedRunningAndUserTasksAreNeverPruned() {
        let now = Date()
        let queued = oneOffJob(), running = oneOffJob(), liveQueued = oneOffJob()
        var userTask = TaskDefinition(name: "My Library Cleanup")
        userTask.lastRunDate = now.addingTimeInterval(-ShortcutJobPruner.failedRetention * 10)
        let jobs = [queued, running, liveQueued, userTask]
        let activities: [UUID: ShortcutJobActivity] = [
            queued.id: activity(for: queued, state: .completed, age: ShortcutJobPruner.failedRetention * 2, now: now),
            running.id: activity(for: running, state: .completed, age: ShortcutJobPruner.failedRetention * 2, now: now),
            liveQueued.id: activity(for: liveQueued, state: .queued, age: ShortcutJobPruner.failedRetention * 2, now: now),
        ]

        let pruned = ShortcutJobPruner.jobIDsToPrune(
            jobs: jobs,
            activities: activities,
            queuedIDs: [queued.id],
            runningID: running.id,
            now: now
        )
        #expect(pruned.isEmpty)
    }

    @Test func jobWithoutActivityRecordPrunesAfterFailedRetention() {
        let now = Date()
        var stale = oneOffJob()
        stale.lastRunDate = now.addingTimeInterval(-ShortcutJobPruner.failedRetention - 1)
        var fresh = oneOffJob()
        fresh.lastRunDate = now.addingTimeInterval(-60)
        let neverRan = oneOffJob() // still awaiting its run — keep

        let pruned = ShortcutJobPruner.jobIDsToPrune(
            jobs: [stale, fresh, neverRan], activities: [:], queuedIDs: [], now: now
        )
        #expect(pruned == [stale.id])
    }
}

// MARK: - Janitor

@Suite("Staged job janitor")
struct StagedJobJanitorTests {

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("JanitorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test func flagsStagingFoldersWhoseJobIsGone() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let known = UUID(), orphan = UUID()
        try FileManager.default.createDirectory(at: root.appendingPathComponent(known.uuidString), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(orphan.uuidString), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("not-a-uuid"), withIntermediateDirectories: true)
        try Data([0x01]).write(to: root.appendingPathComponent("loose-file"))

        let orphans = StagedJobJanitor.orphanedStagingFolders(root: root, knownJobIDs: [known])
        #expect(Set(orphans.map(\.lastPathComponent)) == [orphan.uuidString, "not-a-uuid"])
    }

    @Test func flagsOnlyStaleIntentTempDirectories() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let stale = root.appendingPathComponent("SamiIntent-old")
        let fresh = root.appendingPathComponent("SamiIntentProbe-new")
        let unrelated = root.appendingPathComponent("SomethingElse-old")
        for dir in [stale, fresh, unrelated] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let oldDate = now.addingTimeInterval(-StagedJobJanitor.tempGracePeriod - 60)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: stale.path)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: unrelated.path)

        let flagged = StagedJobJanitor.strandedTempDirectories(root: root, now: now)
        #expect(flagged.map(\.lastPathComponent) == ["SamiIntent-old"])
    }
}
