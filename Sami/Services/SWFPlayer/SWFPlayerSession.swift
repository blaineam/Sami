import CoreGraphics
import Foundation
import LatheSWF
import LatheSWFRender
import Observation
import WebKit

/// One Flash movie, playing where it can be clicked and typed into, and a
/// recording of it.
///
/// Flash is interactive: a game has to be played and a menu has to be
/// clicked through, so what is worth keeping is only known while it plays.
/// The movie runs live in a web view, Ruffle drawing it, and the person
/// starts, pauses and stops a recording around the parts they want.
///
/// ## What is recorded
///
/// The canvas Ruffle draws into, at the resolution chosen here rather than
/// the size on screen — Flash is vector art, so a 550-pixel movie drawn at
/// 4K is sharp, not enlarged — and the movie's sound, taken from the page's
/// audio before it reaches the speakers. The speakers can be silenced without
/// silencing the recording.
///
/// The recording is a master: the system's encoder at a high bit rate. What
/// it becomes — HEVC, AV1, a GIF, a WebP, frames, just the audio — is Sami's
/// ordinary conversion, chosen afterwards.
@MainActor
@Observable
final class SWFPlayerSession: NSObject {

    enum Phase: Equatable {
        case empty
        case loading
        case playing
        case recording
        case paused
        case finishing
        case failed(String)
    }

    struct Recording: Equatable {
        let url: URL
        let pixelWidth: Int
        let pixelHeight: Int
        let seconds: Double
        let hasAudio: Bool
        let bytes: Int64
    }

    /// How large to draw the movie for the recording.
    enum Resolution: Hashable, CaseIterable, Identifiable {
        case original, double, triple, quadruple, fourK

        var id: Self { self }

        var title: String {
            switch self {
            case .original: String(localized: "Movie's Size")
            case .double: "2×"
            case .triple: "3×"
            case .quadruple: "4×"
            case .fourK: String(localized: "Fit 4K")
            }
        }

        /// The recorded width and height for a stage of `width` × `height`.
        ///
        /// Even numbers, because the video encoders require them, and never
        /// beyond 4096 × 2304, the largest frame the system's H.264 encoder
        /// takes — asking for more fails when recording starts.
        func pixelSize(forStageWidth width: Int, height: Int) -> (width: Int, height: Int) {
            guard width > 0, height > 0 else { return (2, 2) }
            let factor: Double = switch self {
            case .original: 1
            case .double: 2
            case .triple: 3
            case .quadruple: 4
            case .fourK: min(3840 / Double(width), 2160 / Double(height))
            }
            let limit = min(4096 / Double(width), 2304 / Double(height))
            let scale = min(factor, limit)
            func even(_ value: Double) -> Int { max(2, Int((value / 2).rounded(.down)) * 2) }
            return (even(Double(width) * scale), even(Double(height) * scale))
        }
    }

    // MARK: - State

    private(set) var phase: Phase = .empty
    private(set) var movieName: String?
    private(set) var header: SWFHeader?
    private(set) var recording: Recording?
    /// Seconds recorded, excluding pauses.
    private(set) var elapsed: Double = 0
    /// The canvas size Ruffle is drawing at, as the page reports it.
    private(set) var drawingSize: (width: Int, height: Int)?
    private(set) var movieHasSound = false
    /// Something to tell the person that did not stop the movie.
    var notice: String?

    /// The session's own copy of the movie.
    var stagedMovie: URL? { movieURL }

    func report(_ text: String) { notice = text }

    var resolution: Resolution = .fourK {
        didSet { applyResolution() }
    }
    var framesPerSecond = 60
    var speakersOn = true {
        didSet { evaluate("samiPlayer.setSpeakers(\(speakersOn))") }
    }

    var isRecording: Bool { phase == .recording || phase == .paused }

    var plannedSize: (width: Int, height: Int)? {
        guard let header else { return nil }
        return resolution.pixelSize(forStageWidth: header.stageWidthInPixels,
                                     height: header.stageHeightInPixels)
    }

    private(set) var webView: WKWebView?
    let staging: URL
    private var movieURL: URL?
    private var output: FileHandle?
    private var outputURL: URL?
    private var nextChunk = 0
    private var recordingSize: (width: Int, height: Int)?
    private var recordingHasAudio = false
    private var clock: Task<Void, Never>?
    private var segmentStart: ContinuousClock.Instant?
    private var banked: Double = 0

    init(staging: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("sami-flash-\(UUID().uuidString)", isDirectory: true)) {
        self.staging = staging
    }

    // MARK: - Opening

    /// Copies the movie in, reads its header and starts playing it.
    func open(_ url: URL) async {
        close()
        phase = .loading
        movieName = url.lastPathComponent
        do {
            let directory = staging.appendingPathComponent("movie-\(UUID().uuidString)", isDirectory: true)
            let staged = try await SWFConversion.stage(url, into: directory)
            let header = try await SWFConversion.header(of: staged)
            self.header = header
            movieURL = staged
            try start(staged, header: header)
        } catch {
            phase = .failed(SWFConversion.plainReason(error))
        }
    }

    private func start(_ movie: URL, header: SWFHeader) throws {
        guard let runtime = RuffleRuntime.bundled, runtime.isInstalled else {
            throw SWFPlayerError("The Flash player (Ruffle) is missing from this copy of Sami.")
        }
        guard let pageURL = Bundle.main.url(forResource: "swf-player", withExtension: "html") else {
            throw SWFPlayerError("The player page is missing from this copy of Sami.")
        }
        let handler = SWFPlayerSchemeHandler(
            page: try Data(contentsOf: pageURL), runtimeDirectory: runtime.directory, movie: movie)

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(handler, forURLScheme: SWFPlayerSchemeHandler.scheme)
        // The movie's sound starts with the movie. Nobody has clicked yet,
        // and Ruffle's click-to-unmute overlay is turned off.
        configuration.mediaTypesRequiringUserActionForPlayback = []
        #if os(iOS)
        configuration.allowsInlineMediaPlayback = true
        #endif
        let messages = WeakMessageHandler(self)
        configuration.userContentController.add(messages, name: "sami")

        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        view.navigationDelegate = self
        #if os(macOS)
        view.setValue(false, forKey: "drawsBackground")
        #else
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.isScrollEnabled = false
        #endif
        webView = view
        view.load(URLRequest(url: SWFPlayerSchemeHandler.pageURL))
    }

    /// Plays the movie from the beginning. Not while recording.
    func restart() {
        guard !isRecording else { return }
        evaluate("samiPlayer.restart()")
    }

    func close() {
        if isRecording { evaluate("samiPlayer.cancel()") }
        clock?.cancel()
        try? output?.close()
        output = nil
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "sami")
        webView?.stopLoading()
        webView = nil
        header = nil
        movieURL = nil
        drawingSize = nil
        phase = .empty
    }

    /// Stops everything and removes every file this session wrote.
    func discard() {
        close()
        recording = nil
        let directory = staging
        Task.detached { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: - Recording

    func record() {
        guard phase == .playing, let size = plannedSize else { return }
        do {
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        } catch {
            phase = .failed(error.localizedDescription)
            return
        }
        recording = nil
        nextChunk = 0
        elapsed = 0
        banked = 0
        // A master, not a delivery file: enough bits that the conversion
        // afterwards starts from something close to what was drawn.
        let pixels = Double(size.width * size.height)
        let bits = min(max(pixels * Double(framesPerSecond) * 0.2, 8_000_000), 120_000_000)
        evaluate("samiPlayer.record({framesPerSecond: \(framesPerSecond), videoBitsPerSecond: \(Int(bits))})")
    }

    func pause() {
        guard phase == .recording else { return }
        evaluate("samiPlayer.pause()")
        bank()
        phase = .paused
    }

    func resume() {
        guard phase == .paused else { return }
        evaluate("samiPlayer.resume()")
        segmentStart = .now
        phase = .recording
    }

    func stop() {
        guard isRecording else { return }
        bank()
        clock?.cancel()
        phase = .finishing
        evaluate("samiPlayer.stop()")
    }

    /// Throws the recording away.
    func deleteRecording() {
        guard let recording else { return }
        try? FileManager.default.removeItem(at: recording.url)
        self.recording = nil
    }

    private func bank() {
        if let start = segmentStart {
            banked += Self.seconds(ContinuousClock.now - start)
            segmentStart = nil
        }
        elapsed = banked
    }

    private func startClock() {
        clock?.cancel()
        segmentStart = .now
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self else { return }
                if let start = self.segmentStart {
                    self.elapsed = self.banked + Self.seconds(ContinuousClock.now - start)
                }
            }
        }
    }

    nonisolated private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    private func applyResolution() {
        guard let size = plannedSize, webView != nil, !isRecording else { return }
        evaluate("samiPlayer.setOutputWidth(\(size.width))")
    }

    func evaluate(_ script: String) {
        webView?.evaluateJavaScript(script, completionHandler: nil)
    }

    // MARK: - Messages from the page

    fileprivate func receive(_ body: Any) {
        guard let message = body as? [String: Any], let type = message["type"] as? String else { return }
        switch type {
        case "page":
            guard let header, let size = plannedSize else { return }
            evaluate("samiPlayer.load({movieWidth: \(header.stageWidthInPixels), "
                     + "movieHeight: \(header.stageHeightInPixels), outputWidth: \(size.width), "
                     + "speakers: \(speakersOn)})")

        case "ready":
            drawingSize = Self.size(message["size"])
            movieHasSound = message["hasAudio"] as? Bool ?? false
            phase = .playing

        case "size":
            drawingSize = Self.size(message["size"])

        case "recording":
            let mimeType = message["mimeType"] as? String ?? ""
            let ext = mimeType.contains("webm") ? "webm" : "mp4"
            let base = ((movieName ?? "Flash") as NSString).deletingPathExtension
            let url = staging.appendingPathComponent("\(base) capture \(Self.stamp()).\(ext)")
            FileManager.default.createFile(atPath: url.path, contents: nil)
            do {
                output = try FileHandle(forWritingTo: url)
            } catch {
                phase = .failed("The recording couldn't be written: \(error.localizedDescription)")
                evaluate("samiPlayer.cancel()")
                return
            }
            outputURL = url
            recordingSize = Self.size(message["size"])
            recordingHasAudio = message["hasAudio"] as? Bool ?? false
            phase = .recording
            startClock()

        case "chunk":
            guard let sequence = message["sequence"] as? Int, sequence == nextChunk,
                  let text = message["data"] as? String, let data = Data(base64Encoded: text)
            else {
                fail("Part of the recording arrived out of order, so it was stopped.")
                evaluate("samiPlayer.cancel()")
                return
            }
            nextChunk += 1
            do {
                try output?.write(contentsOf: data)
            } catch {
                fail("The recording couldn't be written: \(error.localizedDescription)")
                evaluate("samiPlayer.cancel()")
            }

        case "recorded":
            finishRecording()

        case "cancelled":
            try? output?.close()
            output = nil
            if let outputURL { try? FileManager.default.removeItem(at: outputURL) }
            outputURL = nil
            if case .failed = phase { return }
            phase = webView == nil ? .empty : .playing

        case "error":
            let text = message["message"] as? String ?? String(localized: "The movie stopped with an error.")
            fail(text)

        default:
            break
        }
    }

    private func finishRecording() {
        clock?.cancel()
        try? output?.close()
        output = nil
        guard let url = outputURL else { return }
        outputURL = nil
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        guard bytes > 0 else {
            try? FileManager.default.removeItem(at: url)
            phase = .playing
            fail("Nothing was recorded. The movie may not have drawn anything while recording.")
            return
        }
        let size = recordingSize ?? plannedSize ?? (0, 0)
        recording = Recording(
            url: url, pixelWidth: size.width, pixelHeight: size.height,
            seconds: elapsed, hasAudio: recordingHasAudio, bytes: bytes)
        phase = .playing
    }

    private func fail(_ text: String) {
        clock?.cancel()
        phase = .failed(text)
    }

    nonisolated private static func size(_ value: Any?) -> (width: Int, height: Int)? {
        guard let dictionary = value as? [String: Any],
              let width = dictionary["width"] as? Int, let height = dictionary["height"] as? Int
        else { return nil }
        return (width, height)
    }

    nonisolated private static func stamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return formatter.string(from: Date())
    }
}

// MARK: - Navigation

extension SWFPlayerSession: WKNavigationDelegate {
    /// The page and its own requests, and nothing else. A movie that tries to
    /// open a link is refused by Ruffle first; this is the second refusal.
    func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        navigationAction.request.url?.scheme == SWFPlayerSchemeHandler.scheme ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        fail("The player couldn't start: \(error.localizedDescription)")
    }

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error
    ) {
        fail("The player couldn't start: \(error.localizedDescription)")
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if isRecording { finishRecording() }
        fail("The player stopped unexpectedly. Anything recorded before that has been kept.")
    }
}

/// The content controller keeps its handlers alive, and the session keeps the
/// web view alive, so a direct registration would be a cycle.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var session: SWFPlayerSession?

    init(_ session: SWFPlayerSession) { self.session = session }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        // Only the player page itself speaks for the recorder. A frame inside it, which
        // is where anything the movie managed to embed would run, is not heard.
        guard message.frameInfo.isMainFrame else { return }
        MainActor.assumeIsolated {
            session?.receive(message.body)
        }
    }
}

struct SWFPlayerError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}
