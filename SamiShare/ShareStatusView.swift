import SwiftUI

struct ShareStatusView: View {
    let model: ShareModel
    let open: () -> Void
    let close: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                switch model.state {
                case .receiving(let done, let total):
                    ProgressView()
                        .controlSize(.large)
                    if total > 1 {
                        Text("Getting item \(done + 1) of \(total)…")
                    } else {
                        Text("Getting your file…")
                    }

                case .ready(let count, let missed):
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 56))
                        .foregroundStyle(.green)
                    Text("Items ready: \(count)")
                        .font(.title3.bold())
                    if missed > 0 {
                        Text("Items that couldn't be read: \(missed)")
                            .foregroundStyle(.orange)
                    }
                    Text(model.couldNotOpen
                         ? "Open Sami to choose how to optimize them and where to save them."
                         : "Choose how to optimize them, and where to save them, in Sami.")
                        .foregroundStyle(.secondary)
                    if model.couldNotOpen {
                        Button("Done", action: close)
                            .buttonStyle(.borderedProminent)
                    } else {
                        Button("Open Sami", action: open)
                            .buttonStyle(.borderedProminent)
                    }

                case .failed(let message):
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 56))
                        .foregroundStyle(.orange)
                    Text(message)
                    Button("Close", action: close)
                        .buttonStyle(.bordered)
                }
            }
            .multilineTextAlignment(.center)
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(Text(verbatim: "Sami"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: close)
                }
            }
        }
    }
}
