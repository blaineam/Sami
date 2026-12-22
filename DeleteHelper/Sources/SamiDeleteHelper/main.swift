import AppKit
import ApplicationServices
import ServiceManagement
import DeleteGuard

/// Apps allowed to arm the helper. The shipping build trusts only Sami, pinned to its
/// Team ID; the QA build (compiled with -DQA_BUILD, never shipped) also trusts the QA host.
private struct AllowedClient {
    let bundleID: String
    let requirement: String
}

private let allowedClients: [AllowedClient] = {
    var list = [AllowedClient(
        bundleID: "com.blainemiller.Sami",
        requirement: "anchor apple generic and identifier \"com.blainemiller.Sami\" and certificate leaf[subject.OU] = \"8ZVSPZYSVF\"")]
    #if QA_BUILD
    list.append(AllowedClient(
        bundleID: "com.blainemiller.sami.deletehelper.qahost",
        requirement: "anchor apple generic and identifier \"com.blainemiller.sami.deletehelper.qahost\""))
    #endif
    return list
}()

private final class HelperService: NSObject, SamiDeleteHelperXPC {
    let appName: String
    let armer: Armer
    let owner: ObjectIdentifier

    init(appName: String, armer: Armer, owner: ObjectIdentifier) {
        self.appName = appName
        self.armer = armer
        self.owner = owner
    }

    func ping(reply: @escaping (Int, Bool) -> Void) {
        reply(samiDeleteHelperProtocolVersion, AXIsProcessTrusted())
    }

    func arm(requestID: String, itemCount: Int, ttl: Double, reply: @escaping (Bool, String) -> Void) {
        DispatchQueue.main.async { [self] in
            guard AXIsProcessTrusted() else { return reply(false, "accessibility-not-granted") }
            guard let request = SheetGuard.clampedRequest(requestID: requestID, appName: appName,
                                                          itemCount: itemCount, ttl: ttl) else {
                return reply(false, "bad-request")
            }
            let (ok, why) = armer.arm(request, owner: owner)
            reply(ok, why)
        }
    }

    func disarm(requestID: String, reply: @escaping (String) -> Void) {
        DispatchQueue.main.async { [self] in
            reply(armer.disarm(requestID).rawValue)
        }
    }
}

private final class HelperDelegate: NSObject, NSApplicationDelegate, NSXPCListenerDelegate {
    private var listener: NSXPCListener?
    private let armer = Armer()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let listener = NSXPCListener(machServiceName: samiDeleteHelperMachService)
        listener.delegate = self
        listener.resume()
        self.listener = listener
        Log.write("helper started, accessibility=\(AXIsProcessTrusted())")
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: connection.processIdentifier),
              let client = allowedClients.first(where: { $0.bundleID == app.bundleIdentifier }),
              let name = app.localizedName else {
            Log.write("refused connection from pid \(connection.processIdentifier)")
            return false
        }
        // The system verifies this against the connecting process's signature, so a
        // process that merely claims Sami's bundle ID is turned away.
        connection.setCodeSigningRequirement(client.requirement)
        connection.exportedInterface = NSXPCInterface(with: SamiDeleteHelperXPC.self)
        let owner = ObjectIdentifier(connection)
        connection.exportedObject = HelperService(appName: name, armer: armer, owner: owner)
        connection.invalidationHandler = { [armer] in
            DispatchQueue.main.async { armer.connectionDropped(owner) }
        }
        connection.resume()
        return true
    }
}

/// The macOS 27.3+ option that asks for control of one app instead of the entire Mac; nil on
/// earlier systems. Looked up at run time so the helper still builds with older SDKs.
private func targetAppOption() -> String? {
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "kAXTrustedCheckOptionTargetBundleIdentifier")
    else { return nil }
    return symbol.assumingMemoryBound(to: CFString.self).pointee as String
}

/// Opened by a person (not started by launchd): register the background agent, ask for
/// Accessibility, explain what this does, and quit. The agent does the real work.
private func runSetup() {
    let agent = SMAppService.agent(plistName: "com.blainemiller.sami.deletehelper.plist")
    var notes: [String] = []
    do {
        if agent.status != .enabled { try agent.register() }
        notes.append(agent.status == .requiresApproval
            ? "Approve “Sami Delete Helper” in System Settings → General → Login Items & Extensions."
            : "Background helper is registered.")
    } catch {
        notes.append("Couldn't register the background helper: \(error.localizedDescription)")
    }
    var options: [String: Any] = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
    let oneAppOption = targetAppOption()
    if let oneAppOption, let owner = Bundle(path: SheetGuard.ownerPath)?.bundleIdentifier {
        // The helper only ever reads and presses UserNotificationCenter's sheet.
        options[oneAppOption] = owner
    }
    let trusted = AXIsProcessTrustedWithOptions(options as CFDictionary)
    if trusted {
        notes.append(oneAppOption == nil ? "Accessibility access is granted." : "Access to the system’s delete prompt is granted.")
    } else if oneAppOption != nil {
        notes.append("""
            In System Settings → Privacy & Security → System & App Protection Override, add “Sami Delete Helper”, \
            pick Choose Apps, and add only UserNotificationCenter (press ⇧⌘G in the file picker and enter \
            \(SheetGuard.ownerPath)). It doesn’t need control of your entire Mac.
            """)
    } else {
        notes.append("Turn on Accessibility access for “Sami Delete Helper” in System Settings → Privacy & Security.")
    }

    NSApplication.shared.setActivationPolicy(.regular)
    NSApplication.shared.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.messageText = "Sami Delete Helper"
    alert.informativeText = """
        When you turn on “Confirm deletions automatically” in Sami, this helper presses Delete \
        on the system’s “Allow Sami to delete…” prompt, for deletions Sami has just asked for. \
        It does nothing for any other prompt.

        \(notes.joined(separator: "\n"))
        """
    alert.addButton(withTitle: "Done")
    alert.runModal()
}

let isAgent = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == "com.blainemiller.sami.deletehelper"
if isAgent {
    let application = NSApplication.shared
    let delegate = HelperDelegate()
    application.delegate = delegate
    application.setActivationPolicy(.accessory)
    application.run()
} else {
    runSetup()
}
