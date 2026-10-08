import SwiftUI

/// A file's chapter markers, in the inspector.
///
/// Edited here and written by the same Write Tags command as everything else
/// in this window — there is no separate save, and nothing touches the file
/// until then. Files that cannot hold chapters get the section anyway, with the
/// reason, so its absence is never the thing someone has to puzzle out.
struct ChapterSection: View {
    @Bindable var item: TagItem
    @State private var intervalMinutes = 5
    @State private var showingPaste = false
    @State private var confirmingFill = false

    var body: some View {
        Section {
            if let reason = item.chapterSupport?.reason {
                Label {
                    Text(reason)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "info.circle").foregroundStyle(.secondary)
                }
            } else if item.chapterSupport != nil {
                editor
            }
        } header: {
            HStack {
                Text("Chapters")
                if !item.chapters.isEmpty {
                    Text("\(item.chapters.count)")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var editor: some View {
        let issues = item.chapterIssues
        let flagged = Set(issues.map(\.index))

        if item.chapters.isEmpty {
            Text("No chapters yet.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        ForEach(Array(item.chapters.enumerated()), id: \.element.id) { index, chapter in
            ChapterRow(
                item: item, chapter: chapter, index: index,
                isFlagged: flagged.contains(index))
        }
        .onMove { item.moveChapterTitles(fromOffsets: $0, toOffset: $1) }
        .onDelete { item.removeChapters(at: $0) }

        ForEach(Array(issues.enumerated()), id: \.offset) { _, issue in
            Label {
                Text(issue.message)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }

        HStack {
            Button {
                item.addChapter()
            } label: {
                Label("Add Chapter", systemImage: "plus")
            }
            Spacer(minLength: 0)
            Button("Sort by Time") { item.sortChapters() }
                .disabled(item.chapters == ChapterList.sorted(item.chapters))
            Menu {
                Button("Paste a List…") { showingPaste = true }
                Button("Remove All", role: .destructive) { item.removeAllChapters() }
                    .disabled(item.chapters.isEmpty)
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .buttonStyle(.borderless)
        // On this row, not on the Section: a Section hands its modifiers to
        // every row in it, so each row tried to present the same sheet and
        // on iPhone the whole tag editor closed instead.
        .sheet(isPresented: $showingPaste) {
            ChapterPasteSheet(item: item)
        }

        HStack {
            Stepper("Every \(intervalMinutes) min", value: $intervalMinutes, in: 1...120)
            Button("Fill") {
                if item.chapters.isEmpty {
                    item.fillChapters(everyMinutes: Double(intervalMinutes))
                } else {
                    confirmingFill = true
                }
            }
            .disabled(item.duration == nil)
        }
        .confirmationDialog(
            "Replace \(item.chapters.count) chapter\(item.chapters.count == 1 ? "" : "s")?",
            isPresented: $confirmingFill
        ) {
            Button("Replace with a chapter every \(intervalMinutes) min") {
                item.fillChapters(everyMinutes: Double(intervalMinutes))
            }
        } message: {
            Text("The current list is replaced. Nothing is written until you write the tags.")
        }

        VStack(alignment: .leading, spacing: 2) {
            if let duration = item.duration {
                Text("Length \(ChapterList.format(duration)). Each chapter runs until the next begins.")
            }
            Text("Drag a row to move its title to another time.")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
}

/// One chapter: when it starts and what it is called.
private struct ChapterRow: View {
    @Bindable var item: TagItem
    let chapter: ChapterDraft
    let index: Int
    let isFlagged: Bool

    @State private var timeText = ""
    @State private var timeIsInvalid = false
    @FocusState private var timeFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text("\(index + 1)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 18, alignment: .trailing)

            TextField("0:00:00", text: $timeText)
                .labelsHidden()
                .font(.callout.monospacedDigit())
                .frame(width: 96)
                .focused($timeFocused)
                .onSubmit(commitTime)
                .foregroundStyle(timeIsInvalid || isFlagged ? .red : .primary)
                #if os(iOS)
                .keyboardType(.numbersAndPunctuation)
                #endif

            TextField("Title", text: title)
                .labelsHidden()

            Button {
                item.removeChapter(chapter.id)
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .help("Remove this chapter")
        }
        .onAppear { timeText = ChapterList.format(chapter.start) }
        .onChange(of: chapter.start) { _, start in
            timeText = ChapterList.format(start)
            timeIsInvalid = false
        }
        .onChange(of: timeFocused) { _, focused in
            if !focused { commitTime() }
        }
        .contextMenu {
            Button("Move Title Up") {
                item.moveChapterTitles(fromOffsets: [index], toOffset: index - 1)
            }
            .disabled(index == 0)
            Button("Move Title Down") {
                item.moveChapterTitles(fromOffsets: [index], toOffset: index + 2)
            }
            .disabled(index >= item.chapters.count - 1)
            Divider()
            Button("Remove", role: .destructive) { item.removeChapter(chapter.id) }
        }
    }

    private var title: Binding<String> {
        Binding(
            get: { item.chapters.first { $0.id == chapter.id }?.title ?? "" },
            set: { newValue in
                guard let position = item.chapters.firstIndex(where: { $0.id == chapter.id })
                else { return }
                item.chapters[position].title = newValue
            })
    }

    /// Typed times take effect when the field is left or submitted, not on
    /// every keystroke — "1:" on the way to "1:30" is not a time, and
    /// rejecting it mid-word would fight the typing.
    private func commitTime() {
        if timeText.trimmingCharacters(in: .whitespaces) == ChapterList.format(chapter.start) {
            timeIsInvalid = false
            return
        }
        timeIsInvalid = !item.setChapterStart(chapter.id, from: timeText)
    }
}

/// Chapters from pasted text, one `00:00:00 Title` per line.
private struct ChapterPasteSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var item: TagItem
    @State private var text = ""
    @State private var errors: [ChapterList.ParseError] = []

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("One chapter per line: a time, then its title — `00:00:00 Intro`. "
                     + "`M:SS`, `[00:00]` and `00:00 - Title` work too. "
                     + "Importing replaces the current list.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                TextEditor(text: $text)
                    .font(.callout.monospaced())
                    .accessibilityIdentifier("chapters.paste.text")
                    .frame(minHeight: 180)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))

                let preview = ChapterList.parse(text)
                Text("Reads as \(preview.drafts.count) chapter\(preview.drafts.count == 1 ? "" : "s")"
                     + (preview.errors.isEmpty ? "." : ", with \(preview.errors.count) line\(preview.errors.count == 1 ? "" : "s") it can't read."))
                    .font(.caption)
                    .foregroundStyle(preview.errors.isEmpty ? Color.secondary : Color.orange)
                    .accessibilityIdentifier("chapters.paste.count")

                if !errors.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Imported, skipping:")
                            ForEach(Array(errors.enumerated()), id: \.offset) { _, error in
                                Text(error.message).textSelection(.enabled)
                            }
                        }
                        .font(.caption.monospaced())
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 90)
                }
            }
            .padding()
            .navigationTitle("Paste Chapters")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(errors.isEmpty ? String(localized: "Cancel") : String(localized: "Done")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import") {
                        let skipped = item.importChapters(from: text)
                        if skipped.isEmpty { dismiss() } else { errors = skipped }
                    }
                    .disabled(ChapterList.parse(text).drafts.isEmpty)
                }
            }
            .onAppear { text = ChapterList.text(for: item.chapters) }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 380)
        #endif
    }
}
