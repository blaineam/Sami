//
//  TagInstallTests.swift
//  SamiTests
//
//  Putting a rewritten file where the original was, when the two are on
//  different volumes and Foundation's replace refuses.
//

import Foundation
import Testing

@testable import Sami

@Suite("Tag install across volumes")
struct TagInstallTests {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("install-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("The rewrite replaces the original in place and leaves no hidden copy")
    func copyAndRename() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appendingPathComponent("Film.mp4")
        try Data("old bytes".utf8).write(to: original)
        let working = try directory().appendingPathComponent("Film.mp4")
        try Data("new bytes, tagged".utf8).write(to: working)

        try LatheMetadata.installBesideAndRename(working, over: original)

        #expect(try Data(contentsOf: original) == Data("new bytes, tagged".utf8))
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names == ["Film.mp4"], "no hidden sibling left behind: \(names)")
    }

    @Test("A rewrite that cannot be copied in leaves the original as it was")
    func failureLeavesOriginal() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appendingPathComponent("Film.mp4")
        try Data("old bytes".utf8).write(to: original)
        let missing = folder.appendingPathComponent("absent.mp4")

        #expect(throws: (any Error).self) {
            try LatheMetadata.installBesideAndRename(missing, over: original)
        }
        #expect(try Data(contentsOf: original) == Data("old bytes".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["Film.mp4"])
    }
}
