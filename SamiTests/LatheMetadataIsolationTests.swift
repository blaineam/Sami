import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import LatheMeta
@testable import Sami

/// File work must not run on the main thread, even when the main thread asks.
///
/// This exists because the obvious annotation does not do it. With
/// approachable concurrency on, a `nonisolated async` function runs on its
/// caller's actor — so `LatheMetadata`, called from views and main-actor
/// models, did all of its file reading and writing on the main thread while
/// its documentation said otherwise. A network share made that a frozen app.
///
/// Every file operation goes through `withAccess`, which reports the thread
/// it started on. These tests call from the main actor, the way the
/// interface does, and require the answer to be "not the main thread".
@MainActor
@Suite("File work stays off the main thread", .serialized)
struct LatheMetadataIsolationTests {

    /// Records what `withAccess` saw. A reference type so the observer
    /// closure, which is called off the main thread, can write to it.
    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Bool] = []
        func add(_ onMain: Bool) { lock.lock(); values.append(onMain); lock.unlock() }
        var all: [Bool] { lock.lock(); defer { lock.unlock() }; return values }
    }

    private func sampleImage() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("iso-\(UUID().uuidString).jpg")
        let context = try #require(CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    private func observing(_ work: () async throws -> Void) async rethrows -> [Bool] {
        let seen = Seen()
        LatheMetadata.accessObserver = { seen.add($0) }
        defer { LatheMetadata.accessObserver = nil }
        try await work()
        return seen.all
    }

    @Test("detecting the tag store does not run on the main thread")
    func storeDetectionIsOffMain() async throws {
        let url = try sampleImage()
        defer { try? FileManager.default.removeItem(at: url) }

        let seen = await observing { _ = await LatheMetadata.store(of: url) }

        #expect(!seen.isEmpty, "withAccess was never reached, so this proves nothing")
        #expect(seen.allSatisfy { !$0 }, "store detection ran on the main thread")
    }

    @Test("reading tags does not run on the main thread")
    func readingIsOffMain() async throws {
        let url = try sampleImage()
        defer { try? FileManager.default.removeItem(at: url) }

        let seen = try await observing { _ = try await LatheMetadata.read(url) }

        #expect(!seen.isEmpty)
        #expect(seen.allSatisfy { !$0 }, "reading tags ran on the main thread")
    }

    @Test("writing tags does not run on the main thread")
    func writingIsOffMain() async throws {
        let url = try sampleImage()
        defer { try? FileManager.default.removeItem(at: url) }
        var metadata = MediaMetadata()
        metadata.title = "Off the main thread"

        let seen = try await observing { try await LatheMetadata.write(metadata, to: url) }

        #expect(!seen.isEmpty)
        #expect(seen.allSatisfy { !$0 }, "writing tags ran on the main thread")
    }
}
