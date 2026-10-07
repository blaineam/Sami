import Foundation

/// A screen the task list opens by itself once it is on screen.
///
/// Two callers ask for one: the App Store screenshot capture
/// (`-SamiScreenshotScene`) and, in DEBUG builds, the UI tests
/// (`-UITestOpen`). One mapping, so the two can never open a screen
/// differently.
enum LaunchRoute: String, CaseIterable, Sendable {
    /// The first task's preview.
    case preview
    case tags
    case quickTask
    case livePhotos
    /// The first task's editor.
    case editFirstTask
    case history
    case statistics
    case flashPlayer
    case backups
    case settings
    case deletionQueue
    case newTask
    case error

    /// The screenshot capture's scene names. `welcome` and `tasks` are the
    /// main screen itself, so they open nothing.
    nonisolated static func screenshot(scene: String) -> LaunchRoute? {
        switch scene {
        case "preview", "compare": return .preview
        case "tags": return .tags
        case "convert": return .quickTask
        case "live-photos": return .livePhotos
        case "automation": return .editFirstTask
        case "history": return .history
        case "statistics": return .statistics
        default: return nil
        }
    }

    /// A UI test's `-UITestOpen` names.
    nonisolated static func uiTest(name: String) -> LaunchRoute? {
        switch name {
        case "preview": return .preview
        case "tags": return .tags
        case "quick": return .quickTask
        case "live": return .livePhotos
        case "edit": return .editFirstTask
        case "history": return .history
        case "statistics": return .statistics
        case "swf": return .flashPlayer
        case "backups": return .backups
        case "settings": return .settings
        case "deletionQueue": return .deletionQueue
        case "new": return .newTask
        case "error": return .error
        default: return nil
        }
    }

    /// The route this launch asked for, if any.
    static var requested: LaunchRoute? {
        if SamiScreenshotMode.isActive {
            return screenshot(scene: SamiScreenshotMode.scene)
        }
        #if DEBUG
        if SamiUITestMode.isActive, let name = SamiUITestMode.openRoute {
            return uiTest(name: name)
        }
        #endif
        return nil
    }
}
