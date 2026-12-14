//
//  FreeTierQuotaTests.swift
//  SamiTests
//
//  The free tier: ten distinct items a calendar month, counted when a job
//  starts, with a batch that does not fit processed as far as it goes and the
//  rest reported. Entitled people are never counted.
//
//  Hermetic: each test gets its own UserDefaults suite and a fixed clock.
//

import Foundation
import Testing
import MillerSuite
@testable import Sami

@Suite("Free tier quota")
struct FreeTierQuotaTests {

    /// A quota on a private defaults suite with a clock the test controls.
    private final class Clock: @unchecked Sendable {
        var date: Date
        init(_ date: Date) { self.date = date }
    }

    private static func makeQuota(limit: Int = SamiFreeTier.monthlyItemLimit, clock: Clock = Clock(Date(timeIntervalSince1970: 1_780_000_000)))
        -> (quota: SuiteMonthlyQuota, clock: Clock) {
        let name = "SamiFreeTierTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let quota = SuiteMonthlyQuota(key: SamiFreeTier.quotaKey, limit: limit, defaults: defaults,
                                      calendar: Calendar(identifier: .gregorian), now: { clock.date })
        return (quota, clock)
    }

    private static func ids(_ count: Int, prefix: String = "photo:") -> [String] {
        (0..<count).map { "\(prefix)\($0)" }
    }

    @Test("The free allowance is ten items a month")
    func limitIsTen() {
        #expect(SamiFreeTier.monthlyItemLimit == 10)
        #expect(SamiFreeTier.quotaKey == "sami.items")
    }

    @Test("Ten distinct items are admitted and the eleventh is not")
    func eleventhIsRefused() {
        let (quota, _) = Self.makeQuota()
        for id in Self.ids(10) { #expect(SamiItemAllowance.admit(id, entitled: false, quota: quota)) }
        #expect(quota.used == 10)
        #expect(quota.isExhausted)
        #expect(!SamiItemAllowance.admit("photo:new", entitled: false, quota: quota))
        #expect(quota.used == 10, "a refused item is not counted")
    }

    @Test("An item already counted this month is admitted again for free")
    func repeatsAreFree() {
        let (quota, _) = Self.makeQuota()
        for id in Self.ids(10) { _ = SamiItemAllowance.admit(id, entitled: false, quota: quota) }
        #expect(SamiItemAllowance.admit("photo:3", entitled: false, quota: quota))
        #expect(quota.used == 10)
    }

    @Test("The count starts over in a new calendar month")
    func resetsMonthly() {
        let (quota, clock) = Self.makeQuota()
        for id in Self.ids(10) { _ = SamiItemAllowance.admit(id, entitled: false, quota: quota) }
        #expect(quota.isExhausted)
        clock.date = clock.date.addingTimeInterval(40 * 24 * 3600)
        #expect(quota.used == 0)
        #expect(SamiItemAllowance.admit("photo:new", entitled: false, quota: quota))
    }

    @Test("Entitled people are never counted and never capped")
    func entitledIsUncapped() {
        let (quota, _) = Self.makeQuota()
        for id in Self.ids(250) { #expect(SamiItemAllowance.admit(id, entitled: true, quota: quota)) }
        #expect(quota.used == 0)
        let split = SamiItemAllowance.admitAll(Self.ids(40), entitled: true, quota: quota)
        #expect(split.admitted.count == 40)
        #expect(!split.hitLimit)
    }

    @Test("A batch with more new items than allowance runs what fits and reports the rest")
    func partialBatch() {
        let (quota, _) = Self.makeQuota()
        for id in Self.ids(6, prefix: "earlier:") { _ = SamiItemAllowance.admit(id, entitled: false, quota: quota) }
        let batch = Self.ids(7)
        let split = SamiItemAllowance.admitAll(batch, entitled: false, quota: quota)
        #expect(split.admitted == Array(batch.prefix(4)), "four were left, so the first four go ahead in order")
        #expect(split.skipped == Array(batch.suffix(3)), "the other three are reported as skipped, not dropped")
        #expect(split.hitLimit)
        #expect(split.admitted.count + split.skipped.count == batch.count)
        #expect(quota.used == 10)
    }

    @Test("In a partial batch, items already counted this month still go ahead")
    func partialBatchKeepsKnownItems() {
        let (quota, _) = Self.makeQuota(limit: 3)
        _ = SamiItemAllowance.admitAll(["a", "b", "c"], entitled: false, quota: quota)
        let split = SamiItemAllowance.admitAll(["d", "a", "e", "c"], entitled: false, quota: quota)
        #expect(split.admitted == ["a", "c"])
        #expect(split.skipped == ["d", "e"])
    }

    @Test("A batch that fits entirely is not flagged")
    func batchThatFits() {
        let (quota, _) = Self.makeQuota()
        let split = SamiItemAllowance.admitAll(Self.ids(10), entitled: false, quota: quota)
        #expect(split.admitted.count == 10)
        #expect(split.skipped.isEmpty)
        #expect(!split.hitLimit)
    }

    @Test("Nothing is admitted once the allowance is spent, and the whole batch is reported")
    func spentAllowance() {
        let (quota, _) = Self.makeQuota()
        _ = SamiItemAllowance.admitAll(Self.ids(10, prefix: "old:"), entitled: false, quota: quota)
        let split = SamiItemAllowance.admitAll(Self.ids(3), entitled: false, quota: quota)
        #expect(split.admitted.isEmpty)
        #expect(split.skipped.count == 3)
    }

    @Test("Item ids are stable: the same bytes give the same id, different bytes do not")
    func itemIDs() {
        let a = Data(repeating: 7, count: 1024)
        let b = Data(repeating: 8, count: 1024)
        #expect(SamiItemID.data(a) == SamiItemID.data(Data(a)))
        #expect(SamiItemID.data(a) != SamiItemID.data(b))
        #expect(SamiItemID.photo("ABC/L0/001") == "photo:ABC/L0/001")
    }

    @Test("A copied file keeps its id across copies")
    func copiedFileID() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SamiFreeTier-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bytes = Data((0..<2048).map { UInt8($0 % 251) })
        let first = directory.appendingPathComponent("a.bin")
        let second = directory.appendingPathComponent("b.bin")
        try bytes.write(to: first)
        try bytes.write(to: second)
        #expect(SamiItemID.copiedFile(first) == SamiItemID.copiedFile(second))
        #expect(SamiItemID.copiedFile(first) == SamiItemID.data(bytes))
    }

    @Test("The limit message is the same sentence for every path")
    func limitNote() {
        #expect(SamiSuite.itemLimitNote(skipped: 3).contains("3"))
        #expect(SamiItemLimitError().errorDescription?.isEmpty == false)
    }
}
