import Foundation
import Observation
import Photos

/// The state behind the Live Photos screen.
///
/// Three jobs, each in both directions the service supports:
///
/// * **Out of the library** — Live Photos picked in the photo picker become
///   their still, their video, both, or an animated image.
/// * **Into the library** — a still and a video, or an animated image, become
///   a Live Photo. Saved only once the system agrees the pair is one; see
///   ``LivePhotoService/saveVerified(_:)``.
/// * **Files to animation** — a Live Photo's video already on disk becomes an
///   animated image.
///
/// Every result is a message in words, success or failure, per item. A batch
/// where one of five failed says which one and why, rather than "4 done".
///
/// # Where files go
///
/// Everything is staged in the app's own temporary directory, never beside
/// a picked file: a sandboxed app that was handed one file may not create
/// its neighbours. Outputs stay there until the screen is closed, so they can
/// be shared or exported, and are removed by ``discard()``.
@MainActor
@Observable
final class LivePhotoStudio {

    // MARK: - Choices

    /// What to take out of a Live Photo, as the picker shows it.
    enum Output: String, CaseIterable, Identifiable {
        case still, video, both, animated

        var id: String { rawValue }

        var label: String {
            switch self {
            case .still: return String(localized: "Photo")
            case .video: return String(localized: "Video")
            case .both: return String(localized: "Both")
            case .animated: return String(localized: "Animation")
            }
        }

        var summary: String {
            switch self {
            case .still:
                return String(localized: "The still, as it was taken — HEIC or JPEG, with its camera data.")
            case .video:
                return String(localized: "The moving part, as a .mov, sound included.")
            case .both:
                return String(localized: "The still and the video as a matching pair. They still carry the identifier that links them, so they can be imported as a Live Photo again.")
            case .animated:
                return String(localized: "The video as an animated image that plays anywhere, at its own frame rate.")
            }
        }
    }

    var output: Output = .still
    var animatedFormat: AnimatedImage.Format = .gif
    var longestEdge = Double(AnimatedImage.defaultLongestEdge)

    /// The halves chosen for a new Live Photo.
    private(set) var pendingStill: URL?
    private(set) var pendingVideo: URL?
    /// The animation chosen for a new Live Photo, and how many frames it has.
    private(set) var pendingAnimation: URL?
    private(set) var pendingFrameCount = 0
    var stillFrameIndex = 0

    // MARK: - Progress and results

    struct Message: Identifiable, Equatable {
        let id = UUID()
        let text: String
        let isFailure: Bool
    }

    private(set) var activity: String?
    var isWorking: Bool { activity != nil }
    private(set) var messages: [Message] = []
    /// Files ready to be shared or exported.
    private(set) var results: [URL] = []

    let staging: URL

    init(staging: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("sami-live-\(UUID().uuidString)", isDirectory: true)) {
        self.staging = staging
    }

    func clearResults() {
        results = []
        messages = []
    }

    /// Removes everything this screen wrote.
    func discard() {
        let directory = staging
        Task.detached { try? FileManager.default.removeItem(at: directory) }
        results = []
        messages = []
        pendingStill = nil
        pendingVideo = nil
        pendingAnimation = nil
    }

    func reportProblem(_ text: String) {
        report(text, failed: true)
    }

    private func report(_ text: String, failed: Bool = false) {
        messages.append(Message(text: text, isFailure: failed))
    }

    // MARK: - Out of the library

    var product: LivePhotoService.Product {
        switch output {
        case .still: return .still
        case .video: return .video
        case .both: return .both
        case .animated: return .animated(animatedFormat, longestEdge: Int(longestEdge))
        }
    }

    /// Exports the picked Live Photos.
    ///
    /// - Parameter identifiers: the picker's item identifiers, which are
    ///   library identifiers when the picker was given the shared library.
    ///   Nil entries — a picker item the library would not name — are
    ///   reported, not skipped.
    func export(identifiers: [String?]) async {
        guard !identifiers.isEmpty else { return }
        activity = String(localized: "Asking for access to your library")
        defer { activity = nil }

        // Reading a Live Photo's files needs full read access; the picker
        // alone grants only a copy of what was picked, and that copy is the
        // rendered photo without its video.
        let status = await PhotosService.requestAuthorization()
        guard status == .authorized || status == .limited else {
            report("Sami needs access to your photo library to read a Live Photo's "
                   + "video. Allow it in Settings › Privacy › Photos.", failed: true)
            return
        }

        let known = identifiers.compactMap { $0 }
        if known.count < identifiers.count {
            report("\(identifiers.count - known.count) picked item(s) couldn't be found "
                   + "in your library.", failed: true)
        }
        let assets = Self.fetch(known)

        for (offset, identifier) in known.enumerated() {
            activity = String(localized: "Exporting \(offset + 1) of \(known.count)")
            guard let asset = assets[identifier] else {
                report("A picked Live Photo is no longer in your library.", failed: true)
                continue
            }
            let name = Self.displayName(of: asset, fallback: String(localized: "Live Photo \(offset + 1)"))
            do {
                let directory = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
                let pair = try await LivePhotoService.exportComponents(of: asset, into: directory)
                let files = try await LivePhotoService.deliverables(
                    from: pair, product: product, into: directory)
                results.append(contentsOf: files)
                report("\(name): \(files.map(\.lastPathComponent).joined(separator: ", "))")
            } catch {
                report("\(name): \(error.localizedDescription)", failed: true)
            }
        }
    }

    private static func fetch(_ identifiers: [String]) -> [String: PHAsset] {
        var found: [String: PHAsset] = [:]
        PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
            .enumerateObjects { asset, _, _ in found[asset.localIdentifier] = asset }
        return found
    }

    private static func displayName(of asset: PHAsset, fallback: String) -> String {
        PHAssetResource.assetResources(for: asset)
            .first { $0.type == .photo }?.originalFilename ?? fallback
    }

    // MARK: - Into the library

    func chooseStill(_ url: URL) async {
        await stage(url) { self.pendingStill = $0 }
    }

    func chooseVideo(_ url: URL) async {
        await stage(url) { self.pendingVideo = $0 }
    }

    func chooseAnimation(_ url: URL) async {
        await stage(url) { staged in
            self.pendingAnimation = staged
            self.stillFrameIndex = 0
        }
        guard let pendingAnimation else { return }
        pendingFrameCount = await Self.frameCount(of: pendingAnimation)
        if pendingFrameCount < 2 {
            report("\(pendingAnimation.lastPathComponent) has only one frame — a Live Photo "
                   + "made from it would do nothing when pressed.", failed: true)
        }
    }

    var canMakeFromHalves: Bool { pendingStill != nil && pendingVideo != nil && !isWorking }
    var canMakeFromAnimation: Bool { pendingAnimation != nil && pendingFrameCount > 1 && !isWorking }

    func makeFromHalves() async {
        guard let still = pendingStill, let video = pendingVideo else { return }
        await make(named: still.deletingPathExtension().lastPathComponent) { directory in
            try await LivePhotoService.makePair(still: still, video: video, into: directory)
        }
    }

    func makeFromAnimation() async {
        guard let animation = pendingAnimation else { return }
        let index = stillFrameIndex
        await make(named: animation.lastPathComponent) { directory in
            try await LivePhotoService.makePair(
                fromAnimated: animation, into: directory, stillFrameIndex: index)
        }
    }

    private func make(
        named name: String,
        _ build: @escaping (URL) async throws -> LivePhotoService.Pair
    ) async {
        activity = String(localized: "Asking for access to your library")
        defer { activity = nil }

        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            report("Sami needs permission to add to your photo library. "
                   + "Allow it in Settings › Privacy › Photos.", failed: true)
            return
        }

        activity = String(localized: "Making a Live Photo from \(name)")
        let directory = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            let pair = try await build(directory)
            activity = String(localized: "Saving to your library")
            try await LivePhotoService.saveVerified(pair)
            report("\(name) is in your library as a Live Photo.")
        } catch {
            report("\(name): \(error.localizedDescription)", failed: true)
        }
        // The pair is two files the library pairs by a hidden identifier;
        // left in the results they would look like output and behave like
        // litter. The library has its own copy now.
        let leftovers = directory
        Task.detached { try? FileManager.default.removeItem(at: leftovers) }
    }

    // MARK: - Files to animation

    /// Each picked video — a Live Photo's own `.mov`, usually — as an
    /// animated image.
    func animate(_ urls: [URL]) async {
        let format = animatedFormat
        let edge = Int(longestEdge)
        for url in urls {
            activity = String(localized: "Animating \(url.lastPathComponent)")
            let directory = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
            do {
                let staged = try await Self.copy(url, into: directory)
                let destination = directory
                    .appendingPathComponent(staged.deletingPathExtension().lastPathComponent)
                    .appendingPathExtension(format.fileExtension)
                let made = try await LivePhotoService.animatedImage(
                    fromVideo: staged, to: destination, format: format, longestEdge: edge)
                try? FileManager.default.removeItem(at: staged)
                results.append(made)
                report("\(url.lastPathComponent) → \(made.lastPathComponent)")
            } catch {
                report("\(url.lastPathComponent): \(error.localizedDescription)", failed: true)
            }
        }
        activity = nil
    }

    // MARK: - Staging

    private func stage(_ url: URL, then assign: (URL) -> Void) async {
        activity = String(localized: "Reading \(url.lastPathComponent)")
        defer { activity = nil }
        do {
            let directory = staging.appendingPathComponent("picked-\(UUID().uuidString)",
                                                           isDirectory: true)
            assign(try await Self.copy(url, into: directory))
        } catch {
            report("\(url.lastPathComponent) couldn't be read: \(error.localizedDescription)",
                   failed: true)
        }
    }

    /// Copies a picked file into staging, holding its grant only as long as
    /// the copy takes.
    nonisolated static func copy(_ url: URL, into directory: URL) async throws -> URL {
        try await LatheMetadata.withAccess(to: url) {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            let destination = directory.appendingPathComponent(url.lastPathComponent)
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: url, to: destination)
            return destination
        }
    }

    nonisolated static func frameCount(of url: URL) async -> Int {
        AnimatedImage.frameCount(of: url)
    }
}
