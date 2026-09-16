import Foundation
import Lathe

/// Collects the files another application opened in Sami and the request that
/// came with them.
///
/// ## Why this batches
///
/// `onOpenURL` is called once per URL. A hand-off is several files and a
/// request document arriving in the same delivery but as separate callbacks,
/// and acting on the first one would start a quick task for one file and then
/// replace it four times. So the URLs are gathered for a moment and applied
/// once.
///
/// The delay is short enough not to be felt and long enough to cover a
/// delivery: LaunchServices makes these calls back to back.
///
/// ## Why the request is a file
///
/// Sami is sandboxed. It cannot read a folder the sender chose, cannot see the
/// sender's preferences, and shares no container with a locally built tool.
/// What it *can* read is a file the system handed it — which is exactly what
/// an opened document is. So the sender's options travel as a document opened
/// alongside the media, and are readable for the same reason the media is.
@MainActor
@Observable
final class HandoffReceiver {

    /// What arrived, once a delivery has settled.
    struct Delivery {
        var media: [URL]
        var request: Handoff?
    }

    private var pending: [URL] = []
    private var settle: Task<Void, Never>?

    /// How long to wait for the rest of a delivery.
    private static let settleDelay = Duration.milliseconds(250)

    var onDelivery: ((Delivery) -> Void)?

    /// One URL from `onOpenURL`.
    func receive(_ url: URL) {
        pending.append(url)
        settle?.cancel()
        settle = Task { [weak self] in
            try? await Task.sleep(for: Self.settleDelay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    private func flush() {
        let urls = pending
        pending = []
        guard !urls.isEmpty else { return }

        var request: Handoff?
        var media: [URL] = []

        for url in urls {
            guard Handoff.isHandoff(url) else {
                media.append(url)
                continue
            }
            // A malformed or unrecognised request is not a reason to drop the
            // media that came with it. The files are still worth having; only
            // the sender's preferences are lost.
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url) {
                request = try? Handoff.decode(data)
            }
        }

        // A request names its files, and those names are the authority on
        // order — LaunchServices does not promise to deliver them in the order
        // they were passed. Anything that arrived but was not named still
        // counts, because losing a file is worse than an odd order.
        if let request {
            let named = request.files.map(\.standardizedFileURL)
            let arrived = Set(media.map(\.standardizedFileURL))
            let ordered = named.filter { arrived.contains($0) }
            let extras = media.filter { !named.contains($0.standardizedFileURL) }
            media = ordered + extras
        }

        guard !media.isEmpty else { return }
        onDelivery?(Delivery(media: media, request: request))
    }
}
