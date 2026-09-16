import SwiftUI

/// The things Sami does that are not a saved task, as cards on the main
/// screen.
///
/// They used to live in the toolbar's overflow menu, which is where an app
/// puts what it does not expect anyone to look for. Tagging a season, making a
/// Live Photo or capturing a Flash movie are reasons to open Sami at all, so
/// they sit beside the tasks rather than behind an ellipsis.
struct ToolCardsView: View {

    struct Tool: Identifiable {
        let id: String
        let title: String
        let detail: String
        let symbol: String
        let tint: Color
        let action: () -> Void
    }

    let tools: [Tool]

    private let columns = [GridItem(.adaptive(minimum: 220), spacing: 12)]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Tools")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(tools) { tool in
                    Button(action: tool.action) {
                        card(tool)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(tool.detail)
                }
            }
        }
    }

    private func card(_ tool: Tool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: tool.symbol)
                .font(.title2)
                .foregroundStyle(tool.tint)
                .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 3) {
                Text(tool.title)
                    .font(.headline)
                Text(tool.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        // Same height across a row, whichever description is longest.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(RoundedRectangle(cornerRadius: 12))
    }
}
