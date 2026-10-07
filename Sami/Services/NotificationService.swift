import Foundation
import UserNotifications

/// Service for managing local notifications
@MainActor
final class NotificationService {
    static let shared = NotificationService()

    private init() {}

    // MARK: - Permission

    /// Request notification permission from the user
    func requestPermission() async -> Bool {
        // App Store screenshots: never ask. A consent dialog lands on top of
        // whatever is being captured, and the capture cannot dismiss it.
        guard !SamiDeterministic.isActive else { return false }
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            #if DEBUG
            print("📬 Notification permission: \(granted ? "granted" : "denied")")
            #endif
            return granted
        } catch {
            #if DEBUG
            print("❌ Failed to request notification permission: \(error)")
            #endif
            return false
        }
    }

    /// One way out for every notification this service posts.
    ///
    /// Posting is what asks for permission the first time, so a capture that
    /// never asks has to go through one place — see `requestPermission()`.
    private static func deliver(_ request: UNNotificationRequest) async throws {
        if let recorder {
            recorder(request)
            return
        }
        guard !SamiDeterministic.isActive else { return }
        try await UNUserNotificationCenter.current().add(request)
    }

    /// Where requests go instead of the notification center, for tests that
    /// read what would have been posted. Nil in the app.
    static var recorder: ((UNNotificationRequest) -> Void)?

    /// Check current notification authorization status
    func checkAuthorizationStatus() async -> UNAuthorizationStatus {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return settings.authorizationStatus
    }

    // MARK: - Task Completion Notifications

    /// Send notification when a task completes successfully
    func notifyTaskCompleted(
        taskName: String,
        itemsOptimized: Int,
        spaceSaved: Int64
    ) async {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "✅ Task Completed")
        content.body = String(localized: "\(taskName) optimized \(itemsOptimized) item\(itemsOptimized == 1 ? "" : "s"), saving \(formatBytes(spaceSaved))")
        content.sound = .default
        content.badge = 0

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil // Deliver immediately
        )

        do {
            try await Self.deliver(request)
            #if DEBUG
            print("📬 Sent task completion notification")
            #endif
        } catch {
            #if DEBUG
            print("❌ Failed to send notification: \(error)")
            #endif
        }
    }

    /// Send notification when a task fails
    func notifyTaskFailed(
        taskName: String,
        error: String
    ) async {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "⚠️ Task Failed")
        content.body = String(localized: "\(taskName) encountered an error: \(error)")
        content.sound = .default
        content.badge = 0

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )

        do {
            try await Self.deliver(request)
            #if DEBUG
            print("📬 Sent task failure notification")
            #endif
        } catch {
            #if DEBUG
            print("❌ Failed to send notification: \(error)")
            #endif
        }
    }

    /// Send notification when a task is paused due to user interaction
    func notifyTaskPaused(taskName: String, itemsProcessed: Int, itemsRemaining: Int) async {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "⏸️ Task Paused")
        content.body = String(localized: "\(taskName) paused after processing \(itemsProcessed) item\(itemsProcessed == 1 ? "" : "s"). \(itemsRemaining) remaining.")
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )

        do {
            try await Self.deliver(request)
            #if DEBUG
            print("📬 Sent task paused notification")
            #endif
        } catch {
            #if DEBUG
            print("❌ Failed to send notification: \(error)")
            #endif
        }
    }

    // MARK: - Background Task Notifications

    /// Send notification when background optimization completes
    func notifyBackgroundOptimizationCompleted(itemsOptimized: Int, spaceSaved: Int64) async {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "🌙 Background Optimization Complete")
        content.body = String(localized: "Optimized \(itemsOptimized) item\(itemsOptimized == 1 ? "" : "s") while you were away, saving \(formatBytes(spaceSaved))")
        content.sound = .default
        content.badge = 0

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )

        do {
            try await Self.deliver(request)
            #if DEBUG
            print("📬 Sent background optimization notification")
            #endif
        } catch {
            #if DEBUG
            print("❌ Failed to send notification: \(error)")
            #endif
        }
    }

    // MARK: - Originals Ready to Delete

    /// The `userInfo` key and value a tap is routed by.
    nonisolated static let actionKey = "sami.action"
    nonisolated static let openDeletionQueueAction = "deletionQueue"

    /// Originals were backed up and verified while nobody was there to answer
    /// the system's delete prompt. Tapping opens the Deletion Queue, where one
    /// button deletes them.
    func notifyOriginalsReadyToDelete(count: Int, bytes: Int64) async {
        guard count > 0 else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Originals Backed Up")
        content.body = String(localized: "\(count) originals are safely backed up and verified. Open Sami to delete them from your library and free \(formatBytes(bytes)).")
        content.sound = .default
        content.userInfo = [Self.actionKey: Self.openDeletionQueueAction]

        let request = UNNotificationRequest(
            identifier: "sami.originals-ready",
            content: content,
            trigger: nil
        )
        try? await Self.deliver(request)
    }

    // MARK: - Helpers

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Remove all pending notifications
    func removeAllPendingNotifications() {
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
    }

    /// Remove all delivered notifications
    func removeAllDeliveredNotifications() {
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    }
}

// MARK: - Shortcut continued-processing notifications

/// Completion/failure notifications for shortcut-initiated continued-
/// processing optimizations (the long-video Optimize Media path). Tapping
/// the notification opens Sami, where the job is listed with its result.
extension NotificationService: ShortcutOptimizationNotifying {
    func notifyCompleted(jobName: String, fileCount: Int, primaryFilename: String?, destination: String?) async {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Optimization Complete")
        let what = primaryFilename ?? String(localized: "\(fileCount) files")
        if let destination, !destination.isEmpty {
            content.body = String(localized: "\(what) optimized — \(destination).")
        } else {
            content.body = String(localized: "\(what) optimized — tap to view.")
        }
        content.sound = .default
        content.badge = 0

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil // Deliver immediately
        )
        try? await Self.deliver(request)
    }

    /// Fired when the continued-processing submission was refused and the
    /// work fell back to the queued path (QA round 2, bug 1 — the failure
    /// used to be completely silent).
    func notifyQueuedFallback(jobName: String, reason: String) async {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Optimization Queued")
        content.body = String(localized: "Couldn't start in the background (\(reason)). “\(jobName)” runs in Sami instead — open Sami to see its progress.")
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        try? await Self.deliver(request)
    }

    func notifyFailed(jobName: String, reason: String) async {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "⚠️ Optimization Failed")
        content.body = String(localized: "\(jobName): \(reason)")
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        try? await Self.deliver(request)
    }
}

// MARK: - Taps

/// Routes notification taps to the screen they are about.
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = NotificationRouter()

    /// Set at launch; a tap that arrives before it is set opens Sami and no more.
    @MainActor weak var appState: AppState?

    @MainActor
    func install(appState: AppState) {
        self.appState = appState
        UNUserNotificationCenter.current().delegate = self
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let action = response.notification.request.content.userInfo[NotificationService.actionKey] as? String
        guard action == NotificationService.openDeletionQueueAction else { return }
        await MainActor.run {
            appState?.showDeletionQueueRequest = true
        }
    }

    /// Shown while Sami is open too — a scheduled run can finish then.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }
}
