import Foundation
#if os(macOS)
import Darwin
#endif

/// What a recursive scan must never walk into — and, deliberately, what it *should* still try.
///
/// **Why this exists.** Selecting a folder in the open panel hands the sandbox an extension for that
/// folder. It does **not** satisfy TCC for `~/Desktop`, `~/Documents`, or `~/Downloads` underneath
/// it — those are a separate privacy layer with their own prompts. 1.4.0 shipped with no purpose
/// strings, so when App Review chose the **Home folder** the scan walked into all three and macOS
/// showed *generic* dialogs with no explanation. That was the rejection.
///
/// **The fix is purpose strings, not avoidance.** Those folders are legitimate things to point a
/// media optimizer at, so the scan still enters them and lets macOS ask. Allow and it scans; deny
/// and `FolderService` skips that subtree and carries on (see its enumerator `errorHandler`) — a
/// refusal narrows the scan, it never fails it.
///
/// **What is skipped is skipped for correctness, not permission.** A `.photoslibrary`, a
/// `.musiclibrary`, `~/Music/Music`, `~/Library` — these are managed databases and application
/// state. Rewriting a file inside one to save space would corrupt the library that owns it. No
/// permission grant makes that a good idea, so they are refused unconditionally. Photos media has a
/// consented path of its own through PhotoKit.
enum ProtectedLocations {

    /// The user's REAL home directory. `NSHomeDirectory()` returns the sandbox **container** in a
    /// sandboxed app, and `FileManager.urls(for: .documentDirectory…)` returns the container's own
    /// Documents — neither points at `~`, so comparing against them would match nothing and skip
    /// nothing. `getpwuid` is the only thing that still reports the real home inside the sandbox.
    nonisolated static var realHome: URL {
        #if os(macOS)
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir)).standardizedFileURL
        }
        #endif
        return URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL
    }

    /// Managed-state directories. Never scanned, whatever the person selected — optimizing a file
    /// inside one corrupts the database that owns it.
    ///
    /// Takes `home` rather than reading it, so this is a pure function of its input and the tests
    /// can pin the rules against a synthetic home without touching the real filesystem (or needing
    /// a running app host to ask).
    nonisolated static func neverScanRoots(home: URL) -> [URL] {
        return [
            // Apple Music / iTunes keep their library database and managed media here. Sami has no
            // business rewriting anything inside it.
            home.appendingPathComponent("Music/Music"),
            home.appendingPathComponent("Music/iTunes"),
            // Application state and caches: never media worth optimizing, always destructive to touch.
            home.appendingPathComponent("Library"),
            home.appendingPathComponent(".Trash"),
        ].map(\.standardizedFileURL)
    }

    /// Library bundles that masquerade as folders. Refused wherever they appear — including on an
    /// external drive — for the same reason: their contents belong to a database.
    nonisolated private static let libraryBundleExtensions: Set<String> = [
        "photoslibrary", "musiclibrary", "tvlibrary", "aplibrary",
        "migratedaperturelibrary", "fcpbundle", "theater", "imovielibrary", "photolibrary",
    ]

    /// Should a recursive walk refuse to descend into `url`?
    ///
    /// Note what is **absent**: `~/Desktop`, `~/Documents`, and `~/Downloads`. Those are ordinary
    /// folders someone may genuinely want optimized, so the scan enters them and lets TCC ask.
    ///
    /// `scanRoot` is honoured for the managed-state roots: pointing Sami *directly* at
    /// `~/Music/Music` is an explicit instruction, and refusing it silently would be a scan that
    /// finds nothing with no explanation. Reaching it incidentally while walking Home is not.
    nonisolated static func shouldSkip(_ url: URL, scanRoot: URL, home: URL? = nil) -> Bool {
        let candidate = url.standardizedFileURL

        // A library bundle is never scanned, however we arrived at it — including as the root.
        if libraryBundleExtensions.contains(candidate.pathExtension.lowercased()) { return true }

        let root = scanRoot.standardizedFileURL
        for prot in neverScanRoots(home: home ?? realHome) {
            if isAtOrInside(root, prot) { continue }              // chosen deliberately
            if isAtOrInside(candidate, prot) { return true }
        }
        return false
    }

    /// Is `url` the same folder as `parent`, or somewhere beneath it?
    nonisolated private static func isAtOrInside(_ url: URL, _ parent: URL) -> Bool {
        let a = components(url), b = components(parent)
        guard a.count >= b.count else { return false }
        return Array(a.prefix(b.count)) == b
    }

    /// Path COMPONENTS, normalized by hand.
    ///
    /// Two reasons this does the work itself rather than trusting the URL:
    ///
    /// 1. Comparison is per-component, never `hasPrefix` on the raw path — otherwise
    ///    `~/Music/Musicals` reads as living inside `~/Music/Music` and vanishes from every scan.
    /// 2. `standardizedFileURL` is NOT consistent across platforms: `"…/Library/"` normalizes to
    ///    `"…/Library"` under macOS Foundation but keeps a trailing empty component under the
    ///    simulator's, so an equality check on the URLs silently answered differently on each.
    ///    Dropping empty and `"."` components makes every spelling of a path compare the same
    ///    everywhere. (Production URLs arrive canonical from the directory enumerator and from
    ///    resolved bookmarks, so this is belt-and-braces — but it is the kind of assumption that
    ///    breaks quietly and produces a scan that skips something it shouldn't.)
    nonisolated private static func components(_ url: URL) -> [String] {
        url.standardizedFileURL.pathComponents.filter { $0 != "." && !$0.isEmpty }
    }
}
