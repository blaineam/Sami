//
//  ModelSurfaceTests.swift
//  SamiTests
//
//  Hermetic tests for small pieces of model and service logic that nothing
//  else pinned: the resource-usage and time-window enums, the media type
//  capability table, archive file-name sanitising, and the File Provider
//  coordinator's behaviour on an ordinary local file.
//

import Foundation
import Testing
@testable import Sami

@Suite("Resource usage levels")
struct ResourceUsageLevelTests {
    @Test("Low yields, normal is balanced, maximum is the highest priority")
    func priorities() {
        #expect(ResourceUsageLevel.low.taskPriority == .utility)
        #expect(ResourceUsageLevel.normal.taskPriority == .medium)
        #expect(ResourceUsageLevel.unlimited.taskPriority == .userInitiated)
    }

    @Test("Only the low level halves the recommended concurrency")
    func concurrency() {
        #expect(ResourceUsageLevel.low.concurrencyMultiplier == 0.5)
        #expect(ResourceUsageLevel.normal.concurrencyMultiplier == 1.0)
        #expect(ResourceUsageLevel.unlimited.concurrencyMultiplier == 1.0)
    }

    @Test("Every level has a distinct id, name and explanation")
    func uniqueText() {
        let all = ResourceUsageLevel.allCases
        #expect(Set(all.map(\.id)).count == all.count)
        #expect(Set(all.map(\.displayName)).count == all.count)
        #expect(Set(all.map(\.description)).count == all.count)
        #expect(all.allSatisfy { !$0.displayName.isEmpty && !$0.description.isEmpty })
    }

    @Test("Levels survive a persisted round trip by raw value")
    func codable() throws {
        for level in ResourceUsageLevel.allCases {
            let data = try JSONEncoder().encode(level)
            #expect(try JSONDecoder().decode(ResourceUsageLevel.self, from: data) == level)
        }
    }
}

@Suite("Time windows")
struct TimeWindowTests {
    @Test("Day counts grow with the window, and none means no restriction")
    func days() {
        let days = TimeWindow.allCases.map(\.days)
        #expect(days == days.sorted())
        #expect(TimeWindow.immediately.days == 0)
        #expect(TimeWindow.immediately.isImmediate)
        #expect(TimeWindow.allCases.filter(\.isImmediate) == [.immediately])
        #expect(TimeWindow.oneYear.days == 365)
    }

    @Test("The immediate window's cutoff admits every asset")
    func immediateCutoff() {
        #expect(TimeWindow.immediately.date == .distantFuture)
    }

    @Test("A windowed cutoff lies that many days in the past")
    func windowedCutoff() {
        let cutoff = TimeWindow.oneMonth.date
        let expected = Date(timeIntervalSinceNow: -30 * 86_400)
        // Calendar arithmetic may shift by an hour across a DST change.
        #expect(abs(cutoff.timeIntervalSince(expected)) < 2 * 3_600)
        #expect(cutoff < Date())
    }

    @Test("Stored raw values stay English while the display name is separate")
    func rawValuesAreStable() {
        #expect(TimeWindow(rawValue: "1 Month") == .oneMonth)
        #expect(TimeWindow(rawValue: "No Minimum") == .immediately)
        #expect(TimeWindow.allCases.allSatisfy { !$0.localizedName.isEmpty && !$0.description.isEmpty })
        #expect(Set(TimeWindow.allCases.map(\.id)).count == TimeWindow.allCases.count)
    }
}

@Suite("Schedule intervals")
struct ScheduleIntervalTests {
    @Test("Durations are a day, a week and thirty days")
    func durations() {
        #expect(ScheduleInterval.daily.duration == 86_400)
        #expect(ScheduleInterval.weekly.duration == 7 * 86_400)
        #expect(ScheduleInterval.monthly.duration == 30 * 86_400)
    }

    @Test("Each interval has its own id, name and icon")
    func presentation() {
        let all = ScheduleInterval.allCases
        #expect(Set(all.map(\.id)).count == all.count)
        #expect(Set(all.map(\.localizedName)).count == all.count)
        #expect(Set(all.map(\.icon)).count == all.count)
    }
}

@Suite("Media resource types")
struct MediaResourceTypeTests {
    @Test("Anything that can be optimized says how, and the rest say why not")
    func capabilityAndDescription() {
        for type in MediaResourceType.allCases {
            #expect(!type.compressionDescription.isEmpty)
            #expect(!type.icon.isEmpty)
        }
        #expect(MediaResourceType.heif.canOptimize == false)
        #expect(MediaResourceType.unknown.canOptimize == false)
        #expect(MediaResourceType.heif.compressionDescription == "Already optimized")
        #expect(MediaResourceType.unknown.compressionDescription == "Cannot optimize")
        let optimizable = MediaResourceType.allCases.filter(\.canOptimize)
        #expect(optimizable.contains(.webp) && optimizable.contains(.video) && optimizable.contains(.pdf))
    }

    @Test("Ids are unique")
    func ids() {
        #expect(Set(MediaResourceType.allCases.map(\.id)).count == MediaResourceType.allCases.count)
    }
}

@Suite("Archive file names")
struct ArchiveSanitizeTests {
    @Test("Path separators and colons cannot escape the archive folder")
    func separators() {
        #expect(PhotoArchive.sanitize("a/b\\c:d") == "a_b_c_d")
        #expect(PhotoArchive.sanitize("x/../escape") == "x_.._escape")
        #expect(PhotoArchive.sanitize("../escape") == "Photo")
    }

    @Test("Empty, blank and hidden names fall back to a neutral one")
    func fallbacks() {
        #expect(PhotoArchive.sanitize("") == "Photo")
        #expect(PhotoArchive.sanitize("   \n") == "Photo")
        #expect(PhotoArchive.sanitize(".hidden") == "Photo")
        #expect(PhotoArchive.sanitize("\0") == "Photo")
    }

    @Test("Ordinary names pass through, trimmed")
    func ordinary() {
        #expect(PhotoArchive.sanitize("  IMG_0042 ") == "IMG_0042")
        #expect(PhotoArchive.sanitize("Café 日本") == "Café 日本")
    }
}

@Suite("Remote file coordinator on local files")
struct RemoteFileCoordinatorLocalTests {
    private struct Boom: Error {}

    private func tempFile() throws -> (URL, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SamiRemoteCoordinator-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("a.txt")
        try Data("hello".utf8).write(to: file)
        return (dir, file)
    }

    @Test("A local file needs no materialization and the block's value is returned")
    func localPassThrough() async throws {
        let (dir, file) = try tempFile()
        defer { try? FileManager.default.removeItem(at: dir) }
        let coordinator = RemoteFileCoordinator()
        try await coordinator.materialize(file)
        await coordinator.evictIfPossible(file)
        let value = try await coordinator.withMaterialized(file, evictAfter: true) {
            try String(contentsOf: file, encoding: .utf8)
        }
        #expect(value == "hello")
        // Eviction is a no-op for a local file: the bytes are still there.
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("An error thrown by the block propagates and the file is untouched")
    func blockErrorPropagates() async throws {
        let (dir, file) = try tempFile()
        defer { try? FileManager.default.removeItem(at: dir) }
        let coordinator = RemoteFileCoordinator()
        await #expect(throws: Boom.self) {
            try await coordinator.withMaterialized(file, evictAfter: true) { throw Boom() }
        }
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("The failure message names the file")
    func errorDescription() {
        let url = URL(fileURLWithPath: "/tmp/photo.jpg")
        let error = RemoteFileCoordinator.CoordinatorError.materializationFailed(url, Boom())
        #expect(error.errorDescription?.contains("photo.jpg") == true)
    }
}
