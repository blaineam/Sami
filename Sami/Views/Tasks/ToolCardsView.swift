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
        /// A Miller Suite power tool: the card carries the lock chip until the person is entitled.
        var feature: SamiFeature? = nil
        let action: () -> Void
    }

    let tools: [Tool]

    @State private var width: CGFloat = 0
    @ObservedObject private var suite = SamiSuite.shared

    /// Below this, a row of four is too tight to read.
    static let minimumCardWidth: CGFloat = 200
    static let spacing: CGFloat = 12

    /// All in one row when they fit, otherwise two to a row.
    ///
    /// Never an adaptive grid: with four cards it settles on three columns at
    /// in-between widths and leaves one card alone on a second row, with a
    /// row's worth of empty space beside it.
    static func columnCount(for width: CGFloat, tools: Int) -> Int {
        guard tools > 2 else { return max(tools, 1) }
        let all = CGFloat(tools) * minimumCardWidth + CGFloat(tools - 1) * spacing
        return width >= all ? tools : 2
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: Self.spacing),
              count: Self.columnCount(for: width, tools: tools.count))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Drawn on the ocean, which is dark in either appearance; the
            // secondary colour of Light mode was dark grey on navy.
            Text("Tools")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.7))

            LazyVGrid(columns: columns, spacing: Self.spacing) {
                ForEach(tools) { tool in
                    Button(action: tool.action) {
                        card(tool)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(tool.detail)
                    .accessibilityIdentifier("tool.\(tool.id)")
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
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
                // Under the text: beside the title, a narrow card broke the chip's words letter by letter.
                if tool.feature != nil, !suite.isPro { SamiLockChip().padding(.top, 3) }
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
