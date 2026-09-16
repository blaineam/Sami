import Foundation
import Testing
@testable import Sami

/// Totals kept per device and added up, as two devices sharing one iCloud
/// store would see them.
@MainActor
@Suite("iCloud statistics")
struct CloudStatsTests {

    /// iCloud key-value storage, in memory, shared by the "devices" in a test.
    final class FakeCloud: CloudKeyValueStore {
        var values: [String: Any] = [:]
        var dictionaryRepresentation: [String: Any] { values }
        func data(forKey key: String) -> Data? { values[key] as? Data }
        func longLong(forKey key: String) -> Int64 { values[key] as? Int64 ?? 0 }
        func double(forKey key: String) -> Double { values[key] as? Double ?? 0 }
        func set(_ value: Data?, forKey key: String) { values[key] = value }
        func set(_ value: Double, forKey key: String) { values[key] = value }
        func removeObject(forKey key: String) { values[key] = nil }
        func synchronize() -> Bool { true }
    }

    private func device(_ cloud: FakeCloud, sync: Bool = true) -> CloudStatsService {
        let defaults = UserDefaults(suiteName: "sami.tests.stats.\(UUID().uuidString)")!
        return CloudStatsService(cloud: cloud, defaults: defaults, syncEnabled: { sync })
    }

    @Test("types are counted by name whatever their case, not all as unknown")
    func typeNames() {
        #expect(CloudStatsService.typeName("JPEG") == "JPEG")
        #expect(CloudStatsService.typeName("jpeg") == "JPEG")
        #expect(CloudStatsService.typeName("Video") == "Video")
        #expect(CloudStatsService.typeName("webp") == "WebP")
        #expect(CloudStatsService.typeName("floppy") == "Unknown")
        #expect(CloudStatsService.typeName(forExtension: "MOV") == "Video")
        #expect(CloudStatsService.typeName(forExtension: "heic") == "HEIF")
    }

    @Test("two devices recording at once both count")
    func devicesDoNotOverwrite() {
        let cloud = FakeCloud()
        let phone = device(cloud)
        let mac = device(cloud)

        phone.recordOptimization(itemsSaved: 1, originalSize: 1000, optimizedSize: 400, type: "JPEG")
        mac.recordOptimization(itemsSaved: 2, originalSize: 5000, optimizedSize: 1000, type: "Video")

        for viewer in [phone, mac] {
            let totals = viewer.totals
            #expect(totals.items == 3)
            #expect(totals.originalBytes == 6000)
            #expect(totals.optimizedBytes == 1400)
            #expect(totals.byType == ["JPEG": 1, "Video": 2])
        }
    }

    @Test("with sync off, this device's work is still shown, and nothing is published")
    func localWithoutSync() {
        let cloud = FakeCloud()
        let offline = device(cloud, sync: false)
        offline.recordOptimization(itemsSaved: 1, originalSize: 10, optimizedSize: 4, type: "PNG")
        #expect(offline.totals.items == 1)
        #expect(cloud.values.isEmpty)

        let other = device(cloud)
        other.recordOptimization(itemsSaved: 5, originalSize: 50, optimizedSize: 20, type: "PNG")
        #expect(offline.totals.items == 1, "an offline device should not read iCloud")
    }

    @Test("a reset on one device zeroes every device, and later work counts again")
    func resetEverywhere() {
        let cloud = FakeCloud()
        let phone = device(cloud)
        let mac = device(cloud)
        phone.recordOptimization(itemsSaved: 4, originalSize: 400, optimizedSize: 100, type: "JPEG")
        mac.recordOptimization(itemsSaved: 2, originalSize: 200, optimizedSize: 50, type: "PDF")

        phone.resetStats()
        #expect(phone.totals.items == 0)
        #expect(mac.totals.items == 0)

        mac.recordOptimization(itemsSaved: 1, originalSize: 10, optimizedSize: 5, type: "PDF")
        #expect(phone.totals.items == 1)
        #expect(mac.totals.byType == ["PDF": 1])
    }

    @Test("the old shared total is imported once, as its own device, with its types fixed")
    func legacyImport() throws {
        let cloud = FakeCloud()
        cloud.values[CloudStatsService.Keys.legacyItems] = Int64(7)
        cloud.values[CloudStatsService.Keys.legacyOriginal] = Int64(7000)
        cloud.values[CloudStatsService.Keys.legacyOptimized] = Int64(2000)
        cloud.values[CloudStatsService.Keys.legacyByType] = try JSONEncoder().encode(["unknown": 7])

        let first = device(cloud)
        let second = device(cloud)
        #expect(first.totals.items == 7)
        #expect(second.totals.items == 7, "the history was counted twice")

        // The migration of local SwiftData history is skipped: the old
        // total already holds it.
        second.mergeLocalStats(totalItems: 3, totalOriginal: 300, totalOptimized: 100,
                               typeBreakdown: ["JPEG": 3])
        #expect(second.totals.items == 7)
    }

    @Test("with no old total, a device's local history is added once")
    func localHistory() {
        let cloud = FakeCloud()
        let fresh = device(cloud)
        fresh.mergeLocalStats(totalItems: 3, totalOriginal: 300, totalOptimized: 100,
                              typeBreakdown: ["JPEG": 2, "Video": 1])
        fresh.mergeLocalStats(totalItems: 3, totalOriginal: 300, totalOptimized: 100,
                              typeBreakdown: ["JPEG": 2, "Video": 1])
        #expect(fresh.totals.items == 3)
        #expect(fresh.totals.byType == ["JPEG": 2, "Video": 1])
    }
}
