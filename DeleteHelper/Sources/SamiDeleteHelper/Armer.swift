import AppKit
import ApplicationServices
import DeleteGuard

/// Holds at most one armed request and watches for its sheet. Presses Delete at most
/// once per request, then only observes. Main-thread only.
final class Armer {
    private struct State {
        var request: ArmedRequest
        var owner: ObjectIdentifier
        var pressedAt: Date?
        var pressedWindow: AXUIElement?
        var outcome: ArmOutcome?
        var rejection: Rejection?
        var timer: Timer?
    }

    private var state: State?
    private let stuckAfter: TimeInterval = 3
    private var ticks = 0

    /// Arms `request` for the connection `owner`. A live request from another
    /// connection blocks it.
    func arm(_ request: ArmedRequest, owner: ObjectIdentifier) -> (Bool, String) {
        if let current = state, current.outcome == nil, Date() < current.request.deadline,
           current.request.requestID != request.requestID {
            return (false, "busy")
        }
        state?.timer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in self?.tick() }
        state = State(request: request, owner: owner, timer: timer)
        Log.write("armed id=\(request.requestID) app=\(request.appName) items=\(request.itemCount)")
        return (true, "armed")
    }

    /// Ends `requestID` and returns what happened. Unknown ids report `not-seen`.
    func disarm(_ requestID: String) -> ArmOutcome {
        guard var s = state, s.request.requestID == requestID else { return .notSeen }
        let outcome = resolve(&s)
        s.timer?.invalidate()
        state = nil
        Log.write("disarmed id=\(requestID) outcome=\(outcome.rawValue)")
        return outcome
    }

    /// A client went away: stop covering its request.
    func connectionDropped(_ owner: ObjectIdentifier) {
        guard let s = state, s.owner == owner else { return }
        s.timer?.invalidate()
        state = nil
        Log.write("connection dropped, disarmed id=\(s.request.requestID)")
    }

    // MARK: - Watching

    private func tick() {
        guard var s = state else { return }
        defer { state = s }
        if s.outcome != nil { s.timer?.invalidate(); return }

        let sheets = AXSheetReader.readSheets()
        #if QA_BUILD
        // Once a second: what the helper can actually see, so "not-seen" is explainable.
        ticks += 1
        if ticks % 20 == 1 {
            Log.write("debug sheets=\(sheets.count) trusted=\(AXIsProcessTrusted()) texts=\(sheets.map(\.snapshot.texts))")
        }
        #endif

        if let pressedAt = s.pressedAt {
            // Watch the very window we pressed, not "any sheet for this app": an older sheet
            // left on screen must not make a successful press look stuck.
            let stillThere = s.pressedWindow.map { w in sheets.contains { CFEqual($0.window, w) } } ?? false
            if !stillThere {
                s.outcome = .confirmed
            } else if Date().timeIntervalSince(pressedAt) > stuckAfter {
                s.outcome = .pressedStuck
            }
            if s.outcome != nil { s.timer?.invalidate() }
            return
        }

        let ours = sheets.filter { isOurs($0, s.request) }
        if !ours.isEmpty {
            ours.forEach { Log.sheet($0.snapshot) }
            switch SheetGuard.selectPressable(ours.map(\.snapshot), for: s.request) {
            case .success(let index):
                let sheet = ours[index]
                if let button = sheet.deleteButton, AXSheetReader.press(button) {
                    s.pressedAt = Date()
                    s.pressedWindow = sheet.window
                    Log.write("pressed id=\(s.request.requestID)")
                    return
                }
            case .failure(let reason):
                if s.rejection != reason { Log.write("rejected id=\(s.request.requestID) reason=\(reason)") }
                s.rejection = reason
                #if QA_BUILD
                // QA only: answer "Don't Allow" so a refused sheet doesn't stay on screen and
                // confuse the next scenario. Shipping builds always leave it for the person.
                if s.request.appName == "SamiDeleteQAHost" {
                    ours.compactMap(\.dontAllowButton).forEach { _ = AXSheetReader.press($0) }
                }
                #endif
            }
        }
        if Date() >= s.request.deadline {
            s.outcome = s.rejection != nil ? .rejected : .expired
            s.timer?.invalidate()
        }
    }

    /// A system dialog that mentions this app and a delete. Which of them to press is
    /// `SheetGuard.selectPressable`; this only narrows the candidates.
    private func isOurs(_ sheet: LiveSheet, _ request: ArmedRequest) -> Bool {
        let name = SheetGuard.normalize(request.appName)
        return sheet.snapshot.windowSubrole == "AXSystemDialog" && sheet.snapshot.texts.contains {
            SheetGuard.normalize($0).hasPrefix("Allow \"\(name)\" to delete")
        }
    }

    private func resolve(_ s: inout State) -> ArmOutcome {
        if let outcome = s.outcome { return outcome }
        if s.pressedAt != nil {
            let still = s.pressedWindow.map { w in AXSheetReader.readSheets().contains { CFEqual($0.window, w) } } ?? false
            return still ? .pressedStuck : .confirmed
        }
        if s.rejection != nil { return .rejected }
        return Date() >= s.request.deadline ? .expired : .notSeen
    }
}
