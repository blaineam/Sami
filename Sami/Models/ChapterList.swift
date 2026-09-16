import Foundation
import Lathe
import LatheCore

/// One chapter as the editor holds it: a start and a name.
///
/// Not Lathe's ``Chapter``, which also stores a duration. A person editing a
/// list thinks in starts — "the second act begins at 41:10" — and a duration
/// typed by hand is one more number to get wrong. Durations are derived when
/// the list is written: each chapter runs until the next one starts, and the
/// last runs to the end of the file. See ``ChapterList/chapters(from:duration:)``.
nonisolated struct ChapterDraft: Identifiable, Equatable, Sendable {
    var id = UUID()
    var start: Double
    var title: String
    /// Carried through untouched when the file already had it. The editor has
    /// no control for it, and dropping it on every save would be a loss the
    /// person never asked for.
    var artwork: Data?

    init(id: UUID = UUID(), start: Double, title: String, artwork: Data? = nil) {
        self.id = id
        self.start = start
        self.title = title
        self.artwork = artwork
    }

    init(_ chapter: Chapter) {
        self.init(start: chapter.startSeconds, title: chapter.title, artwork: chapter.artwork)
    }

    /// Equal in what gets written, ignoring identity.
    func sameContent(as other: ChapterDraft) -> Bool {
        start == other.start && title == other.title && artwork == other.artwork
    }
}

/// The rules and helpers behind the chapter editor, with no view and no file.
nonisolated enum ChapterList {

    // MARK: - Validation

    /// Something that would make the list wrong in a player.
    enum Issue: Equatable, Sendable {
        case negativeStart(index: Int)
        case beyondEnd(index: Int, duration: Double)
        case notIncreasing(index: Int)
        case untitled(index: Int)

        var index: Int {
            switch self {
            case .negativeStart(let index), .notIncreasing(let index), .untitled(let index):
                return index
            case .beyondEnd(let index, _):
                return index
            }
        }

        /// Numbered from one, because that is how a person counts chapters.
        var message: String {
            switch self {
            case .negativeStart(let index):
                return "Chapter \(index + 1) starts before the beginning of the file."
            case let .beyondEnd(index, duration):
                return "Chapter \(index + 1) starts after the file ends "
                    + "(\(ChapterList.format(duration)))."
            case .notIncreasing(let index):
                return "Chapter \(index + 1) doesn't start after chapter \(index). "
                    + "Each chapter must start later than the one before — "
                    + "use Sort by Time if they are just out of order."
            case .untitled(let index):
                return "Chapter \(index + 1) has no title."
            }
        }
    }

    /// Everything wrong with a list, in order.
    ///
    /// - Parameter duration: the file's length, when known. A start at or past
    ///   the end is a chapter nobody can reach.
    static func issues(in drafts: [ChapterDraft], duration: Double?) -> [Issue] {
        var found: [Issue] = []
        for (index, draft) in drafts.enumerated() {
            if !draft.start.isFinite || draft.start < 0 {
                found.append(.negativeStart(index: index))
            } else if let duration, draft.start >= duration {
                found.append(.beyondEnd(index: index, duration: duration))
            }
            // Strictly increasing: two chapters at the same moment is one
            // chapter a player can never show.
            if index > 0, draft.start <= drafts[index - 1].start {
                found.append(.notIncreasing(index: index))
            }
            if draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                found.append(.untitled(index: index))
            }
        }
        return found
    }

    // MARK: - Drafts → chapters

    /// The list as Lathe chapters, each lasting until the next begins.
    ///
    /// The last one runs to `duration`. With no duration it is given a
    /// nominal second, and Lathe's normalisation trims it to the file when
    /// the file is written.
    static func chapters(from drafts: [ChapterDraft], duration: Double?) -> [Chapter] {
        drafts.enumerated().map { index, draft in
            let end: Double
            if index + 1 < drafts.count {
                end = drafts[index + 1].start
            } else if let duration {
                end = duration
            } else {
                end = draft.start + 1
            }
            return Chapter(
                startSeconds: draft.start,
                durationSeconds: max(0, end - draft.start),
                title: draft.title.trimmingCharacters(in: .whitespacesAndNewlines),
                artwork: draft.artwork)
        }
    }

    // MARK: - Editing

    /// Moves chapter *titles* between the existing times.
    ///
    /// Moving a whole row would carry its time with it, and the list would
    /// then be out of order — which is never what dragging a row means. What
    /// it means is "this name belongs in that slot", usually because a pasted
    /// list came in a different order from the timings. So the times stay
    /// where they are and the names (with their artwork) move.
    static func moveTitles(
        in drafts: [ChapterDraft], fromOffsets source: IndexSet, toOffset destination: Int
    ) -> [ChapterDraft] {
        // By hand rather than SwiftUI's `move(fromOffsets:toOffset:)`, so this
        // stays free of the UI framework and means the same thing it does
        // there: `destination` is an offset in the list *before* the move.
        let all = drafts.map { ($0.id, $0.title, $0.artwork) }
        let moving = source.filter { $0 < all.count }.map { all[$0] }
        var names = all.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let insertAt = min(destination - source.filter { $0 < destination }.count, names.count)
        names.insert(contentsOf: moving, at: max(0, insertAt))
        return zip(drafts, names).map { slot, name in
            ChapterDraft(id: name.0, start: slot.start, title: name.1, artwork: name.2)
        }
    }

    /// The list in time order.
    static func sorted(_ drafts: [ChapterDraft]) -> [ChapterDraft] {
        drafts.enumerated()
            .sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }
            .map(\.element)
    }

    /// A start for a newly added chapter: a minute after the last one, kept
    /// inside the file.
    static func nextStart(after drafts: [ChapterDraft], duration: Double?) -> Double {
        guard let last = drafts.map(\.start).max() else { return 0 }
        var next = last + 60
        if let duration, next >= duration {
            // Halfway between the last chapter and the end, so the new one is
            // still valid rather than past the end.
            next = last + (duration - last) / 2
        }
        return next.rounded(.down) > last ? next.rounded(.down) : next
    }

    /// A chapter every `minutes`, from the start to the end of the file.
    ///
    /// Named "Chapter 1", "Chapter 2"… because a player shows a chapter with
    /// no title as a blank row.
    static func everyInterval(minutes: Double, duration: Double) -> [ChapterDraft] {
        guard minutes > 0, duration > 0 else { return [] }
        let step = minutes * 60
        var drafts: [ChapterDraft] = []
        var start = 0.0
        // Capped: a one-minute interval over a day-long recording is a list
        // nobody would scroll, and an interval rounding to zero would never end.
        while start < duration, drafts.count < 1000 {
            drafts.append(ChapterDraft(start: start, title: "Chapter \(drafts.count + 1)"))
            start += step
        }
        return drafts
    }

    // MARK: - Text

    /// A line of a pasted list that could not be read.
    struct ParseError: Equatable, Sendable {
        var line: Int
        var text: String

        var message: String { "Line \(line) isn't a time and a title: \(text)" }
    }

    /// Chapters from a pasted list — one `00:00:00 Title` per line.
    ///
    /// The shape people copy out of video descriptions and podcast notes, so
    /// it accepts that shape's variations: `M:SS` as well as `H:MM:SS`,
    /// fractional seconds, the time in brackets, and a dash or colon between
    /// the time and the title. Blank lines are skipped. Anything else is
    /// reported by line number rather than silently dropped, and the lines
    /// that did parse are still returned.
    static func parse(_ text: String) -> (drafts: [ChapterDraft], errors: [ParseError]) {
        var drafts: [ChapterDraft] = []
        var errors: [ParseError] = []

        for (offset, raw) in text.components(separatedBy: .newlines).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            var rest = Substring(line)
            var bracketed = false
            if rest.first == "[" || rest.first == "(" {
                bracketed = true
                rest = rest.dropFirst()
            }
            var timeText = rest.prefix { $0.isNumber || $0 == ":" || $0 == "." }
            // "03:00: Title" — the colon after the time is punctuation, not
            // part of it. Left in, it reads as an empty seconds field.
            while let last = timeText.last, last == ":" || last == "." {
                timeText = timeText.dropLast()
            }
            rest = rest.dropFirst(timeText.count)
            if bracketed, rest.first == "]" || rest.first == ")" { rest = rest.dropFirst() }

            let title = rest
                .drop { $0.isWhitespace || $0 == "-" || $0 == "–" || $0 == "—" || $0 == ":" || $0 == "." || $0 == "|" }
                .trimmingCharacters(in: .whitespaces)

            guard timeText.contains(":"), let start = parseTime(String(timeText)), !title.isEmpty
            else {
                errors.append(ParseError(line: offset + 1, text: line))
                continue
            }
            drafts.append(ChapterDraft(start: start, title: title))
        }
        return (drafts, errors)
    }

    /// The list as text in the same shape ``parse(_:)`` reads, so editing a
    /// file's chapters as text starts from what the file already says.
    static func text(for drafts: [ChapterDraft]) -> String {
        drafts.map { "\(format($0.start)) \($0.title)" }.joined(separator: "\n")
    }

    /// Seconds from `H:MM:SS`, `M:SS`, or a bare number of seconds, each
    /// optionally with a fractional part.
    static func parseTime(_ text: String) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespaces)
            .split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }

        var total = 0.0
        for (index, part) in parts.enumerated() {
            guard !part.isEmpty, let value = Double(part), value >= 0, value.isFinite
            else { return nil }
            let isLast = index == parts.count - 1
            // Only the seconds may be fractional, and only the leading field
            // may exceed 59 — "90:00" is ninety minutes, "1:90" is a typo.
            if !isLast, value != value.rounded(.down) { return nil }
            if index > 0, value >= 60 { return nil }
            total = total * 60 + value
        }
        return total
    }

    /// `H:MM:SS`, with milliseconds only when there are some.
    static func format(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "--:--:--" }
        let clamped = max(0, seconds)
        let millis = Int((clamped * 1000).rounded())
        let hours = millis / 3_600_000
        let minutes = (millis / 60_000) % 60
        let secs = (millis / 1000) % 60
        let fraction = millis % 1000
        let base = String(format: "%02d:%02d:%02d", hours, minutes, secs)
        return fraction == 0 ? base : base + String(format: ".%03d", fraction)
    }
}
