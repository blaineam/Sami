import Foundation
import UniformTypeIdentifiers

/// One attachment from the share sheet, as a file.
nonisolated enum SharedItem {

    /// Which of the forms an item is offered in to take.
    ///
    /// A RAW comes first: an app that offers one beside a JPEG rendering of it
    /// means the RAW to be what gets compressed. Then movies, so that a Live
    /// Photo's still is not passed over for a video by order alone — an item
    /// offered as both a still and a movie is a Live Photo, and gives its still.
    static func preferredType(among identifiers: [String]) -> String? {
        let types = identifiers.compactMap { identifier in
            UTType(identifier).map { (identifier, $0) }
        }
        func first(_ parent: UTType) -> String? {
            types.first { $0.1.conforms(to: parent) }?.0
        }
        if let raw = first(.rawImage) { return raw }
        let isLivePhoto = types.contains { $0.0 == "com.apple.live-photo" }
        if !isLivePhoto, let movie = first(.movie) { return movie }
        return first(.image) ?? first(.movie) ?? first(.audiovisualContent)
            ?? first(.audio) ?? first(.pdf)
            // A file the system has no media type for, such as an MKV or a
            // RAW from a camera it doesn't know.
            ?? types.first { $0.1.conforms(to: .data) && !$0.1.conforms(to: .url) }?.0
    }

    /// The name to keep: the lent file's own, unless it has no extension to
    /// say what it is, which the chosen type then supplies.
    static func filename(lent: String, suggested: String?, typeIdentifier: String) -> String {
        if !(lent as NSString).pathExtension.isEmpty { return lent }
        let base = suggested.flatMap { $0.isEmpty ? nil : $0 } ?? lent
        if !(base as NSString).pathExtension.isEmpty { return base }
        guard let ext = UTType(typeIdentifier)?.preferredFilenameExtension else { return base }
        return "\(base).\(ext)"
    }

    enum Failure: LocalizedError {
        case unreadable

        var errorDescription: String? {
            String(localized: "An item couldn't be read.")
        }
    }

    static func copy(from provider: NSItemProvider, into directory: URL) async throws -> String {
        let suggested = provider.suggestedName
        if let type = preferredType(among: provider.registeredTypeIdentifiers) {
            return try await withCheckedThrowingContinuation { continuation in
                // As a file, never as `Data`: a video would not fit in memory.
                _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                    // The file is lent only until this returns.
                    continuation.resume(with: Result {
                        guard let url else { throw error ?? Failure.unreadable }
                        return try ShareInbox.add(
                            url,
                            named: filename(lent: url.lastPathComponent, suggested: suggested,
                                            typeIdentifier: type),
                            to: directory)
                    })
                }
            }
        }
        // Offered only as a link to a file.
        return try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, error in
                continuation.resume(with: Result {
                    guard let url, url.isFileURL else { throw error ?? Failure.unreadable }
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return try ShareInbox.add(url, named: url.lastPathComponent, to: directory)
                })
            }
        }
    }
}
