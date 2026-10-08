//
//  PersistenceMigrationTests.swift
//  SamiTests
//
//  What Sami keeps between launches, and how older installs' data moves
//  forward: task definitions and folder bookmarks live in the Keychain and
//  migrate there out of UserDefaults exactly once; settings round-trip
//  through UserDefaults and old payloads still decode.
//
//  Every test uses its own Keychain service and its own defaults suite, so
//  nothing here reads or writes the test host's real tasks, bookmarks or
//  settings. Tagged for `soren migrate Sami` (see soren.config.mjs).
//

import Foundation
import Security
import Testing

@testable import Sami

@MainActor
@Suite("Persistence and migration", .serialized)
struct PersistenceMigrationTests {

    /// A Keychain service and a defaults suite used by one test only.
    final class Sandbox {
        let service = "com.sami.tests.\(UUID().uuidString)"
        let suiteName = "sami.tests.persistence.\(UUID().uuidString)"
        let defaults: UserDefaults

        init() {
            defaults = UserDefaults(suiteName: suiteName)!
        }

        /// Every item stored under this sandbox's service.
        func keychainItemCount() -> Int {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecMatchLimit as String: kSecMatchLimitAll,
                kSecReturnAttributes as String: true,
            ]
            var result: AnyObject?
            guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return 0 }
            return (result as? [[String: Any]])?.count ?? 0
        }

        deinit {
            SecItemDelete([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
            ] as CFDictionary)
            defaults.removePersistentDomain(forName: suiteName)
        }
    }

    private static func sampleTasks() -> [TaskDefinition] {
        var photos = TaskDefinition(name: "Shrink old videos")
        photos.mediaTypeFilter.minFileSize = 123_456
        photos.optimizationConfig.livePhotoHandling = .keepLive
        photos.automationRules = AutomationRules()
        var folder = TaskDefinition(
            name: "Camera dumps",
            sourceType: .localFolder(bookmark: Data("com.sami.folder.key".utf8)))
        folder.notifyOnSuccess = false
        return [photos, folder]
    }

    // MARK: Task definitions

    @Test("Tasks saved to the Keychain load back the same, and nothing is left in UserDefaults")
    func tasksRoundTrip() throws {
        let box = Sandbox()
        let tasks = Self.sampleTasks()

        TaskDefinition.saveAll(tasks, keychainService: box.service, defaults: box.defaults)
        let loaded = TaskDefinition.loadAll(keychainService: box.service, defaults: box.defaults)

        #expect(loaded.map(\.id) == tasks.map(\.id))
        #expect(loaded.map(\.name) == tasks.map(\.name))
        #expect(loaded[0].mediaTypeFilter.minFileSize == 123_456)
        #expect(loaded[0].optimizationConfig.livePhotoHandling == .keepLive)
        #expect(loaded[1].sourceType == tasks[1].sourceType)
        #expect(!loaded[1].notifyOnSuccess)
        #expect(box.defaults.data(forKey: TaskDefinition.userDefaultsKey) == nil)
        #expect(box.keychainItemCount() == 1)
    }

    @Test("A task's last run summary survives a save and load")
    func lastRunSummaryRoundTrips() throws {
        let box = Sandbox()
        var task = TaskDefinition(name: "Ran once")
        task.lastRunDate = Date(timeIntervalSince1970: 1_700_000_000)
        task.lastRunSummary = OptimizationSummary(
            totalAssets: 12, successfulOptimizations: 11, failedOptimizations: 1,
            totalOriginalSize: 48_000_000, totalOptimizedSize: 12_000_000, duration: 21)
        TaskDefinition.saveAll([task], keychainService: box.service, defaults: box.defaults)

        // It used to be left out of the stored form, so after a relaunch the
        // list's "Last:" line lost its "11 items, 36 MB saved".
        let loaded = try #require(TaskDefinition.loadAll(keychainService: box.service, defaults: box.defaults).first)
        #expect(loaded.lastRunSummary == task.lastRunSummary)
        #expect(loaded.lastRunDate == task.lastRunDate)
    }

    @Test("A task saved before summaries were kept loads with none")
    func taskWithoutSummaryDecodes() throws {
        var json = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(TaskDefinition(name: "Old"))) as? [String: Any])
        json.removeValue(forKey: "lastRunSummary")
        let decoded = try JSONDecoder().decode(TaskDefinition.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.name == "Old")
        #expect(decoded.lastRunSummary == nil)
    }

    @Test("Saving again replaces the stored list rather than adding to it")
    func tasksSaveReplaces() {
        let box = Sandbox()
        let tasks = Self.sampleTasks()
        TaskDefinition.saveAll(tasks, keychainService: box.service, defaults: box.defaults)
        TaskDefinition.saveAll([tasks[1]], keychainService: box.service, defaults: box.defaults)

        #expect(TaskDefinition.loadAll(keychainService: box.service, defaults: box.defaults).map(\.id) == [tasks[1].id])
        #expect(box.keychainItemCount() == 1)
    }

    @Test("Nothing saved anywhere loads as no tasks")
    func tasksEmpty() {
        let box = Sandbox()
        #expect(TaskDefinition.loadAll(keychainService: box.service, defaults: box.defaults).isEmpty)
    }

    @Test("Tasks an older version left in UserDefaults move into the Keychain, once")
    func tasksMigrateFromUserDefaults() throws {
        let box = Sandbox()
        let tasks = Self.sampleTasks()
        box.defaults.set(try JSONEncoder().encode(tasks), forKey: TaskDefinition.userDefaultsKey)
        #expect(box.keychainItemCount() == 0)

        let first = TaskDefinition.loadAll(keychainService: box.service, defaults: box.defaults)

        #expect(first.map(\.id) == tasks.map(\.id))
        #expect(box.keychainItemCount() == 1, "migrated into the Keychain")
        #expect(box.defaults.data(forKey: TaskDefinition.userDefaultsKey) == nil, "and the plaintext copy removed")

        // A second launch reads the Keychain copy, and the legacy key coming
        // back (say, from a restored backup) does not override it.
        box.defaults.set(try JSONEncoder().encode([TaskDefinition(name: "Stale")]),
                         forKey: TaskDefinition.userDefaultsKey)
        let second = TaskDefinition.loadAll(keychainService: box.service, defaults: box.defaults)
        #expect(second.map(\.id) == tasks.map(\.id))
    }

    @Test("A legacy payload with the old notification flag migrates with that choice kept")
    func tasksMigrateLegacyNotificationFlag() throws {
        let box = Sandbox()
        var json = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(Self.sampleTasks())) as? [[String: Any]])
        for index in json.indices {
            json[index].removeValue(forKey: "notifyOnSuccess")
            json[index].removeValue(forKey: "notifyOnFailure")
            json[index]["sendCompletionNotifications"] = false
        }
        box.defaults.set(try JSONSerialization.data(withJSONObject: json), forKey: TaskDefinition.userDefaultsKey)

        let loaded = TaskDefinition.loadAll(keychainService: box.service, defaults: box.defaults)

        #expect(loaded.count == 2)
        #expect(loaded.allSatisfy { !$0.notifyOnSuccess && !$0.notifyOnFailure })
        // And what was written to the Keychain is the new shape.
        let again = TaskDefinition.loadAll(keychainService: box.service, defaults: UserDefaults(suiteName: box.suiteName)!)
        #expect(again.allSatisfy { !$0.notifyOnSuccess && !$0.notifyOnFailure })
    }

    @Test("A corrupt legacy payload is ignored rather than crashing or wiping the Keychain copy")
    func corruptLegacyIgnored() {
        let box = Sandbox()
        box.defaults.set(Data("not json".utf8), forKey: TaskDefinition.userDefaultsKey)
        #expect(TaskDefinition.loadAll(keychainService: box.service, defaults: box.defaults).isEmpty)

        let tasks = Self.sampleTasks()
        TaskDefinition.saveAll(tasks, keychainService: box.service, defaults: box.defaults)
        box.defaults.set(Data("not json".utf8), forKey: TaskDefinition.userDefaultsKey)
        #expect(TaskDefinition.loadAll(keychainService: box.service, defaults: box.defaults).count == 2)
    }

    // MARK: Folder bookmarks

    @Test("A folder bookmark saved to the Keychain restores to the same folder, and delete removes it")
    func bookmarkRoundTrip() throws {
        let box = Sandbox()
        let folder = try MediaFixtures.directory("bookmark")
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = "com.sami.tests.bookmark.\(UUID().uuidString)"
        box.defaults.set(Data("legacy".utf8), forKey: key)

        try FolderService.saveBookmark(for: folder, key: key, service: box.service, defaults: box.defaults)

        #expect(FolderService.loadBookmarkFromKeychain(forKey: key, service: box.service) != nil)
        #expect(box.defaults.data(forKey: key) == nil, "saving clears any legacy copy")
        let restored = try #require(try FolderService.restoreBookmark(for: key, service: box.service, defaults: box.defaults))
        #expect(restored.standardizedFileURL.resolvingSymlinksInPath().path
                == folder.standardizedFileURL.resolvingSymlinksInPath().path)

        FolderService.deleteBookmark(for: key, service: box.service, defaults: box.defaults)
        #expect(FolderService.loadBookmarkFromKeychain(forKey: key, service: box.service) == nil)
        #expect(try FolderService.restoreBookmark(for: key, service: box.service, defaults: box.defaults) == nil)
    }

    @Test("A bookmark for a file, not a folder, is refused")
    func bookmarkMustBeAFolder() throws {
        let box = Sandbox()
        let folder = try MediaFixtures.directory("bookmark-file")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.jpg")
        try Data("x".utf8).write(to: file)

        #expect(throws: (any Error).self) {
            try FolderService.saveBookmark(for: file, key: "k", service: box.service, defaults: box.defaults)
        }
        #expect(box.keychainItemCount() == 0)
    }

    @Test("A bookmark an older version kept in UserDefaults migrates into the Keychain and the old key goes")
    func bookmarkMigratesFromUserDefaults() throws {
        let box = Sandbox()
        let folder = try MediaFixtures.directory("bookmark-legacy")
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = "com.sami.tests.legacy.\(UUID().uuidString)"
        // Made the way the app made them on each platform.
        #if os(macOS)
        let legacy = try folder.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        #else
        let legacy = try folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        #endif
        box.defaults.set(legacy, forKey: key)

        let restored = try #require(try FolderService.restoreBookmark(for: key, service: box.service, defaults: box.defaults))

        #expect(restored.resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path)
        #expect(box.defaults.data(forKey: key) == nil, "the legacy UserDefaults entry is removed")
        #expect(FolderService.loadBookmarkFromKeychain(forKey: key, service: box.service) == legacy)
    }

    @Test("Bookmarks under one key or service never leak into another")
    func bookmarkIsolation() throws {
        let box = Sandbox()
        let other = Sandbox()
        try FolderService.saveBookmarkToKeychain(Data("one".utf8), forKey: "a", service: box.service)
        try FolderService.saveBookmarkToKeychain(Data("two".utf8), forKey: "b", service: box.service)
        try FolderService.saveBookmarkToKeychain(Data("one-again".utf8), forKey: "a", service: box.service)

        #expect(FolderService.loadBookmarkFromKeychain(forKey: "a", service: box.service) == Data("one-again".utf8))
        #expect(FolderService.loadBookmarkFromKeychain(forKey: "b", service: box.service) == Data("two".utf8))
        #expect(FolderService.loadBookmarkFromKeychain(forKey: "a", service: other.service) == nil)
        #expect(box.keychainItemCount() == 2)
    }

    // MARK: Settings

    @Test("Settings saved to UserDefaults load back exactly")
    func settingsRoundTrip() {
        let box = Sandbox()
        var settings = OptimizationSettings()
        settings.imageQuality = 0.61
        settings.videoCodec = .h264
        settings.maxVideoResolution = .hd720
        settings.maxFrameRate = .fps30
        settings.skipOnLowPowerMode = false
        settings.requireExternalPowerToRun = true
        settings.maxConcurrencyCap = 3
        settings.resourceUsageLevel = .low
        settings.visuallyLosslessImages = true
        settings.showMenuBarExtra = false

        settings.save(to: box.defaults)
        let loaded = OptimizationSettings.load(from: box.defaults)

        #expect(loaded == settings)
        #expect(!OptimizationSettings.readShowMenuBarExtraAtLaunch(from: box.defaults))
    }

    @Test("No saved settings load as the defaults, and the menu bar item defaults to shown")
    func settingsDefaults() {
        let box = Sandbox()
        #expect(OptimizationSettings.load(from: box.defaults) == OptimizationSettings())
        #expect(OptimizationSettings.readShowMenuBarExtraAtLaunch(from: box.defaults))
    }

    @Test("Settings saved with keys this version doesn't know still load")
    func settingsIgnoreUnknownKeys() throws {
        let box = Sandbox()
        var settings = OptimizationSettings()
        settings.pdfImageQuality = 0.42
        var json = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any])
        json["someFutureSetting"] = true
        box.defaults.set(try JSONSerialization.data(withJSONObject: json), forKey: OptimizationSettings.userDefaultsKey)

        #expect(OptimizationSettings.load(from: box.defaults).pdfImageQuality == 0.42)
    }

    @Test("Settings saved by Sami 1.0 keep the choices that existed then")
    func settingsFromVersionOne() throws {
        // The full payload 1.0.0–1.0.3 wrote (a2346dd…ae0e8f1): no cloud sync,
        // run-condition, resource-usage or menu bar keys yet.
        let legacy = """
        {"timeWindow":"1 Month","minImageSizeBytes":1048576,"minVideoSizeBytes":10485760,
         "excludeFavorites":false,"excludeAlbumMembers":true,"skipLivePhotos":true,
         "rawOutputFormat":"HEIF MAX","imageQuality":0.66,"preserveImageHDR":true,
         "videoCodec":"H.265 / HEVC","maxVideoResolution":"720p","maxFrameRate":"30 fps",
         "autoVideoQuality":false,"videoQuality":0.5,"preserveVideoHDR":false,
         "pdfImageQuality":0.7,"createBackup":false,
         "enableBackgroundOptimization":true,"requireExternalPower":true}
        """
        // Control: the same values plus the keys added since do decode, so
        // the failure below is the missing keys and nothing else.
        var completed = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(OptimizationSettings())) as? [String: Any])
        let old = try #require(try JSONSerialization.jsonObject(with: Data(legacy.utf8)) as? [String: Any])
        completed.merge(old) { _, legacyValue in legacyValue }
        let control = try JSONDecoder().decode(
            OptimizationSettings.self, from: JSONSerialization.data(withJSONObject: completed))
        #expect(control.imageQuality == 0.66 && control.maxVideoResolution == .hd720)

        let box = Sandbox()
        box.defaults.set(Data(legacy.utf8), forKey: OptimizationSettings.userDefaultsKey)

        // Synthesized Decodable required every key added since 1.0, so this
        // payload failed to decode and load() reset every setting.
        let loaded = OptimizationSettings.load(from: box.defaults)
        #expect(loaded.imageQuality == 0.66)
        #expect(loaded.maxVideoResolution == .hd720)
        #expect(loaded.maxFrameRate == .fps30)
        #expect(!loaded.excludeFavorites)
        #expect(loaded.enableBackgroundOptimization)
        // Keys 1.0 never wrote take their defaults.
        #expect(loaded.skipOnLowPowerMode == OptimizationSettings().skipOnLowPowerMode)
        #expect(loaded.maxConcurrencyCap == 0)
        #expect(loaded.showMenuBarExtra)
    }

    @Test("A value Sami no longer knows falls back to its default, not every setting")
    func settingsWithAnUnknownValue() throws {
        var json = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(OptimizationSettings())) as? [String: Any])
        json["videoCodec"] = "Some Codec From The Future"
        json["imageQuality"] = 0.6
        let box = Sandbox()
        box.defaults.set(try JSONSerialization.data(withJSONObject: json), forKey: OptimizationSettings.userDefaultsKey)

        let loaded = OptimizationSettings.load(from: box.defaults)
        #expect(loaded.videoCodec == OptimizationSettings().videoCodec)
        #expect(loaded.imageQuality == 0.6)
    }

    @Test("Every setting survives a save and load")
    func settingsRoundTripEveryKey() throws {
        var settings = OptimizationSettings()
        settings.minImageSizeBytes = 1
        settings.visuallyLosslessImages = true
        settings.backupFolderBookmark = Data([7])
        settings.hideDockIconWhenBackgrounded = true
        settings.requireExternalPowerToRun = true
        settings.resourceUsageLevel = .low
        settings.maxConcurrencyCap = 3
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(OptimizationSettings.self, from: data) == settings)
        let keys = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any]).keys
        #expect(keys.contains("maxConcurrencyCap") && keys.contains("backupFolderBookmark"))
    }
}
