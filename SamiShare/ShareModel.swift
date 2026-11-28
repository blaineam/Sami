import Foundation
import Observation
import UniformTypeIdentifiers

/// Copies what was shared into the inbox, one item at a time.
@MainActor
@Observable
final class ShareModel {
    enum State: Equatable {
        case receiving(done: Int, total: Int)
        case ready(count: Int, missed: Int)
        case failed(String)
    }

    private(set) var state: State = .receiving(done: 0, total: 0)
    var couldNotOpen = false
    private var batch: URL?

    func stage(_ providers: [NSItemProvider], into inbox: ShareInbox?) async {
        guard let inbox, let directory = try? inbox.makeBatchDirectory() else {
            state = .failed(String(localized: "Sami couldn't make room for these files."))
            return
        }
        batch = directory

        var names: [String] = []
        var firstError: String?
        for (index, provider) in providers.enumerated() {
            if Task.isCancelled { return }
            state = .receiving(done: index, total: providers.count)
            do {
                names.append(try await SharedItem.copy(from: provider, into: directory))
            } catch {
                if firstError == nil { firstError = error.localizedDescription }
            }
        }
        if Task.isCancelled { return }

        guard !names.isEmpty else {
            discard()
            state = .failed(firstError ?? String(localized: "There's no photo, video, audio or PDF here."))
            return
        }
        do {
            try inbox.finish(directory, files: names)
            state = .ready(count: names.count, missed: providers.count - names.count)
        } catch {
            discard()
            state = .failed(error.localizedDescription)
        }
    }

    /// Removes a batch that was never finished.
    func discard() {
        if let batch { try? FileManager.default.removeItem(at: batch) }
        batch = nil
    }
}
