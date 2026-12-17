//
//  UITestModeTests.swift
//  SamiTests
//
//  The DEBUG-only UI-test launch (SamiUITestMode) and the launch router it
//  shares with the App Store screenshot capture (LaunchRoute). The UI tests
//  rely on both; these pin down what they produce without a UI: the fixture
//  files and their shapes, the scenarios' tasks, the in-memory statistics,
//  and every route name.
//

import AVFoundation
import Foundation
import ImageIO
import PDFKit
import SwiftData
import Testing
@testable import Sami

@Suite("UI-test launch", .serialized)
@MainActor
struct UITestModeTests {

    // MARK: - Arguments

    @Test("Flag values are read from the argument after the flag")
    func flagValues() {
        let arguments = ["Sami", "-UITestMode", "-UITestScenario", "empty", "-UITestOpen"]
        #expect(SamiUITestMode.value(after: "-UITestScenario", in: arguments) == "empty")
        #expect(SamiUITestMode.value(after: "-UITestOpen", in: arguments) == nil, "a flag with nothing after it")
        #expect(SamiUITestMode.value(after: "-Missing", in: arguments) == nil)
    }

    @Test("A unit-test host is not a UI-test launch, and keeps the standard defaults")
    func inactiveHere() {
        #expect(!SamiUITestMode.isActive)
        #expect(SamiAppDefaults.store === UserDefaults.standard)
        #expect(!PhotosService.isOffLimits)
        #expect(SamiUITestMode.scenario == .populated, "populated unless asked otherwise")
        #expect(SamiUITestMode.openRoute == nil)
        #expect(!SamiUITestMode.showsWelcome)
        #expect(!SamiUITestMode.showsMenuBar)
    }

    @Test("Each launch's Keychain services are its own")
    func keychainServices() {
        #expect(SamiUITestMode.keychainServices.allSatisfy { $0.hasSuffix(".ui-tests") })
        #expect(!SamiUITestMode.keychainServices.contains(TaskDefinition.keychainService))
        #expect(!SamiUITestMode.keychainServices.contains(FolderService.bookmarkKeychainService))
    }

    // MARK: - Fixtures

    @Test("The still fixtures are real pictures, a PDF and a Flash movie")
    func stillFixtures() throws {
        try SamiUITestMode.Fixtures.writeStillFixtures()
        defer { try? FileManager.default.removeItem(at: SamiUITestMode.Fixtures.root) }

        let folder = SamiUITestMode.Fixtures.folder
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(names == SamiUITestMode.Fixtures.folderFileNames.sorted())

        for name in ["Beach.jpg", "Forest.jpg", "Harbour.jpg", "Diagram.png"] {
            let url = folder.appendingPathComponent(name)
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            let type = CGImageSourceGetType(source) as String?
            #expect(type == (name.hasSuffix("png") ? "public.png" : "public.jpeg"), "\(name): \(type ?? "nil")")
            #expect(CGImageSourceCreateImageAtIndex(source, 0, nil) != nil)
        }
        let pdf = try #require(PDFDocument(url: folder.appendingPathComponent("Notes.pdf")))
        #expect(pdf.pageCount == 1)

        let swf = try Data(contentsOf: SamiUITestMode.Fixtures.swfMovie)
        #expect(swf.prefix(3) == Data("FWS".utf8))

        // Every fixture the folder task sees is a file the scan accepts.
        let assets = try names.map { try FileAsset(url: folder.appendingPathComponent($0)) }
        #expect(assets.allSatisfy { $0.fileSize > 0 })
    }

    @Test("The backup fixture reads as two archived photos and two loose files")
    func backupFixture() throws {
        try SamiUITestMode.Fixtures.writeStillFixtures()
        defer { try? FileManager.default.removeItem(at: SamiUITestMode.Fixtures.root) }

        let items = try ArchiveCatalog.scan(root: SamiUITestMode.Fixtures.backup)
        #expect(items.count == 4)
        let archived = items.filter { $0.manifest != nil }
        #expect(Set(archived.map(\.displayName)) == ["IMG_0001.JPG", "IMG_0002.JPG"])
        let summer = try #require(archived.first { $0.displayName == "IMG_0001.JPG" }?.manifest)
        #expect(summer.isFavorite)
        #expect(summer.albums.compactMap(\.title) == ["Summer"])
        #expect(summer.pixelWidth == 480 && summer.pixelHeight == 360)

        let loose = items.filter { $0.manifest == nil }
        #expect(Set(loose.map(\.displayName)) == ["Loose.jpg", "Screenshot.png"])
        // Loose files are dated by their folder.
        let looseDate = try #require(loose.first { $0.displayName == "Loose.jpg" }?.date)
        #expect(Calendar.current.component(.year, from: looseDate) == 2023)
        // Newest first.
        #expect(items.first?.date ?? .distantPast >= items.last?.date ?? .distantFuture)
    }

    @Test("The clip and the song are playable media of about a second")
    func timedFixtures() async throws {
        try SamiUITestMode.Fixtures.writeStillFixtures()
        defer { try? FileManager.default.removeItem(at: SamiUITestMode.Fixtures.root) }
        await SamiUITestMode.Fixtures.writeTimedFixtures()

        let clip = AVURLAsset(url: SamiUITestMode.Fixtures.media.appendingPathComponent("Clip.mp4"))
        let video = try await clip.loadTracks(withMediaType: .video)
        #expect(video.count == 1)
        let clipLength = try await clip.load(.duration).seconds
        #expect(clipLength > 0.5 && clipLength < 2, "clip: \(clipLength)s")

        let song = AVURLAsset(url: SamiUITestMode.Fixtures.media.appendingPathComponent("Song.m4a"))
        let audio = try await song.loadTracks(withMediaType: .audio)
        #expect(audio.count == 1)
        let songLength = try await song.load(.duration).seconds
        #expect(songLength > 0.5 && songLength < 2, "song: \(songLength)s")

        #expect(SamiUITestMode.Fixtures.quickTaskFiles.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        #expect(SamiUITestMode.Fixtures.tagFiles.map(\.lastPathComponent) == ["Clip.mp4", "Song.m4a"])

        // Written once: a second call keeps what is there.
        let before = try FileManager.default.attributesOfItem(atPath: clip.url.path)[.modificationDate] as? Date
        await SamiUITestMode.Fixtures.writeTimedFixtures()
        let after = try FileManager.default.attributesOfItem(atPath: clip.url.path)[.modificationDate] as? Date
        #expect(before == after)
    }

    // MARK: - Scenarios

    @Test("The empty scenario has no tasks")
    func emptyScenario() {
        #expect(SamiUITestMode.scenarioTasks(scenario: .empty).isEmpty)
    }

    @Test("The populated scenario: a folder task with a backup, an automated Photos task, a finished Shortcuts job")
    func populatedScenario() throws {
        try SamiUITestMode.Fixtures.writeStillFixtures()
        let now = Date()
        let tasks = SamiUITestMode.scenarioTasks(scenario: .populated, now: now)
        defer {
            FolderService.deleteBookmark(for: "ui-test-folder")
            FolderService.deleteBookmark(for: "ui-test-backup")
            try? FileManager.default.removeItem(at: SamiUITestMode.Fixtures.root)
        }

        #expect(tasks.map(\.name) == [SamiUITestMode.Names.folderTask, SamiUITestMode.Names.photosTask,
                                      SamiUITestMode.Names.shortcutJob])
        let folder = tasks[0]
        #expect(folder.mediaTypeFilter.minFileSize == 0)
        #expect(folder.mediaTypeFilter.olderThan.isImmediate)
        #expect(folder.optimizationConfig.createBackup)
        #expect(folder.lastRunSummary == SamiUITestMode.demoSummary)
        #expect(!folder.notifyOnSuccess && !folder.notifyOnFailure)
        guard case .localFolder(let key, _) = folder.sourceType, let key else {
            Issue.record("the folder task has no folder")
            return
        }
        #expect(FolderService.loadBookmarkFromKeychain(forKey: String(decoding: key, as: UTF8.self)) != nil)

        // Its backup is a destination the browser offers.
        let destinations = BackupDestination.all(in: tasks)
        #expect(destinations.count == 1)
        #expect(destinations.first?.url.standardizedFileURL.lastPathComponent == SamiUITestMode.Names.backupFolder)

        let photos = tasks[1]
        #expect(photos.sourceType == .photosLibrary)
        #expect(photos.automationRules?.isAutomated == true)
        #expect(photos.automationRules?.scheduleInterval == .weekly)

        let job = tasks[2]
        #expect(job.isOneOffShortcutJob)
        #expect(job.lastRunDate == now.addingTimeInterval(-120))
        // Recent enough that the pruner keeps it in Shortcut History.
        #expect(ShortcutJobPruner.jobIDsToPrune(jobs: tasks, activities: [:], queuedIDs: [], now: now).isEmpty)
    }

    @Test("Seeding writes the folder task's run history and the statistics")
    func seedRecords() throws {
        let schema = Schema([OptimizedAssetRecord.self, TaskRunRecord.self])
        let container = try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
        let defaults = try #require(UserDefaults(suiteName: "UITestModeTests.\(UUID().uuidString)"))
        let stats = CloudStatsService(cloud: InMemoryCloudKeyValueStore(), defaults: defaults, syncEnabled: { false })
        let folder = TaskDefinition(name: SamiUITestMode.Names.folderTask, sourceType: .localFolder(bookmark: nil))

        SamiUITestMode.seedRecords(in: container, tasks: [folder], scenario: .empty, stats: stats)
        #expect(try ModelContext(container).fetch(FetchDescriptor<TaskRunRecord>()).isEmpty, "nothing for empty")

        SamiUITestMode.seedRecords(in: container, tasks: [folder], scenario: .populated, stats: stats)
        let runs = try ModelContext(container).fetch(FetchDescriptor<TaskRunRecord>())
        #expect(runs.count == 2)
        #expect(runs.allSatisfy { $0.taskId == folder.id })
        #expect(stats.totals.items == 42)
        #expect(stats.totals.originalBytes - stats.totals.optimizedBytes == 315_000_000)
    }

    // MARK: - Statistics without iCloud

    @Test("The in-memory key-value store keeps what it is given, and nothing else")
    func inMemoryStore() {
        let store = InMemoryCloudKeyValueStore()
        #expect(store.dictionaryRepresentation.isEmpty)
        store.set(Data([1, 2]), forKey: "data")
        store.set(2.5, forKey: "number")
        #expect(store.data(forKey: "data") == Data([1, 2]))
        #expect(store.double(forKey: "number") == 2.5)
        #expect(store.longLong(forKey: "missing") == 0)
        #expect(store.double(forKey: "missing") == 0)
        #expect(store.synchronize())
        store.removeObject(forKey: "data")
        #expect(store.data(forKey: "data") == nil)
        #expect(store.dictionaryRepresentation.count == 1)
    }

    @Test("The UI-test statistics service starts empty and counts what is recorded")
    func uiTestStats() {
        let stats = SamiUITestMode.makeCloudStats()
        stats.resetStats()
        #expect(stats.totals.items == 0)
        #expect(!stats.isSyncEnabled)
        stats.recordOptimization(itemsSaved: 3, originalSize: 300, optimizedSize: 100, type: "JPEG")
        #expect(stats.totals.items == 3)
        stats.resetStats()
    }
}

// MARK: - Launch routes

@Suite("Launch routes")
struct LaunchRouteTests {

    @Test("The screenshot capture's scenes open the screens they always did")
    func screenshotScenes() {
        let expected: [String: LaunchRoute?] = [
            "preview": .preview, "compare": .preview, "tags": .tags, "convert": .quickTask,
            "live-photos": .livePhotos, "automation": .editFirstTask, "history": .history,
            "statistics": .statistics, "welcome": nil, "tasks": nil, "anything-else": nil,
        ]
        for (scene, route) in expected {
            #expect(LaunchRoute.screenshot(scene: scene) == route, "\(scene)")
        }
    }

    @Test("Every route has exactly one UI-test name")
    func uiTestNames() {
        let names = ["preview", "tags", "quick", "live", "edit", "history", "statistics", "swf",
                     "backups", "settings", "deletionQueue", "new", "error"]
        let routes = names.compactMap(LaunchRoute.uiTest(name:))
        #expect(routes.count == names.count)
        #expect(Set(routes) == Set(LaunchRoute.allCases))
        #expect(LaunchRoute.uiTest(name: "nope") == nil)
    }

    @Test("A launch with neither flag asks for nothing")
    @MainActor
    func nothingRequested() {
        #expect(LaunchRoute.requested == nil)
    }
}
