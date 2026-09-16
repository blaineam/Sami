import Foundation
import WebKit

/// Serves the player page, the Ruffle runtime and one movie to the player's
/// web view, and nothing else.
///
/// A private scheme rather than `file://`, for the reasons Lathe's render host
/// gives: Ruffle fetches its `.wasm`, which a file origin blocks and which must
/// arrive as `application/wasm` with an HTTP status. And it is the boundary:
/// every request here was made by third-party JavaScript — Ruffle, and
/// through it the movie's ActionScript — so anything unrecognised is refused.
final class SWFPlayerSchemeHandler: NSObject, WKURLSchemeHandler {

    nonisolated static let scheme = "sami-swf"
    nonisolated static let host = "player"
    nonisolated static var pageURL: URL { URL(string: "\(scheme)://\(host)/index.html")! }

    private let page: Data
    private let runtimeDirectory: URL
    private let movie: URL

    init(page: Data, runtimeDirectory: URL, movie: URL) {
        self.page = page
        self.runtimeDirectory = runtimeDirectory
        self.movie = movie
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, url.host == Self.host else {
            task.didFailWithError(Self.refusal("that address isn't served here"))
            return
        }
        do {
            let (data, type) = try payload(for: url.path)
            let response = HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": type.hasPrefix("text/") ? "\(type); charset=utf-8" : type,
                    "Content-Length": String(data.count),
                    "Cache-Control": "no-store",
                ])!
            task.didReceive(response)
            task.didReceive(data)
            task.didFinish()
        } catch {
            task.didFailWithError(error)
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        // Every answer is complete by the end of `start`; nothing to stop.
    }

    private func payload(for path: String) throws -> (Data, String) {
        switch path {
        case "/", "/index.html":
            return (page, "text/html")
        case "/movie.swf":
            return (try Data(contentsOf: movie), "application/x-shockwave-flash")
        default:
            guard path.hasPrefix("/ruffle/"),
                  let file = Self.resolve(String(path.dropFirst("/ruffle/".count)), in: runtimeDirectory),
                  let data = try? Data(contentsOf: file)
            else { throw Self.refusal("nothing is served at \(path)") }
            return (data, Self.mimeType(for: file.pathExtension))
        }
    }

    /// `relative` inside `directory`, or nil if it leads anywhere else.
    ///
    /// Checked on the resolved path, by whole components: a string prefix test
    /// accepts both `ruffle/../../secret` and a sibling named `ruffle-other`.
    nonisolated static func resolve(_ relative: String, in directory: URL) -> URL? {
        guard !relative.isEmpty, !relative.hasPrefix("/") else { return nil }
        let base = directory.standardizedFileURL.resolvingSymlinksInPath()
        let candidate = base.appendingPathComponent(relative).standardizedFileURL.resolvingSymlinksInPath()
        let prefix = base.pathComponents
        guard candidate.pathComponents.count > prefix.count,
              Array(candidate.pathComponents.prefix(prefix.count)) == prefix
        else { return nil }
        return candidate
    }

    nonisolated static func mimeType(for fileExtension: String) -> String {
        switch fileExtension.lowercased() {
        case "wasm": "application/wasm"
        case "js", "mjs": "text/javascript"
        case "html": "text/html"
        case "css": "text/css"
        case "json", "map": "application/json"
        case "svg": "image/svg+xml"
        case "png": "image/png"
        case "woff2": "font/woff2"
        case "ttf": "font/ttf"
        default: "application/octet-stream"
        }
    }

    nonisolated private static func refusal(_ reason: String) -> NSError {
        NSError(domain: "Sami.SWFPlayer", code: 404, userInfo: [NSLocalizedDescriptionKey: reason])
    }
}
