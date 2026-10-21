import Foundation
import LatheSWF
import LatheSWFRender
import Observation

/// The state behind the SWF screen.
///
/// Movies are picked once and staged in the app's temporary directory — never
/// read in place, and never written beside — then either extracted or
/// captured, one after another. Every movie ends in a message in words, and a
/// batch where one of three failed says which one and why.
///
/// Outputs stay in staging until the screen closes, so they can be shared or
/// exported, and are removed by ``discard()``.
@MainActor
@Observable
final class SWFStudio {

    struct Movie: Identifiable, Equatable {
        let id = UUID()
        /// The staged copy.
        let url: URL
        let header: SWFHeader?
        /// Why the header could not be read, when it could not.
        let problem: String?
        var name: String { url.lastPathComponent }
    }

    struct Message: Identifiable, Equatable {
        let id = UUID()
        let text: String
        let isFailure: Bool
    }

    enum Activity: Equatable {
        case reading(String)
        case extracting(String)
        /// `movie` of `movies` (one-based), being cut into a thumbnail.
        case thumbnailing(name: String, movie: Int, movies: Int)
        /// `movie` of `movies`, and where that movie's capture is.
        case capturing(name: String, movie: Int, movies: Int, phase: SWFConversion.CaptureProgress.Phase)
    }

    // MARK: - State

    private(set) var movies: [Movie] = []
    var settings = SWFConversion.CaptureSettings()
    var thumbnailSettings = SWFConversion.ThumbnailSettings()
    private(set) var activity: Activity?
    var isWorking: Bool { activity != nil }
    private(set) var messages: [Message] = []
    private(set) var results: [URL] = []

    /// Why capture cannot run on this device, once asked.
    private(set) var renderingProblem: String?

    private var job: Task<Void, Never>?
    let staging: URL

    init(staging: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("sami-swf-\(UUID().uuidString)", isDirectory: true)) {
        self.staging = staging
    }

    // MARK: - Movies

    func add(_ urls: [URL]) async {
        for url in urls {
            activity = .reading(url.lastPathComponent)
            guard SWFConversion.isMovie(url) else {
                report("\(url.lastPathComponent) is not a Flash movie (.swf).", failed: true)
                continue
            }
            do {
                let directory = staging.appendingPathComponent("picked-\(UUID().uuidString)",
                                                               isDirectory: true)
                let staged = try await SWFConversion.stage(url, into: directory)
                do {
                    let header = try await SWFConversion.header(of: staged)
                    movies.append(Movie(url: staged, header: header, problem: nil))
                } catch {
                    // Kept in the list: Extract gives the fuller explanation,
                    // and a file that is refused should be seen to be refused.
                    movies.append(Movie(url: staged, header: nil,
                                        problem: SWFConversion.plainReason(error)))
                }
            } catch {
                report("\(url.lastPathComponent) couldn't be read: \(error.localizedDescription)",
                       failed: true)
            }
        }
        activity = nil
    }

    func remove(_ movie: Movie) {
        movies.removeAll { $0.id == movie.id }
        let directory = movie.url.deletingLastPathComponent()
        Task.detached { try? FileManager.default.removeItem(at: directory) }
    }

    /// The estimate for the whole batch, for the "this will take" line.
    var plannedSeconds: Double {
        movies.compactMap(\.header).reduce(0) {
            $0 + SWFConversion.plan(for: $1, settings: settings).seconds
        }
    }

    var plannedFrames: Int {
        movies.compactMap(\.header).reduce(0) {
            $0 + SWFConversion.plan(for: $1, settings: settings).frameCount
        }
    }

    // MARK: - Extract

    func extractAll() {
        start { studio in await studio.runExtraction() }
    }

    func runExtraction() async {
        for movie in movies {
            if Task.isCancelled { break }
            activity = .extracting(movie.name)
            let directory = staging.appendingPathComponent("out-\(UUID().uuidString)", isDirectory: true)
            do {
                let extraction = try await SWFConversion.extract(movie.url, into: directory)
                for (index, line) in extraction.lines.enumerated() {
                    report(line, failed: index == 0 && !extraction.recoveredSomething)
                }
                if let folder = extraction.folder { results.append(folder) }
            } catch {
                report("\(movie.name): \(SWFConversion.plainReason(error))", failed: true)
            }
        }
        activity = nil
    }

    // MARK: - Capture

    func captureAll() {
        start { studio in await studio.runCapture() }
    }

    func runCapture() async {
        let batch = movies.filter { $0.header != nil }
        for skipped in movies where skipped.header == nil {
            report("\(skipped.name) was skipped: \(skipped.problem ?? "it could not be read").",
                   failed: true)
        }
        guard !batch.isEmpty else { return }

        activity = .capturing(name: batch[0].name, movie: 1, movies: batch.count, phase: .starting)
        if let problem = await SWFConversion.renderingProblem() {
            renderingProblem = problem
            report(problem, failed: true)
            activity = nil
            return
        }

        let settings = settings
        for (offset, movie) in batch.enumerated() {
            if Task.isCancelled { break }
            let directory = staging.appendingPathComponent("out-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let outcome = try await SWFConversion.capture(
                    movie.url, settings: settings, into: directory
                ) { [weak self] phase in
                    self?.activity = .capturing(
                        name: movie.name, movie: offset + 1, movies: batch.count, phase: phase.phase)
                }
                results.append(outcome.output)
                for line in outcome.lines { report(line) }
            } catch is CancellationError {
                report("\(movie.name): capture cancelled.", failed: true)
                break
            } catch {
                report("\(movie.name): \(error.localizedDescription)", failed: true)
            }
        }
        activity = nil
    }

    // MARK: - Thumbnails

    func thumbnailAll() {
        start { studio in await studio.runThumbnails() }
    }

    func runThumbnails() async {
        let batch = movies.filter { $0.header != nil }
        for skipped in movies where skipped.header == nil {
            report("\(skipped.name) was skipped: \(skipped.problem ?? "it could not be read").",
                   failed: true)
        }
        guard !batch.isEmpty else { return }

        activity = .thumbnailing(name: batch[0].name, movie: 1, movies: batch.count)
        if let problem = await SWFConversion.renderingProblem() {
            renderingProblem = problem
            report(problem, failed: true)
            activity = nil
            return
        }

        let directory = staging.appendingPathComponent("thumbnails-\(UUID().uuidString)", isDirectory: true)
        do {
            let outcomes = try await SWFConversion.thumbnails(
                of: batch.map(\.url), settings: thumbnailSettings, into: directory
            ) { [weak self] event in
                if case let .started(index, count, source) = event {
                    self?.activity = .thumbnailing(
                        name: source.lastPathComponent, movie: index + 1, movies: count)
                }
            }
            for outcome in outcomes {
                switch outcome {
                case .made(let thumbnail):
                    results.append(thumbnail.output)
                    report("\(thumbnail.source.lastPathComponent) → \(thumbnail.output.lastPathComponent), "
                           + "\(Int(thumbnail.pixelSize.width))×\(Int(thumbnail.pixelSize.height)).")
                    if thumbnail.isBlank {
                        report(String(localized: "\(thumbnail.source.lastPathComponent) showed nothing by then, so its thumbnail is blank. A later position may catch it."),
                               failed: true)
                    }
                case .failed(let source, let reason):
                    report("\(source.lastPathComponent): \(reason)", failed: true)
                }
            }
        } catch is CancellationError {
            report(String(localized: "Thumbnails cancelled."), failed: true)
        } catch {
            report(error.localizedDescription, failed: true)
        }
        activity = nil
    }

    // MARK: - Jobs

    private func start(_ work: @escaping (SWFStudio) async -> Void) {
        guard job == nil else { return }
        job = Task { [weak self] in
            guard let self else { return }
            await work(self)
            self.activity = nil
            self.job = nil
        }
    }

    func cancel() {
        job?.cancel()
    }

    var canCancel: Bool { job != nil }

    // MARK: - Results

    func reportProblem(_ text: String) {
        report(text, failed: true)
    }

    private func report(_ text: String, failed: Bool = false) {
        messages.append(Message(text: text, isFailure: failed))
    }

    func clearResults() {
        results = []
        messages = []
    }

    /// Stops anything running and removes everything this screen wrote.
    func discard() {
        job?.cancel()
        let directory = staging
        Task.detached { try? FileManager.default.removeItem(at: directory) }
        movies = []
        results = []
        messages = []
    }
}
