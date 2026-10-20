import AppKit
import ApplicationServices
import DeleteGuard

/// One system dialog window read from UserNotificationCenter's Accessibility tree.
struct LiveSheet {
    let window: AXUIElement
    let snapshot: SheetSnapshot
    let deleteButton: AXUIElement?
    let dontAllowButton: AXUIElement?
}

enum AXSheetReader {
    /// The single running UserNotificationCenter, identified by its bundle path, not its name.
    static func systemDialogProcess() -> pid_t? {
        let matches = NSWorkspace.shared.runningApplications.filter {
            $0.bundleURL?.path == SheetGuard.ownerPath
        }
        return matches.count == 1 ? matches[0].processIdentifier : nil
    }

    static func readSheets() -> [LiveSheet] {
        guard let pid = systemDialogProcess() else { return [] }
        let app = AXUIElementCreateApplication(pid)
        return children(app).compactMap { window -> LiveSheet? in
            guard string(window, kAXRoleAttribute) == "AXWindow" else { return nil }
            var texts: [AXUIElement] = [], buttons: [AXUIElement] = []
            collect(window, role: "AXStaticText", into: &texts)
            collect(window, role: "AXButton", into: &buttons)
            let titles = buttons.map { string($0, kAXTitleAttribute) ?? "" }
            let snapshot = SheetSnapshot(
                ownerBundlePath: SheetGuard.ownerPath,
                windowRole: string(window, kAXRoleAttribute) ?? "",
                windowSubrole: string(window, kAXSubroleAttribute) ?? "",
                windowDescription: string(window, kAXDescriptionAttribute) ?? "",
                texts: texts.compactMap { string($0, kAXValueAttribute) },
                buttonTitles: titles)
            let delete = zip(buttons, titles).first { SheetGuard.normalize($0.1) == "Delete" }?.0
            let dontAllow = zip(buttons, titles).first { SheetGuard.normalize($0.1) == "Don't Allow" }?.0
            return LiveSheet(window: window, snapshot: snapshot, deleteButton: delete, dontAllowButton: dontAllow)
        }
    }

    /// Presses the button once. True when the system accepted the action.
    static func press(_ button: AXUIElement) -> Bool {
        AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }

    // MARK: - Accessibility plumbing

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else { return [] }
        return (value as? [AXUIElement]) ?? []
    }

    private static func collect(_ element: AXUIElement, role: String, into out: inout [AXUIElement], depth: Int = 0) {
        guard depth < 8 else { return }
        if string(element, kAXRoleAttribute) == role { out.append(element) }
        for child in children(element) { collect(child, role: role, into: &out, depth: depth + 1) }
    }
}
