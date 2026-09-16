import Foundation
import Testing
@testable import Sami

/// What the main screen's Convert & Combine card, a drop and an Open With all
/// hand the quick-task panel.
@MainActor
@Suite("Quick task hand-off", .serialized)
struct QuickTaskHandoffTests {

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("handoff-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("files are copied, and what Sami cannot read is left out")
    func copiesMediaOnly() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let song = root.appendingPathComponent("song.wav")
        let notes = root.appendingPathComponent("notes.txt")
        try Data([1, 2, 3]).write(to: song)
        try Data("hello".utf8).write(to: notes)

        let state = AppState()
        #expect(state.beginQuickTask(copying: [song, notes], named: "Quick Task"))
        #expect(state.showingQuickTask)
        #expect(state.temporaryFiles.map(\.lastPathComponent) == ["song.wav"])
        #expect(state.temporaryFiles.first != song, "the original was handed over, not a copy")
        #expect(!state.quickTaskPrefersCombine)
    }

    @Test("a folder of images opens on Combine, in reading order")
    func folderPrefersCombine() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let pages = root.appendingPathComponent("Pages", isDirectory: true)
        try FileManager.default.createDirectory(at: pages, withIntermediateDirectories: true)
        for name in ["page10.png", "page2.png", "page1.png"] {
            try Data([0x89, 0x50, 0x4E, 0x47]).write(to: pages.appendingPathComponent(name))
        }

        let state = AppState()
        #expect(state.beginQuickTask(copying: [pages], named: "Quick Task"))
        #expect(state.quickTaskPrefersCombine)
        #expect(state.temporaryFiles.map(\.lastPathComponent) == [
            "Pages 00000 page1.png", "Pages 00001 page2.png", "Pages 00002 page10.png",
        ])
    }

    @Test("nothing usable opens nothing")
    func nothingUsable() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let notes = root.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: notes)

        let state = AppState()
        #expect(!state.beginQuickTask(copying: [notes], named: "Quick Task"))
        #expect(!state.showingQuickTask)
    }
}

@Suite("Tool card layout")
struct ToolCardLayoutTests {
    @Test("four cards are one row when they fit, and two by two when they do not")
    func columns() {
        #expect(ToolCardsView.columnCount(for: 1200, tools: 4) == 4)
        #expect(ToolCardsView.columnCount(for: 836, tools: 4) == 4)
        #expect(ToolCardsView.columnCount(for: 835, tools: 4) == 2)
        #expect(ToolCardsView.columnCount(for: 700, tools: 4) == 2)
        #expect(ToolCardsView.columnCount(for: 360, tools: 4) == 2)
    }
}
