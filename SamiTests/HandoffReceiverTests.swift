//
//  HandoffReceiverTests.swift
//  SamiTests
//
//  The hand-off from Lathe: several files and a request document arrive as
//  separate `onOpenURL` callbacks, and have to become one delivery.
//
//  Hermetic. Nothing is opened, nothing is optimized; this covers the
//  collecting and the reading, which is where the decisions are.
//

import Foundation
import Lathe
import Testing

@testable import Sami

@Suite("Handoff receiver")
@MainActor
struct HandoffReceiverTests {

    /// Long enough for the receiver's settle window to elapse.
    private static let settled = Duration.milliseconds(600)

    private static func write(_ handoff: Handoff) throws -> URL {
        try handoff.write()
    }

    private static func media(_ names: [String]) -> [URL] {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("handoff-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return names.map { name in
            let url = directory.appendingPathComponent(name)
            FileManager.default.createFile(atPath: url.path, contents: Data("x".utf8))
            return url
        }
    }

    /// The reason this type exists: acting on the first callback would start a
    /// task for one file and then replace it once per remaining callback.
    @Test("several callbacks become one delivery")
    func batchesIntoOneDelivery() async throws {
        let receiver = HandoffReceiver()
        var deliveries: [HandoffReceiver.Delivery] = []
        receiver.onDelivery = { deliveries.append($0) }

        let files = Self.media(["a.mp4", "b.mp4", "c.mp4"])
        for file in files { receiver.receive(file) }

        try await Task.sleep(for: Self.settled)
        #expect(deliveries.count == 1)
        #expect(deliveries.first?.media.count == 3)
    }

    @Test("the request is read and kept out of the media")
    func readsTheRequest() async throws {
        let files = Self.media(["one.mp4", "two.mp4"])
        let handoff = Handoff(
            files: files, intent: .compress, preset: "Small", origin: "Lathe")
        let document = try Self.write(handoff)
        defer { try? FileManager.default.removeItem(at: document.deletingLastPathComponent()) }

        let receiver = HandoffReceiver()
        var delivered: HandoffReceiver.Delivery?
        receiver.onDelivery = { delivered = $0 }

        for url in handoff.openList(documentAt: document) { receiver.receive(url) }
        try await Task.sleep(for: Self.settled)

        let delivery = try #require(delivered)
        #expect(delivery.request?.intent == .compress)
        #expect(delivery.request?.preset == "Small")
        // The request document is not one of the files to work on.
        #expect(delivery.media.count == 2)
        #expect(!delivery.media.contains { Handoff.isHandoff($0) })
    }

    /// LaunchServices does not promise to deliver in the order they were
    /// passed, so the request's own list is the authority.
    @Test("the request's order wins over arrival order")
    func requestDecidesOrder() async throws {
        let files = Self.media(["first.mp4", "second.mp4", "third.mp4"])
        let handoff = Handoff(files: files)
        let document = try Self.write(handoff)
        defer { try? FileManager.default.removeItem(at: document.deletingLastPathComponent()) }

        let receiver = HandoffReceiver()
        var delivered: HandoffReceiver.Delivery?
        receiver.onDelivery = { delivered = $0 }

        // Backwards, with the request last.
        for url in files.reversed() { receiver.receive(url) }
        receiver.receive(document)
        try await Task.sleep(for: Self.settled)

        let delivery = try #require(delivered)
        #expect(delivery.media.map(\.lastPathComponent)
                == ["first.mp4", "second.mp4", "third.mp4"])
    }

    /// Losing a file is worse than an odd order, so anything that arrived but
    /// was not named still comes through.
    @Test("a file the request did not name is still delivered")
    func keepsUnnamedFiles() async throws {
        let named = Self.media(["named.mp4"])
        let extra = Self.media(["extra.mp4"])
        let handoff = Handoff(files: named)
        let document = try Self.write(handoff)
        defer { try? FileManager.default.removeItem(at: document.deletingLastPathComponent()) }

        let receiver = HandoffReceiver()
        var delivered: HandoffReceiver.Delivery?
        receiver.onDelivery = { delivered = $0 }

        receiver.receive(document)
        for url in named + extra { receiver.receive(url) }
        try await Task.sleep(for: Self.settled)

        let delivery = try #require(delivered)
        #expect(delivery.media.count == 2)
        #expect(delivery.media.map(\.lastPathComponent).contains("extra.mp4"))
    }

    /// Opening media directly — from the Finder, say — is not a hand-off and
    /// must still work.
    @Test("media with no request is still a delivery")
    func mediaWithoutRequest() async throws {
        let receiver = HandoffReceiver()
        var delivered: HandoffReceiver.Delivery?
        receiver.onDelivery = { delivered = $0 }

        for url in Self.media(["lonely.mp4"]) { receiver.receive(url) }
        try await Task.sleep(for: Self.settled)

        let delivery = try #require(delivered)
        #expect(delivery.request == nil)
        #expect(delivery.media.count == 1)
    }

    /// A bad request must not take the media down with it.
    @Test("a malformed request loses the options, not the files")
    func malformedRequestKeepsMedia() async throws {
        let files = Self.media(["still-here.mp4"])
        let bad = files[0].deletingLastPathComponent()
            .appendingPathComponent("broken.\(Handoff.fileExtension)")
        try Data("{\"not\":\"a handoff\"}".utf8).write(to: bad)

        let receiver = HandoffReceiver()
        var delivered: HandoffReceiver.Delivery?
        receiver.onDelivery = { delivered = $0 }

        receiver.receive(bad)
        for url in files { receiver.receive(url) }
        try await Task.sleep(for: Self.settled)

        let delivery = try #require(delivered)
        #expect(delivery.request == nil)
        #expect(delivery.media.map(\.lastPathComponent) == ["still-here.mp4"])
    }

    @Test("a request with no media delivers nothing")
    func requestAloneDeliversNothing() async throws {
        let handoff = Handoff(files: [URL(fileURLWithPath: "/tmp/absent.mp4")])
        let document = try Self.write(handoff)
        defer { try? FileManager.default.removeItem(at: document.deletingLastPathComponent()) }

        let receiver = HandoffReceiver()
        var count = 0
        receiver.onDelivery = { _ in count += 1 }

        receiver.receive(document)
        try await Task.sleep(for: Self.settled)
        #expect(count == 0)
    }
}
