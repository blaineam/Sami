import Foundation
import os
// The umbrella re-exports every media-processing module. `LatheLookup` and
// `LatheMeta` are named as well because this file refers to their types by
// name in signatures, and member-import visibility needs the defining module.
import Lathe
import LatheLookup
import LatheMeta
import LatheCore
import LatheImage

/// Reading, looking up, and writing the tags a media file carries.
///
/// # Why the API key is the caller's
///
/// TMDb issues a key per application, with a rate limit attached to it. An app
/// that ships its own is one shared bucket for every copy installed — one busy
/// user degrades it for everybody, and the key is extractable from the binary
/// by anyone who wants it. Asking the user for theirs costs a one-time
/// registration and gives them a limit nobody else is spending.
///
/// It is kept in the Keychain rather than in preferences. A preference file is
/// readable by anything running as the user and lands in backups as plain text.
///
/// # What actually gets written
///
/// Video metadata is **not** EXIF, which surprises people. Apple players read
/// iTunes-style `ilst` atoms: `©nam` for the title, `tvsh`/`tvsn`/`tves` for a
/// show, `desc` and `ldes` for the summaries, `covr` for artwork. `stik` is the
/// one that decides whether something appears under Movies or TV Shows, and
/// getting it wrong is why a correctly-tagged episode can still show up in the
/// wrong place.
///
/// All of that is `LatheMeta`'s business; this is the part that knows which
/// file to hand it and where the values came from.
/// # Why the async members are `@concurrent`, not just `nonisolated`
///
/// This target builds with `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, so an
/// unannotated function in it runs on the main actor. Every async function
/// below reads a file, rewrites a file, or talks to the network, and doing any
/// of that on the main actor freezes the interface for as long as it takes.
///
/// **`nonisolated` alone does not fix that here.** The target also builds with
/// `SWIFT_APPROACHABLE_CONCURRENCY`, under which a `nonisolated async`
/// function runs on its *caller's* actor. Called from a view or a main-actor
/// model — which is every caller — it therefore ran on the main thread anyway,
/// synchronous file calls and all. This file said `nonisolated` for a long
/// time, and the freeze on a network share that it was meant to remove was
/// still there. `@concurrent` is what actually moves the work to the pool;
/// `LatheMetadataIsolationTests` pins that, by observing the thread from
/// inside `withAccess`, which every file operation goes through.
///
/// It is not hypothetical. `MetadataStore.detect(at:)` reads sixteen bytes; on
/// a local disk that is instant and on a network volume it is however long the
/// mount takes to answer. `FileManager.replaceItemAt` copies the whole file.
///
/// Adding an async member here without `@concurrent` reintroduces the freeze.
enum LatheMetadata {

    // MARK: - The key

    // `nonisolated` throughout this section: the target defaults to the main
    // actor, and `apiKey` is read from the pool by the `@concurrent` lookups
    // below. Constants and a lock-guarded cache need no actor.
    // A unit-test host keeps its own item, so the key round-trip test never
    // overwrites (or, on a Mac, prompts for) the person's real key.
    private nonisolated static let keychainService =
        SamiTestHost.isActive ? "com.blainemiller.Sami.tmdb.unit-tests"
            : SamiUITestMode.isActive ? "com.blainemiller.Sami.tmdb.ui-tests" : "com.blainemiller.Sami.tmdb"
    private nonisolated static let keychainAccount = "api-key"

    /// The user's TMDb key, or nil if they have not given one.
    /// The key as last read or written, so the keychain is asked once.
    ///
    /// `hasAPIKey` is read from view bodies — the lookup section decides what
    /// to show from it — so an uncached getter ran a keychain query on the
    /// main thread every time a tag editor redrew, and the system logged a
    /// warning for each one. The keychain is still the store; this only
    /// remembers the answer. `.some(nil)` means "looked, and there is none".
    private nonisolated static let keyCache = KeyCache()

    private nonisolated final class KeyCache: @unchecked Sendable {
        private let lock = NSLock()
        private var value: String?? = .none
        func get(_ load: () -> String?) -> String? {
            lock.lock(); defer { lock.unlock() }
            if case .some(let cached) = value { return cached }
            let loaded = load()
            value = .some(loaded)
            return loaded
        }
        func set(_ newValue: String?) {
            lock.lock(); defer { lock.unlock() }
            value = .some(newValue)
        }
    }

    nonisolated static var apiKey: String? {
        get { keyCache.get(loadKeyFromKeychain) }
        set {
            storeKeyInKeychain(newValue)
            let trimmed = newValue.flatMap { $0.isEmpty ? nil : $0 }
            keyCache.set(trimmed)
        }
    }

    private nonisolated static func loadKeyFromKeychain() -> String? {
        do {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keychainService,
                kSecAttrAccount as String: keychainAccount,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne,
            ]
            var item: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
                  let data = item as? Data,
                  let key = String(data: data, encoding: .utf8),
                  !key.isEmpty
            else { return nil }
            // A key saved by an earlier version was allowed into backups that restore
            // onto other devices. Closed here, once per launch, when it is first read.
            SecItemUpdate(
                [kSecClass as String: kSecClassGenericPassword,
                 kSecAttrService as String: keychainService,
                 kSecAttrAccount as String: keychainAccount] as CFDictionary,
                [kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly] as CFDictionary)
            return key
        }
    }

    private nonisolated static func storeKeyInKeychain(_ newValue: String?) {
        do {
            let base: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keychainService,
                kSecAttrAccount as String: keychainAccount,
            ]
            // Deleted first rather than updated: an update fails when there is
            // nothing there, and branching on that is more code than simply
            // making the write idempotent.
            SecItemDelete(base as CFDictionary)
            guard let newValue, !newValue.isEmpty,
                  let data = newValue.data(using: .utf8) else { return }
            var add = base
            add[kSecValueData as String] = data
            // This device only. A key synced to iCloud is a key on every
            // machine the account touches, which is more than was asked for.
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    nonisolated static var hasAPIKey: Bool { apiKey != nil }

    // MARK: - Reading

    /// What a file already says about itself.
    @concurrent nonisolated static func read(_ url: URL) async throws -> MediaMetadata {
        try await withAccess(to: url) {
            try await retryingTimeouts {
                try await MetadataReader().read(MediaSource(url))
            }
        }
    }

    /// Where this file keeps its tags.
    ///
    /// Synchronous in Lathe, and it reads the file's first bytes, so it gets
    /// an `async` wrapper here purely to guarantee it is not called on the
    /// main actor by accident.
    @concurrent nonisolated static func store(of url: URL) async -> MetadataStore? {
        await withAccess(to: url) {
            try? await retryingTimeouts { try MetadataStore.detect(at: url) }
        }
    }

    // MARK: - Timeouts

    /// How many times a read that timed out is tried in all.
    nonisolated static let timeoutAttempts = 3

    /// Runs `body`, and runs it again after a pause when it failed with a
    /// timeout, up to ``timeoutAttempts`` times in all.
    ///
    /// A file on a mounted remote volume answers a read only once the bytes
    /// have arrived, and the mount gives up on a read that waits too long —
    /// Enter Space's volume after ten seconds — while its download carries
    /// on behind it. The first read of a large film's header is exactly
    /// that read: it times out, and a moment later the same bytes are in
    /// the cache and the same read is instant. Giving up on the first
    /// timeout reported "Operation timed out" for most of a folder of films
    /// that would all have opened on the second try.
    ///
    /// Only timeouts are retried: a missing file, a refusal or a damaged
    /// header is the same on every try.
    nonisolated static func retryingTimeouts<T>(
        attempts: Int = timeoutAttempts, pause: Duration = .seconds(2),
        _ body: () async throws -> T
    ) async throws -> T {
        var attempt = 1
        while true {
            do {
                return try await body()
            } catch {
                guard attempt < attempts, isTimeout(error) else { throw error }
                try await Task.sleep(for: pause * attempt)
                attempt += 1
            }
        }
    }

    /// Whether `error` is a timeout, however it was wrapped.
    ///
    /// Lathe reports a failed read as its own error carrying the system's
    /// message as text, so the chain of underlying errors is followed where
    /// there is one and the message is read where there is not.
    nonisolated static func isTimeout(_ error: Error) -> Bool {
        var current: Error? = error
        while let candidate = current {
            let ns = candidate as NSError
            if ns.domain == NSPOSIXErrorDomain && ns.code == Int(ETIMEDOUT) { return true }
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorTimedOut { return true }
            current = ns.userInfo[NSUnderlyingErrorKey] as? Error
        }
        return error.localizedDescription.localizedCaseInsensitiveContains("timed out")
    }

    /// Where to look for a cover, as fractions of the video's length, in the
    /// order they are tried: the middle first, then alternately either side.
    ///
    /// The ends are left out. The first and last stretch of a film are
    /// black, a logo, or credits.
    nonisolated static let coverFramePositions: [Double] = [0.5, 0.4, 0.6, 0.3, 0.7, 0.2, 0.8]

    /// The smallest share of a frame that must differ from its main colour
    /// for it to count as a picture of something and not a fade or a card.
    nonisolated static let coverFrameDetail = 0.05

    /// A frame from a video, as JPEG bytes, chosen to be worth looking at.
    ///
    /// For a file with no poster anywhere — home video, a recording, anything
    /// a lookup will never find — the file itself is the only source of a
    /// picture there is. The middle is tried first; if that frame is mostly
    /// one colour (a fade to black, a title card) the search moves outward
    /// until one is not, and if none is, the most detailed one seen is used.
    @concurrent nonisolated static func coverFrame(of url: URL) async throws -> Data {
        try await withAccess(to: url) {
            let staging = FileManager.default.temporaryDirectory
                .appendingPathComponent("sami-frame-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(
                at: staging, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: staging) }

            let duration = try await MediaProbe().probe(url: url).duration
            let extractor = FrameExtractor()
            let frames = try await extractor.frames(
                from: url, into: staging,
                selection: .atSeconds(coverFramePositions.map { max(duration * $0, 0) }),
                format: .jpeg, basename: "cover",
                // Capped: artwork embedded at full frame size makes the file
                // meaningfully larger for a picture shown an inch tall.
                maxWidth: 1000)
            // The extractor may return fewer frames than asked for; they keep
            // the order of the timestamps, which is the order of preference.
            guard let index = FrameDetail.bestIndex(of: frames, minimum: coverFrameDetail) else {
                throw Failure.noFrame
            }
            return try Data(contentsOf: frames[index])
        }
    }

    // MARK: - Looking up

    enum Failure: LocalizedError {
        case noAPIKey
        case noFrame

        var errorDescription: String? {
            switch self {
            case .noAPIKey:
                return String(localized: "Add your own TMDb API key in Settings to look up artwork and episode information.")
            case .noFrame:
                return String(localized: "No frame could be read out of that video.")
            }
        }
    }

    /// Candidates for a file, parsed from its name.
    ///
    /// The filename is the only thing available before anything is looked up,
    /// and release names are a well-known shape — `Show.S02E04.1080p.WEB-DL` —
    /// which `MediaTitleParser` already understands. It gets it right most of
    /// the time and wrong some of the time, which is exactly why the result is
    /// a *list* to choose from rather than an answer to apply.
    @concurrent nonisolated static func candidates(for url: URL) async throws -> [MetadataMatch] {
        guard let key = apiKey else { throw Failure.noAPIKey }
        let query = MediaTitleParser().parse(url.deletingPathExtension().lastPathComponent)
        return try await TMDbProvider(credentials: .init(apiKey: key)).search(query)
    }

    /// Candidates for something the user typed, when the filename was wrong.
    @concurrent nonisolated static func search(_ text: String, kind: LookupQuery.Kind = .unknown) async throws
        -> [MetadataMatch]
    {
        guard let key = apiKey else { throw Failure.noAPIKey }
        return try await TMDbProvider(credentials: .init(apiKey: key))
            .search(LookupQuery(title: text, kind: kind))
    }

    /// Everything the provider knows about a match, without touching the file.
    ///
    /// ``apply(_:to:)`` fetches and writes in one step, which is right for a
    /// batch but wrong for a person: the reason to be looking at candidates at
    /// all is that the answer is not certain, and a write that happens before
    /// you have seen what it contains is a write you have to undo. This is the
    /// same fetch with the write left off.
    @concurrent nonisolated static func details(
        for match: MetadataMatch, includeArtwork: Bool = true
    ) async throws -> MediaMetadata {
        guard let key = apiKey else { throw Failure.noAPIKey }
        let provider = TMDbProvider(credentials: .init(apiKey: key))

        var metadata = try await provider.details(for: match)
        if includeArtwork, let art = try? await provider.artwork(for: match, size: .embedded) {
            metadata.artwork = [art]
        }
        return metadata
    }

    /// A small image for a candidate row.
    ///
    /// Deliberately the thumbnail size and not the embedded one: a list of ten
    /// candidates at embedding resolution is several megabytes fetched to draw
    /// something an inch tall.
    @concurrent nonisolated static func thumbnail(for match: MetadataMatch) async -> Data? {
        guard let key = apiKey, match.artworkReference != nil else { return nil }
        let provider = TMDbProvider(credentials: .init(apiKey: key))
        return try? await provider.artwork(for: match, size: .thumbnail)?.data
    }

    // MARK: - Writing

    /// Fetches everything about a match and writes it into the file.
    ///
    /// - Parameter keepingExisting: fields the file already has are left alone.
    ///   Off by default: the usual reason to be here is that what the file says
    ///   is wrong.
    @discardableResult
    @concurrent nonisolated static func apply(
        _ match: MetadataMatch,
        to url: URL,
        includeArtwork: Bool = true,
        keepingExisting: Bool = false
    ) async throws -> MediaMetadata {
        guard let key = apiKey else { throw Failure.noAPIKey }
        let provider = TMDbProvider(credentials: .init(apiKey: key))

        var metadata = try await provider.details(for: match)

        if includeArtwork, let art = try? await provider.artwork(for: match, size: .embedded) {
            metadata.artwork = [art]
        }

        if keepingExisting, let existing = try? await read(url) {
            metadata = merge(existing, over: metadata)
        }

        try await write(metadata, to: url)
        return metadata
    }

    /// Writes metadata into a file.
    ///
    /// An MP4-family file is edited where it is: Lathe rewrites its `moov`
    /// atom alone, crash-safe at every step, and the samples never move —
    /// a few megabytes written where the rewrite below copied the film
    /// twice, which on the mounted volume was eight minutes a file. The
    /// file keeps its identity, nothing is staged, nothing is copied back,
    /// and a single-file sandbox grant is enough, since only the file is
    /// opened.
    ///
    /// Everything else — a still, a PDF, an MP3, an MP4 Lathe will not edit
    /// in place (fragmented, or holding user data it cannot take apart), or
    /// a chapter list that changed — is rewritten as before: a new file is
    /// built in the staging folder and swapped in at the end, so a failure
    /// leaves the original intact.
    ///
    /// - Parameter chapters: the chapter list the file should end up with, or
    ///   nil to leave chapters out of it. An empty list removes them. Written in
    ///   the same staging directory and installed in the same single step as
    ///   the tags, so a save is one replacement of the original, not two. See
    ///   ``LatheChapters`` for why chapters are a second pass at all.
    /// - Parameter chaptersChanged: whether `chapters` differs from the file's
    ///   own list. The in-place path copies every track as it is, the chapter
    ///   track included, so it is taken only when there is nothing to change
    ///   there. True by default, so a caller that passes a list without
    ///   saying gets the rewrite that honours it.
    /// Where a write has got to. A tag write is a rewrite of the whole file
    /// followed by a copy back over the original — on a mounted remote
    /// volume, minutes for a film — and without this the batch counter sat
    /// on "0 of 1" for the whole of it and read as a hang.
    nonisolated enum WriteProgress: Sendable, Equatable {
        /// The tags are going into the file where it is: only its `moov`
        /// atom is rewritten, so this is the whole write, and short.
        case writingInPlace(fraction: Double)
        /// A file on another volume is being copied to local disk first.
        case fetching(fraction: Double)
        /// The container is being rewritten into the staging folder;
        /// `fraction` is bytes staged over the original's size.
        case rewriting(fraction: Double)
        /// The rewrite is being copied in beside the original.
        case copyingBack(fraction: Double)

        var fraction: Double {
            switch self {
            case .writingInPlace(let f): return f
            case .fetching(let f): return f * 0.3
            case .rewriting(let f): return 0.3 + f * 0.4
            case .copyingBack(let f): return 0.7 + f * 0.3
            }
        }

        /// How far through the current phase, which is what the text says.
        var phaseFraction: Double {
            switch self {
            case .writingInPlace(let f), .fetching(let f), .rewriting(let f), .copyingBack(let f): return f
            }
        }
    }

    /// Whether `url` sits on a different volume from the staging folder.
    ///
    /// A film on a mounted remote volume is rewritten far faster from a
    /// local copy: AVFoundation's passthrough export reads its source in
    /// small jumps, which over a mount is a round trip each — measured at
    /// 12 MB/s on a volume that streams at 129 MB/s — while one sequential
    /// copy runs at the volume's full speed and the rewrite then runs at
    /// disk speed. The copy back is paid either way.
    nonisolated static func isOnAnotherVolume(_ url: URL) -> Bool {
        let here = FileManager.default.temporaryDirectory
        guard let a = try? url.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier,
              let b = try? here.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier
        else { return false }
        return !a.isEqual(b)
    }

    @concurrent nonisolated static func write(
        _ metadata: MediaMetadata, to url: URL, chapters: [Chapter]? = nil,
        chaptersChanged: Bool = true,
        progress: (@Sendable (WriteProgress) -> Void)? = nil
    ) async throws {
        if chapters != nil, case .unsupported(let reason) = LatheChapters.support(for: url) {
            throw LatheChapters.Failure.unsupported(reason)
        }
        try await withAccess(to: url) {
            if chapters == nil || !chaptersChanged {
                // Lathe says no — with a reason — for anything it cannot
                // prove safe, and the rewrite below takes over; the file is
                // untouched by a refusal.
                progress?(.writingInPlace(fraction: 0))
                do {
                    let result = try await MetadataWriter().write(metadata, inPlaceAt: url, fallback: .refuse)
                    log.notice("wrote tags into \(url.lastPathComponent, privacy: .public) in place: \(result.bytesWritten) bytes")
                    progress?(.writingInPlace(fraction: 1))
                    return
                } catch {
                    log.notice("not writing \(url.lastPathComponent, privacy: .public) in place, rewriting instead: \(describe(error), privacy: .public)")
                }
            }

            // Staged in our OWN temporary directory, not beside the original.
            //
            // A sandboxed app that was handed one file has permission for that
            // file and nothing else — not its folder. The previous version
            // wrote `.sami-tags-<uuid>` as a sibling, which the system refuses
            // with "you don't have permission", and the refusal names the
            // destination rather than the sibling, so it reads as though the
            // chosen file itself were unwritable.
            let staging = FileManager.default.temporaryDirectory
                .appendingPathComponent("sami-tags-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(
                at: staging, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: staging) }

            // The name is kept: MetadataWriter picks its container from the
            // extension, and a staging file called `tmp` would be written as
            // the wrong kind of file or refused outright.
            let sourceSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Double.init) ?? 0

            // The source the writer reads: the file itself, or a local copy
            // of it when it lives on another volume. See `isOnAnotherVolume`.
            var source = url
            if isOnAnotherVolume(url) {
                let fetched = staging.appendingPathComponent("source", isDirectory: true)
                try FileManager.default.createDirectory(at: fetched, withIntermediateDirectories: true)
                source = fetched.appendingPathComponent(url.lastPathComponent)
                try copy(url, to: source) { stage in
                    if case .copyingBack(let f) = stage { progress?(.fetching(fraction: f)) }
                }
            }

            let output = staging.appendingPathComponent("output", isDirectory: true)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            let working = output.appendingPathComponent(url.lastPathComponent)
            // The writer reports nothing while it runs and builds its result
            // under a temporary name it renames at the end, so the output
            // folder as a whole is watched: a passthrough rewrite grows at
            // the pace the source is read, so bytes there over the source's
            // size is a fair fraction.
            let watcher: Task<Void, Never>? = progress.map { report in
                Task.detached {
                    report(.rewriting(fraction: 0))
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(500))
                        guard sourceSize > 0 else { continue }
                        let staged = bytes(in: output)
                        report(.rewriting(fraction: min(staged / sourceSize, 0.99)))
                    }
                }
            }
            do {
                _ = try await MetadataWriter().write(metadata, to: source, writingTo: working)
            } catch {
                watcher?.cancel()
                throw error
            }
            watcher?.cancel()
            progress?(.rewriting(fraction: 1))

            guard let chapters else {
                try install(working, over: url, progress: progress)
                return
            }
            // In a folder of its own so the name — and so the container —
            // stays the original's.
            let chaptered = staging
                .appendingPathComponent("chapters", isDirectory: true)
            try FileManager.default.createDirectory(
                at: chaptered, withIntermediateDirectories: true)
            let final = chaptered.appendingPathComponent(url.lastPathComponent)
            try await LatheChapters.remux(working, to: final, chapters: chapters)
            try install(final, over: url, progress: progress)
        }
    }

    /// Puts the rewritten file where the original was.
    ///
    /// Two strategies, because the sandbox decides which is available and the
    /// difference is not knowable in advance.
    ///
    /// `replaceItemAt` is the one worth having: the original stays in place
    /// until the replacement is ready, the file keeps its identity for
    /// anything holding a reference, and a crash leaves the original intact.
    /// It needs permission to write in the enclosing *directory*, which a
    /// folder grant gives and a single-file grant does not.
    ///
    /// Failing that, the contents are written over the original. That is what
    /// a single-file grant permits, and it is genuinely worse: the write is
    /// not atomic, so a crash partway through leaves a truncated file. It is
    /// still better than refusing to save at all, and it is the only thing
    /// available when someone has picked one file out of a folder.
    private nonisolated static let log = Logger(subsystem: "com.blainemiller.Sami", category: "TagWrite")

    /// Every error in the chain, for the log: the description alone says
    /// "couldn't be saved in the folder" for a dozen different causes.
    nonisolated static func describe(_ error: Error) -> String {
        var parts: [String] = []
        var current: Error? = error
        while let e = current {
            let ns = e as NSError
            parts.append("\(ns.domain)#\(ns.code) \(ns.localizedDescription)")
            current = ns.userInfo[NSUnderlyingErrorKey] as? Error
        }
        return parts.joined(separator: " <- ")
    }

    private nonisolated static func install(
        _ working: URL, over url: URL,
        progress: (@Sendable (WriteProgress) -> Void)? = nil
    ) throws {
        do {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: working)
            log.notice("installed \(url.lastPathComponent, privacy: .public) by replaceItemAt")
            progress?(.copyingBack(fraction: 1))
            return
        } catch {
            log.notice("replaceItemAt failed for \(url.lastPathComponent, privacy: .public): \(describe(error), privacy: .public)")
            if isCrossDevice(error) {
                do {
                    try installBesideAndRename(working, over: url, progress: progress)
                    log.notice("installed \(url.lastPathComponent, privacy: .public) by copy beside and rename")
                } catch {
                    log.error("copy beside and rename failed for \(url.lastPathComponent, privacy: .public): \(describe(error), privacy: .public)")
                    throw error
                }
                return
            }
            guard isPermissionDenied(error) else { throw error }
        }
        // Deliberately NOT `.atomic`: an atomic write stages a sibling in the
        // destination's directory, which is the permission we have just been
        // refused, so it would fail in exactly the same way.
        try Data(contentsOf: working).write(to: url)
    }

    /// The replacement for a file on another volume than the staging folder.
    ///
    /// `replaceItemAt` refuses with "cross-device link" when the rewrite is
    /// staged on the internal disk and the original lives on a mounted
    /// volume — a film on the Enter Space volume, say — rather than copying
    /// it across. So the rewrite is copied in beside the original under a
    /// hidden name and then renamed over it: `rename(2)` replaces in one
    /// step on the destination, and a failure before it leaves the original
    /// untouched with only the hidden copy to remove, which is done here.
    nonisolated static func installBesideAndRename(
        _ working: URL, over url: URL,
        progress: (@Sendable (WriteProgress) -> Void)? = nil
    ) throws {
        let sibling = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).sami-tags")
        try? FileManager.default.removeItem(at: sibling)
        do {
            try copy(working, to: sibling, progress: progress)
            guard rename(sibling.path, url.path) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno),
                              userInfo: [NSFilePathErrorKey: url.path])
            }
        } catch {
            try? FileManager.default.removeItem(at: sibling)
            throw error
        }
    }

    /// The size of every file directly inside `folder`, read fresh.
    private nonisolated static func bytes(in folder: URL) -> Double {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.reduce(0) { sum, name in
            let path = folder.appendingPathComponent(name).path
            let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int64 ?? 0
            return sum + Double(size)
        }
    }

    /// A copy with progress: the system's own copy, watched as the
    /// destination grows.
    ///
    /// Not a hand-rolled chunked copy. One of those worked from a plain
    /// process but on the mounted volume, from the sandbox, the module
    /// answered its writes with "no such file"; `copyItem` has copied films
    /// back onto that volume reliably, so it stays the mechanism. Extended
    /// attributes are stripped from the source first, so a volume that
    /// stores them in a sidecar is not left with a `._` file beside the
    /// film.
    private nonisolated static func copy(
        _ source: URL, to destination: URL,
        progress: (@Sendable (WriteProgress) -> Void)?
    ) throws {
        stripExtendedAttributes(source)
        let total = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Double.init) ?? 0
        progress?(.copyingBack(fraction: 0))
        let watcher: Task<Void, Never>? = progress.map { report in
            Task.detached {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(500))
                    // Asked through FileManager, not the URL: a URL caches
                    // the resource values it has read, so the same URL asked
                    // every half second answered the first size forever.
                    guard total > 0,
                          let size = (try? FileManager.default.attributesOfItem(atPath: destination.path))?[.size] as? Int64
                    else { continue }
                    report(.copyingBack(fraction: min(Double(size) / total, 0.99)))
                }
            }
        }
        defer { watcher?.cancel() }
        try FileManager.default.copyItem(at: source, to: destination)
        progress?(.copyingBack(fraction: 1))
    }

    /// Removes every extended attribute from a file this process wrote.
    private nonisolated static func stripExtendedAttributes(_ url: URL) {
        let path = url.path
        let length = listxattr(path, nil, 0, 0)
        guard length > 0 else { return }
        var buffer = [CChar](repeating: 0, count: length)
        let read = listxattr(path, &buffer, length, 0)
        guard read > 0 else { return }
        var names: [String] = []
        var current: [CChar] = []
        for byte in buffer.prefix(read) {
            if byte == 0 { names.append(String(cString: current + [0])); current.removeAll() } else { current.append(byte) }
        }
        for name in names { removexattr(path, name, 0) }
    }

    private nonisolated static func isCrossDevice(_ error: Error) -> Bool {
        var current: Error? = error
        while let candidate = current {
            let ns = candidate as NSError
            if ns.domain == NSPOSIXErrorDomain && ns.code == Int(EXDEV) { return true }
            current = ns.userInfo[NSUnderlyingErrorKey] as? Error
        }
        return false
    }

    private nonisolated static func isPermissionDenied(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            return ns.code == NSFileWriteNoPermissionError
                || ns.code == NSFileReadNoPermissionError
        }
        if ns.domain == NSPOSIXErrorDomain {
            return ns.code == Int(EPERM) || ns.code == Int(EACCES)
        }
        return false
    }

    /// Holds the security-scoped grant for the length of one piece of work.
    ///
    /// A URL from a file importer or a drop carries permission that has to be
    /// switched on, and switching it on is not free-standing: it lasts until
    /// it is switched off, and the file is unreachable outside that window.
    /// Reading a file at open time and then writing it several minutes later —
    /// which is exactly what a tag editor does — are two separate windows.
    #if DEBUG
    /// Told, for each file operation, whether it began on the main thread.
    /// Tests only — it is how "this does not block the interface" becomes
    /// something a test can fail.
    nonisolated(unsafe) static var accessObserver: ((_ onMainThread: Bool) -> Void)?
    #endif

    @concurrent nonisolated static func withAccess<T>(
        to url: URL, _ body: () async throws -> T
    ) async rethrows -> T {
        #if DEBUG
        accessObserver?(pthread_main_np() != 0)
        #endif
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try await body()
    }

    /// Keeps whatever the file already said, filling only the gaps.
    ///
    /// Field by field rather than "use existing if non-empty" on the whole
    /// value: a file with a title and no artwork should end up with its own
    /// title and the artwork that was just fetched, not one or the other.
    nonisolated static func merge(_ existing: MediaMetadata, over fetched: MediaMetadata) -> MediaMetadata {
        var result = fetched
        if let title = existing.title, !title.isEmpty { result.title = title }
        if let summary = existing.summary, !summary.isEmpty { result.summary = summary }
        if let long = existing.longDescription, !long.isEmpty { result.longDescription = long }
        if !existing.artwork.isEmpty { result.artwork = existing.artwork }
        if let show = existing.show { result.show = show }
        return result
    }
}
