//
//  DeleteConfirmationTests.swift
//  SamiTests
//
//  The Sami Delete Helper may confirm the system's "Allow Sami to delete…" sheet, and
//  only for a deletion Sami has just asked for. This is Sami's half of that bargain:
//  the helper is armed for exactly the request being made, released afterwards even
//  when the request fails, and never consulted unless the person switched it on.
//  Hermetic: the helper is a scripted fake.
//

import Foundation
import Security
import Testing

@testable import Sami

/// Records every call so a test can assert what Sami asked of the helper, in order.
nonisolated final class FakeHelper: DeleteHelperTransport, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var calls: [String] = []
    var pingResult: (version: Int, accessibilityGranted: Bool)?
    var armResult = true

    init(ping: (version: Int, accessibilityGranted: Bool)? = (DeleteConfirmation.protocolVersion, true)) {
        pingResult = ping
    }

    private func record(_ s: String) { lock.lock(); calls.append(s); lock.unlock() }

    func ping() async -> (version: Int, accessibilityGranted: Bool)? {
        record("ping"); return pingResult
    }
    func arm(requestID: String, itemCount: Int, ttl: TimeInterval) async -> Bool {
        record("arm:\(itemCount)"); return armResult
    }
    func disarm(requestID: String) async -> String {
        record("disarm"); return "confirmed"
    }
}

private nonisolated struct Boom: Error {}

@Suite("DeleteConfirmation", .serialized) struct DeleteConfirmationTests {
    @Test func switchedOffNeverTouchesTheHelper() async {
        let helper = FakeHelper()
        var ran = 0
        await DeleteConfirmation.cover(count: 3, enabled: false, transport: helper) { ran += 1 }
        #expect(ran == 1)
        #expect(helper.calls.isEmpty)
    }

    @Test func armsForTheExactCountThenReleases() async {
        let helper = FakeHelper()
        var armedWhenRan = false
        await DeleteConfirmation.cover(count: 4, enabled: true, transport: helper) {
            armedWhenRan = helper.calls.contains("arm:4")
        }
        #expect(armedWhenRan)
        #expect(helper.calls == ["ping", "arm:4", "disarm"])
    }

    @Test func releasesTheHelperEvenWhenTheDeletionFails() async {
        let helper = FakeHelper()
        await #expect(throws: Boom.self) {
            try await DeleteConfirmation.cover(count: 1, enabled: true, transport: helper) { throw Boom() }
        }
        #expect(helper.calls == ["ping", "arm:1", "disarm"])
    }

    @Test func aMissingHelperLeavesTheNormalPrompt() async {
        var ran = 0
        await DeleteConfirmation.cover(count: 2, enabled: true, transport: nil) { ran += 1 }
        let helper = FakeHelper(ping: nil)
        await DeleteConfirmation.cover(count: 2, enabled: true, transport: helper) { ran += 1 }
        #expect(ran == 2)
        #expect(helper.calls == ["ping"])
    }

    @Test func noAccessibilityMeansNoArming() async {
        let helper = FakeHelper(ping: (DeleteConfirmation.protocolVersion, false))
        var ran = 0
        await DeleteConfirmation.cover(count: 2, enabled: true, transport: helper) { ran += 1 }
        #expect(ran == 1)
        #expect(helper.calls == ["ping"])
    }

    @Test func aHelperSpeakingAnotherProtocolVersionIsIgnored() async {
        let helper = FakeHelper(ping: (DeleteConfirmation.protocolVersion + 1, true))
        await DeleteConfirmation.cover(count: 2, enabled: true, transport: helper) {}
        #expect(helper.calls == ["ping"])
    }

    @Test func aRefusedArmStillRunsTheDeletionAndSkipsDisarm() async {
        let helper = FakeHelper()
        helper.armResult = false
        var ran = 0
        await DeleteConfirmation.cover(count: 5, enabled: true, transport: helper) { ran += 1 }
        #expect(ran == 1)
        #expect(helper.calls == ["ping", "arm:5"])
    }

    @Test func anEmptyDeletionNeverArms() async {
        let helper = FakeHelper()
        await DeleteConfirmation.cover(count: 0, enabled: true, transport: helper) {}
        #expect(helper.calls.isEmpty)
    }

    @Test func settingsOffersTheSwitchOnlyForAnInstalledHelper() async {
        #expect(await DeleteConfirmation.helperStatus(transport: nil) == .notInstalled)
        #expect(await DeleteConfirmation.helperStatus(transport: FakeHelper(ping: nil)) == .notInstalled)
        #expect(await DeleteConfirmation.helperStatus(transport: FakeHelper(ping: (DeleteConfirmation.protocolVersion, false))) == .needsAccessibility)
        #expect(await DeleteConfirmation.helperStatus(transport: FakeHelper()) == .ready)
    }

    @Test func theSwitchIsOffByDefault() {
        let suite = "DeleteConfirmationTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(defaults.bool(forKey: DeleteConfirmation.defaultsKey) == false)
    }
    #if os(macOS)
    /// A requirement that does not parse is refused by the system at connection time, so the
    /// helper would never be reachable. Parse it here, and check it names the helper's
    /// identity, so a typo shows up in this suite and not as a silently missing helper.
    @Test func theHelperIsPinnedToItsOwnSignature() throws {
        let text = DeleteHelperXPCTransport.helperRequirement
        var requirement: SecRequirement?
        #expect(SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess)
        #expect(requirement != nil)
        #expect(text.contains("identifier \"com.blainemiller.sami.deletehelper\""))
        #expect(text.contains("certificate leaf[subject.OU] = \"8ZVSPZYSVF\""))
        #expect(text.hasPrefix("anchor apple generic"))
    }
    #endif
}
