//
//  NotificationContentTests.swift
//  SamiTests
//
//  What each notification says. Requests go to NotificationService's
//  recorder instead of the notification center, so nothing is posted and
//  nothing asks for permission.
//

import Foundation
import Testing
import UserNotifications
@testable import Sami

@Suite("Notification content", .serialized)
@MainActor
struct NotificationContentTests {

    /// Runs `body` with every request recorded rather than posted.
    private func recorded(_ body: () async -> Void) async -> [UNNotificationRequest] {
        var requests: [UNNotificationRequest] = []
        NotificationService.recorder = { requests.append($0) }
        defer { NotificationService.recorder = nil }
        await body()
        return requests
    }

    @Test("A finished task names itself, its count and what it saved")
    func taskCompleted() async {
        let requests = await recorded {
            await NotificationService.shared.notifyTaskCompleted(
                taskName: "Holiday", itemsOptimized: 3, spaceSaved: 2_000_000)
            await NotificationService.shared.notifyTaskCompleted(
                taskName: "One", itemsOptimized: 1, spaceSaved: 1_000)
        }
        #expect(requests.count == 2)
        let content = requests[0].content
        #expect(content.title == "✅ Task Completed")
        #expect(content.body == "Holiday optimized 3 items, saving 2 MB")
        #expect(requests[1].content.body.hasPrefix("One optimized 1 item,"))
        #expect(requests[0].trigger == nil, "delivered at once")
        #expect(requests[0].identifier != requests[1].identifier)
    }

    @Test("A failed task says why")
    func taskFailed() async {
        let requests = await recorded {
            await NotificationService.shared.notifyTaskFailed(taskName: "Videos", error: "Disk full")
        }
        #expect(requests.first?.content.title == "⚠️ Task Failed")
        #expect(requests.first?.content.body == "Videos encountered an error: Disk full")
    }

    @Test("A paused task says how far it got")
    func taskPaused() async {
        let requests = await recorded {
            await NotificationService.shared.notifyTaskPaused(taskName: "Archive", itemsProcessed: 4, itemsRemaining: 6)
        }
        #expect(requests.first?.content.title == "⏸️ Task Paused")
        #expect(requests.first?.content.body == "Archive paused after processing 4 items. 6 remaining.")
    }

    @Test("A background run reports what it did while nobody watched")
    func backgroundCompleted() async {
        let requests = await recorded {
            await NotificationService.shared.notifyBackgroundOptimizationCompleted(itemsOptimized: 1, spaceSaved: 5_000_000)
        }
        #expect(requests.first?.content.title == "🌙 Background Optimization Complete")
        #expect(requests.first?.content.body == "Optimized 1 item while you were away, saving 5 MB")
    }

    @Test("Originals ready to delete open the Deletion Queue, and none means no notification")
    func originalsReady() async {
        let requests = await recorded {
            await NotificationService.shared.notifyOriginalsReadyToDelete(count: 0, bytes: 10)
            await NotificationService.shared.notifyOriginalsReadyToDelete(count: 12, bytes: 3_000_000)
        }
        #expect(requests.count == 1)
        let request = requests[0]
        #expect(request.identifier == "sami.originals-ready", "a newer one replaces the last")
        #expect(request.content.title == "Originals Backed Up")
        #expect(request.content.body.contains("12 originals are safely backed up"))
        #expect(request.content.userInfo[NotificationService.actionKey] as? String
                == NotificationService.openDeletionQueueAction)
    }

    @Test("Shortcut jobs: done, with or without where the files went; queued; failed")
    func shortcutJobs() async {
        let requests = await recorded {
            await NotificationService.shared.notifyCompleted(
                jobName: "Job", fileCount: 2, primaryFilename: "clip.mov", destination: "Photos")
            await NotificationService.shared.notifyCompleted(
                jobName: "Job", fileCount: 2, primaryFilename: nil, destination: nil)
            await NotificationService.shared.notifyQueuedFallback(jobName: "Job", reason: "not allowed")
            await NotificationService.shared.notifyFailed(jobName: "Job", reason: "unreadable")
        }
        #expect(requests.map(\.content.title) == [
            "Optimization Complete", "Optimization Complete", "Optimization Queued", "⚠️ Optimization Failed",
        ])
        #expect(requests[0].content.body == "clip.mov optimized — Photos.")
        #expect(requests[1].content.body == "2 files optimized — tap to view.")
        #expect(requests[2].content.body.contains("(not allowed)"))
        #expect(requests[2].content.body.contains("“Job”"))
        #expect(requests[3].content.body == "Job: unreadable")
    }
}
