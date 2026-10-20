// QA-only stand-in for Sami. Never shipped.
//
// One scenario per launch, driven by Scripts/qa-vm.sh. It creates throwaway 2x2 PNG photos in
// the VM's own Photos library, arms the helper over XPC the way Sami does, asks PhotoKit to
// delete them from THIS process (a deletion sheet is only raised for a foreground app that
// asks itself), and records what the helper did. A sheet the helper refuses stays on screen,
// so the process simply exits afterwards, which takes the sheet with it.
//
//   SamiDeleteQAHost --scenario pos --count N --out <file> --ids <file>
//   SamiDeleteQAHost --scenario wrongcount|idle|cleanup --out <file> --ids <file>
import AppKit
import DeleteGuard
import Photos

let args = CommandLine.arguments
func value(after flag: String) -> String? {
    args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
}

let outURL = URL(fileURLWithPath: value(after: "--out") ?? "/tmp/sami-delete-qa.log")
let idsURL = URL(fileURLWithPath: value(after: "--ids") ?? "/tmp/sami-delete-qa.ids")

func record(_ line: String) {
    let data = Data((line + "\n").utf8)
    if let h = try? FileHandle(forWritingTo: outURL) {
        h.seekToEndOfFile(); h.write(data); try? h.close()
    } else { try? data.write(to: outURL) }
}
func check(_ ok: Bool, _ what: String) { record("\(ok ? "PASS" : "FAIL") \(what)") }

// MARK: - Photos

func makePNG(seed: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    for x in 0..<2 { for y in 0..<2 {
        rep.setColor(NSColor(calibratedRed: CGFloat((seed * 37 + x * 90) % 255) / 255,
                             green: CGFloat((seed * 91 + y * 70) % 255) / 255, blue: 0.5, alpha: 1), atX: x, y: y)
    } }
    return rep.representation(using: .png, properties: [:])!
}

func createAssets(_ count: Int) async throws -> [String] {
    var ids: [String] = []
    let seed = Int(Date().timeIntervalSince1970) % 1000
    try await PHPhotoLibrary.shared().performChanges {
        for i in 0..<count {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("qa-\(seed)-\(i).png")
            try? makePNG(seed: seed * 100 + i).write(to: tmp)
            if let id = PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: tmp)?
                .placeholderForCreatedAsset?.localIdentifier { ids.append(id) }
        }
    }
    let line = ids.joined(separator: "\n") + "\n"
    if let h = try? FileHandle(forWritingTo: idsURL) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
    else { try? Data(line.utf8).write(to: idsURL) }
    return ids
}

func existing(_ ids: [String]) -> Int { PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).count }

// MARK: - XPC

final class Helper {
    let connection = NSXPCConnection(machServiceName: samiDeleteHelperMachService, options: [])
    init() {
        connection.remoteObjectInterface = NSXPCInterface(with: SamiDeleteHelperXPC.self)
        connection.resume()
    }
    private func call<T>(_ fallback: T, _ body: (SamiDeleteHelperXPC, @escaping (T) -> Void) -> Void) async -> T {
        await withCheckedContinuation { c in
            let box = Once(c)
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ _ in box.resume(fallback) }) as? SamiDeleteHelperXPC
            else { return box.resume(fallback) }
            body(proxy) { box.resume($0) }
        }
    }
    func ping() async -> (Int, Bool)? {
        await call(nil) { p, done in p.ping { done(($0, $1)) } }
    }
    func arm(_ id: String, count: Int, ttl: Double) async -> (Bool, String) {
        await call((false, "xpc-failed")) { p, done in p.arm(requestID: id, itemCount: count, ttl: ttl) { done(($0, $1)) } }
    }
    func disarm(_ id: String) async -> String {
        await call("xpc-failed") { p, done in p.disarm(requestID: id) { done($0) } }
    }
}

final class Once<T> {
    private var continuation: CheckedContinuation<T, Never>?
    private let lock = NSLock()
    init(_ c: CheckedContinuation<T, Never>) { continuation = c }
    func resume(_ v: T) {
        lock.lock(); let c = continuation; continuation = nil; lock.unlock()
        c?.resume(returning: v)
    }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock(); private var v = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return v }
    func set() { lock.lock(); v = true; lock.unlock() }
}

// MARK: - One deletion attempt

/// Arms the helper for `armCount`, asks PhotoKit to delete `ids` from this process, waits up to
/// `wait` seconds, and returns the helper's outcome. A deletion still pending at the deadline
/// (a refused sheet) is abandoned; the caller exits the process.
func attempt(helper: Helper, ids: [String], armCount: Int, tag: String, wait: TimeInterval) async -> (outcome: String, completed: Bool) {
    let id = "qa-\(tag)-\(UUID().uuidString.prefix(6))"
    let (armed, why) = await helper.arm(id, count: armCount, ttl: wait + 5)
    guard armed else { return ("arm-refused:\(why)", false) }
    let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
    var list: [PHAsset] = []
    assets.enumerateObjects { a, _, _ in list.append(a) }
    let done = Flag()
    Task {
        try? await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.deleteAssets(list as NSFastEnumeration) }
        done.set()
    }
    let deadline = Date().addingTimeInterval(wait)
    while !done.isSet && Date() < deadline { try? await Task.sleep(nanoseconds: 100_000_000) }
    // Let the helper finish observing the sheet going away before asking for its verdict.
    if done.isSet { try? await Task.sleep(nanoseconds: 300_000_000) }
    return (await helper.disarm(id), done.isSet)
}

// MARK: - Scenarios

func runScenario() async {
    let scenario = value(after: "--scenario") ?? ""
    guard await PHPhotoLibrary.requestAuthorization(for: .readWrite) == .authorized else {
        record("FAIL photos authorization"); exit(2)
    }
    let helper = Helper()
    guard let (version, ax) = await helper.ping() else {
        record("FAIL helper unreachable over XPC (is it running, and does it allow this client?)"); exit(4)
    }
    if scenario == "pos", value(after: "--count") == "1" {
        record("helper protocol=\(version) accessibility=\(ax)")
        check(version == samiDeleteHelperProtocolVersion, "protocol version matches")
        check(ax, "helper has Accessibility")
    }
    guard ax else { exit(5) }

    switch scenario {
    case "pos":
        let n = Int(value(after: "--count") ?? "1") ?? 1
        guard let ids = try? await createAssets(n), ids.count == n else { check(false, "create \(n) photos"); exit(0) }
        let (outcome, completed) = await attempt(helper: helper, ids: ids, armCount: n, tag: "pos\(n)", wait: 12)
        let left = existing(ids)
        record("RESULT positive n=\(n) outcome=\(outcome) completed=\(completed) remaining=\(left)")
        // Singular and "N photos" are both verified wording, so every count must be confirmed.
        check(outcome == "confirmed" && left == 0, "n=\(n) confirmed and all photos deleted (outcome=\(outcome), remaining=\(left))")
    case "wrongcount":
        guard let ids = try? await createAssets(1) else { check(false, "create photo"); exit(0) }
        let (outcome, _) = await attempt(helper: helper, ids: ids, armCount: 2, tag: "wrongcount", wait: 8)
        let left = existing(ids)
        check(outcome == "rejected" && left == 1, "wrong count refused, photo kept (outcome=\(outcome), remaining=\(left))")
    case "idle":
        let id = "qa-idle"
        _ = await helper.arm(id, count: 1, ttl: 2)
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        let outcome = await helper.disarm(id)
        check(outcome == "expired", "armed with no sheet expires (outcome=\(outcome))")
    case "cleanup":
        let all = ((try? String(contentsOf: idsURL, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        for id in all where existing([id]) == 1 {
            let (outcome, _) = await attempt(helper: helper, ids: [id], armCount: 1, tag: "cleanup", wait: 10)
            if outcome != "confirmed" { record("note cleanup of one photo ended \(outcome)") }
        }
        let remaining = all.filter { existing([$0]) == 1 }
        record("cleanup left \(remaining.count) of \(all.count) QA photos")
    default:
        record("FAIL unknown scenario '\(scenario)'")
    }
    exit(0)
}

// A deletion confirmation is only raised for a foreground app that asks for it itself.
NSApplication.shared.setActivationPolicy(.regular)
NSApplication.shared.activate(ignoringOtherApps: true)
Task { await runScenario() }
NSApplication.shared.run()
