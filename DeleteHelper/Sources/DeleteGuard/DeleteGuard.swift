import Foundation

/// Everything the helper knows about one on-screen window, read from the
/// Accessibility tree. A plain value so the decision below is testable without a UI.
public struct SheetSnapshot: Equatable, Sendable {
    public var ownerBundlePath: String
    public var windowRole: String
    public var windowSubrole: String
    public var windowDescription: String
    public var texts: [String]
    public var buttonTitles: [String]

    public init(ownerBundlePath: String, windowRole: String, windowSubrole: String,
                windowDescription: String, texts: [String], buttonTitles: [String]) {
        self.ownerBundlePath = ownerBundlePath
        self.windowRole = windowRole
        self.windowSubrole = windowSubrole
        self.windowDescription = windowDescription
        self.texts = texts
        self.buttonTitles = buttonTitles
    }
}

/// One deletion the app has asked the helper to cover.
public struct ArmedRequest: Equatable, Sendable {
    public let requestID: String
    /// Display name the system puts in the sheet title, taken from the verified
    /// peer's bundle, never from the arm call itself.
    public let appName: String
    public let itemCount: Int
    public let deadline: Date

    public init(requestID: String, appName: String, itemCount: Int, deadline: Date) {
        self.requestID = requestID
        self.appName = appName
        self.itemCount = itemCount
        self.deadline = deadline
    }
}

public enum Rejection: Error, Equatable, Sendable {
    case expired
    case notSystemDialog
    case wrongOwner
    case titleMismatch
    /// The sheet's wording isn't one we have verified. Fail closed.
    case unknownWording
    case countMismatch(found: Int, expected: Int)
    case buttonsMismatch
    /// More than one sheet would qualify, so which one belongs to this request is unclear.
    case ambiguous
}

public enum Decision: Equatable, Sendable {
    case press
    case reject(Rejection)
}

public enum SheetGuard {
    public static let ownerPath = "/System/Library/CoreServices/UserNotificationCenter.app"
    public static let maxTTL: TimeInterval = 60
    public static let maxItems = 10_000

    /// Whether `snapshot` is the sheet PhotoKit raised for `request`, and so safe to confirm.
    /// Every check must pass; anything unfamiliar is a rejection, which leaves the sheet
    /// for the person to answer.
    public static func evaluate(_ snapshot: SheetSnapshot, for request: ArmedRequest, now: Date = Date()) -> Decision {
        guard now < request.deadline else { return .reject(.expired) }
        guard snapshot.ownerBundlePath == ownerPath else { return .reject(.wrongOwner) }
        guard snapshot.windowRole == "AXWindow",
              snapshot.windowSubrole == "AXSystemDialog",
              snapshot.windowDescription == "alert" else { return .reject(.notSystemDialog) }

        let normalizedButtons = Set(snapshot.buttonTitles.map(normalize))
        guard snapshot.buttonTitles.count == 2,
              normalizedButtons == ["Delete", "Don't Allow"] else { return .reject(.buttonsMismatch) }

        let name = normalize(request.appName)
        let named = snapshot.texts.map(normalize).filter { $0.hasPrefix("Allow \"\(name)\" to delete") }
        guard let title = named.first, named.count == 1 else { return .reject(.titleMismatch) }

        switch parseCount(title: title, appName: name) {
        case nil: return .reject(.unknownWording)
        case let found? where found != request.itemCount:
            return .reject(.countMismatch(found: found, expected: request.itemCount))
        default: return .press
        }
    }

    /// Items named by the sheet title, or nil for wording we haven't verified.
    /// Verified on macOS 27.0.1 (captured by the VM suite): "…to delete this photo?" and
    /// "…to delete N photos?". Other nouns (videos, items) fail closed until captured.
    public static func parseCount(title: String, appName: String) -> Int? {
        let prefix = "Allow \"\(appName)\" to delete "
        guard title.hasPrefix(prefix), title.hasSuffix("?") else { return nil }
        let rest = String(title.dropFirst(prefix.count).dropLast())
        if ["this photo", "this video", "this item"].contains(rest) { return 1 }
        for noun in verifiedPluralNouns where rest.hasSuffix(" \(noun)") {
            if let n = Int(rest.dropLast(noun.count + 1)), n > 1 { return n }
        }
        return nil
    }

    /// Plural nouns confirmed by the VM suite. Anything else falls back to the manual prompt.
    nonisolated(unsafe) public static var verifiedPluralNouns: [String] = ["photos"]

    /// Which of several on-screen sheets to press: exactly one must qualify. Returns its index,
    /// or the reason nothing should be pressed. A sheet left over from an earlier request, or a
    /// second request racing this one, makes the choice ambiguous, and the answer is no.
    public static func selectPressable(_ snapshots: [SheetSnapshot], for request: ArmedRequest,
                                       now: Date = Date()) -> Result<Int, Rejection> {
        var pressable: [Int] = []
        var lastRejection: Rejection?
        for (i, snapshot) in snapshots.enumerated() {
            switch evaluate(snapshot, for: request, now: now) {
            case .press: pressable.append(i)
            case .reject(let why): lastRejection = why
            }
        }
        if pressable.count == 1 { return .success(pressable[0]) }
        if pressable.count > 1 { return .failure(.ambiguous) }
        return .failure(lastRejection ?? .notSystemDialog)
    }

    /// Curly quotes and apostrophes folded to straight ones, edges trimmed.
    public static func normalize(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{201C}", with: "\"")
            .replacingOccurrences(of: "\u{201D}", with: "\"")
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Clamp what a client asks for to sane bounds. Nil means refuse to arm.
    public static func clampedRequest(requestID: String, appName: String, itemCount: Int,
                                      ttl: TimeInterval, now: Date = Date()) -> ArmedRequest? {
        guard !requestID.isEmpty, !appName.isEmpty, (1...maxItems).contains(itemCount), ttl > 0 else { return nil }
        return ArmedRequest(requestID: requestID, appName: appName, itemCount: itemCount,
                            deadline: now.addingTimeInterval(min(ttl, maxTTL)))
    }
}

/// What happened to one armed request, reported to the app when it disarms.
public enum ArmOutcome: String, Sendable {
    /// Pressed Delete and the sheet went away.
    case confirmed
    /// Pressed Delete but the sheet stayed up. It is left for the person.
    case pressedStuck = "pressed-stuck"
    /// Never saw a matching sheet.
    case notSeen = "not-seen"
    case expired
    /// A sheet appeared but failed a check. Nothing was pressed.
    case rejected
}
