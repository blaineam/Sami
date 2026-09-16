import SwiftUI

/// The switch that replaces a quality slider with a per-file choice: the
/// smallest result that cannot be told apart from the original.
struct VisuallyLosslessToggle: View {
    enum Kind {
        case images
        case video
    }

    @Binding var isOn: Bool
    let kind: Kind

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Visually Lossless", isOn: $isOn)
            // Literals rather than a computed key, so the compiler extracts
            // them for translation.
            Group {
                switch kind {
                case .images:
                    Text("Sami tries several qualities on each picture and keeps the smallest one that looks the same as the original. Still lossy, but the difference is not visible. Replaces the quality slider.")
                case .video:
                    Text("Sami tries several bitrates on short clips of each video and keeps the smallest one that looks the same as the original. Takes longer. Replaces the quality setting.")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
