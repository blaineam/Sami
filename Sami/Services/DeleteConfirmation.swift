import Foundation

/// What Sami needs from the Sami Delete Helper (a separate Mac app; see DeleteHelper/).
/// A protocol so the policy below is testable on every platform without a real helper.
nonisolated protocol DeleteHelperTransport: Sendable {
    /// nil when the helper isn't running or doesn't accept this app.
    func ping() async -> (version: Int, accessibilityGranted: Bool)?
    func arm(requestID: String, itemCount: Int, ttl: TimeInterval) async -> Bool
    /// The helper's `ArmOutcome` raw value.
    func disarm(requestID: String) async -> String
}

/// Lets the helper confirm the system's "Allow Sami to delete…" sheet for a deletion Sami
/// is about to request, when the person has turned that on. With the setting off, no helper,
/// or no Accessibility access, nothing changes: the system sheet appears for the person.
nonisolated enum DeleteConfirmation {
    static let defaultsKey = "autoConfirmPhotoDeletions"
    static let protocolVersion = 1
    /// How long the helper keeps watching for the sheet after we arm it.
    static let coverage: TimeInterval = 30

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: defaultsKey) }

    /// Runs `body` (which asks PhotoKit to delete `count` items) with the helper covering it.
    /// The helper is released afterwards even if `body` throws.
    static func cover<T>(
        count: Int,
        enabled: Bool = DeleteConfirmation.isEnabled,
        transport: DeleteHelperTransport? = DeleteConfirmation.defaultTransport,
        _ body: () async throws -> T
    ) async rethrows -> T {
        guard enabled, count > 0, let transport,
              let status = await transport.ping(),
              status.version == protocolVersion, status.accessibilityGranted
        else { return try await body() }

        let requestID = UUID().uuidString
        guard await transport.arm(requestID: requestID, itemCount: count, ttl: coverage) else {
            return try await body()
        }
        do {
            let result = try await body()
            _ = await transport.disarm(requestID: requestID)
            return result
        } catch {
            _ = await transport.disarm(requestID: requestID)
            throw error
        }
    }

    /// The real helper on the Mac; none elsewhere.
    static var defaultTransport: DeleteHelperTransport? {
        #if os(macOS)
        return DeleteHelperXPCTransport.shared
        #else
        return nil
        #endif
    }

    /// Whether the helper is installed, running and allowed to act. Drives whether Settings
    /// offers the switch at all.
    static func helperStatus(transport: DeleteHelperTransport? = DeleteConfirmation.defaultTransport) async -> HelperStatus {
        guard let transport, let status = await transport.ping(), status.version == protocolVersion else {
            return .notInstalled
        }
        return status.accessibilityGranted ? .ready : .needsAccessibility
    }

    enum HelperStatus: Equatable {
        case notInstalled
        case needsAccessibility
        case ready
    }
}

#if os(macOS)
/// Talks to the helper over XPC. The Mach service name carries the app-group prefix so the
/// sandboxed App Store build may look it up. Keep in sync with DeleteHelper/Sources/DeleteGuard/HelperXPC.swift.
@objc protocol SamiDeleteHelperXPC {
    func ping(reply: @escaping (Int, Bool) -> Void)
    func arm(requestID: String, itemCount: Int, ttl: Double, reply: @escaping (Bool, String) -> Void)
    func disarm(requestID: String, reply: @escaping (String) -> Void)
}

nonisolated final class DeleteHelperXPCTransport: DeleteHelperTransport, @unchecked Sendable {
    static let shared = DeleteHelperXPCTransport()
    static let machService = "group.com.blainemiller.ReSpace.uploadledger.sami-delete-helper"
    /// The helper's identity: its bundle ID, signed by this app's Team ID. Mirrors the
    /// requirement the helper applies to Sami (DeleteHelper/Sources/SamiDeleteHelper/main.swift).
    static let helperRequirement =
        "anchor apple generic and identifier \"com.blainemiller.sami.deletehelper\" and certificate leaf[subject.OU] = \"8ZVSPZYSVF\""

    private let lock = NSLock()
    private var connection: NSXPCConnection?

    private func currentConnection() -> NSXPCConnection {
        lock.lock(); defer { lock.unlock() }
        if let connection { return connection }
        let c = NSXPCConnection(machServiceName: Self.machService, options: [])
        c.remoteObjectInterface = NSXPCInterface(with: SamiDeleteHelperXPC.self)
        // Talk only to the real helper. The Mach name alone is not proof: another
        // process could register it first and answer "armed" to every call.
        c.setCodeSigningRequirement(Self.helperRequirement)
        c.invalidationHandler = { [weak self] in self?.reset() }
        c.interruptionHandler = { [weak self] in self?.reset() }
        c.resume()
        connection = c
        return c
    }

    private func reset() {
        lock.lock(); connection = nil; lock.unlock()
    }

    /// One XPC call that always completes: the reply, the error handler or the timeout,
    /// whichever comes first. `fallback` is what a failure looks like.
    private func call<T: Sendable>(
        timeout: TimeInterval = 2,
        fallback: T,
        _ body: (SamiDeleteHelperXPC, @escaping @Sendable (T) -> Void) -> Void
    ) async -> T {
        await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
            let once = OnceBox(continuation)
            let proxy = currentConnection().remoteObjectProxyWithErrorHandler { _ in
                once.resume(fallback)
            } as? SamiDeleteHelperXPC
            guard let proxy else { return once.resume(fallback) }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { once.resume(fallback) }
            body(proxy) { once.resume($0) }
        }
    }

    func ping() async -> (version: Int, accessibilityGranted: Bool)? {
        await call(fallback: nil) { proxy, done in
            proxy.ping { version, ax in done((version, ax)) }
        }
    }

    func arm(requestID: String, itemCount: Int, ttl: TimeInterval) async -> Bool {
        await call(fallback: false) { proxy, done in
            proxy.arm(requestID: requestID, itemCount: itemCount, ttl: ttl) { ok, _ in done(ok) }
        }
    }

    func disarm(requestID: String) async -> String {
        await call(fallback: "unreachable") { proxy, done in
            proxy.disarm(requestID: requestID) { done($0) }
        }
    }
}

/// Resumes a continuation exactly once.
private final class OnceBox<T: Sendable>: @unchecked Sendable {
    private var continuation: CheckedContinuation<T, Never>?
    private let lock = NSLock()
    init(_ continuation: CheckedContinuation<T, Never>) { self.continuation = continuation }
    func resume(_ value: T) {
        lock.lock(); let c = continuation; continuation = nil; lock.unlock()
        c?.resume(returning: value)
    }
}
#endif
