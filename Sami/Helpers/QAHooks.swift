//
//  QAHooks.swift
//  Sami
//
//  DEBUG-only runtime QA hooks. Shortcuts can't be scripted in the iOS
//  simulator, so this drives the EXACT code path the Optimize Media intent
//  takes for a long conversion — LongEncodePolicy decision, continued-
//  processing registration + submission, and the visible queued fallback —
//  from a launch argument:
//
//      simctl launch booted com.blainemiller.Sami \
//          -SamiQALongOptimize /path/inside/sandbox/clip.mp4
//
//  Watch the trace with:
//      log stream --predicate 'subsystem == "com.blainemiller.Sami"'
//

#if DEBUG

import Foundation
import os

@MainActor
enum SamiQAHooks {
    /// Entry point, called from SamiApp's root `.task` after AppState is up.
    static func runIfRequested() async {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-SamiQALongOptimize"), index + 1 < args.count else {
            return
        }
        let url = URL(fileURLWithPath: args[index + 1])
        guard let data = try? Data(contentsOf: url) else {
            shortcutJobLog.error("QA hook: cannot read fixture at \(url.path, privacy: .public)")
            return
        }
        shortcutJobLog.info("QA hook: driving long-conversion path with \(url.lastPathComponent, privacy: .public) (\(data.count) bytes)")
        do {
            let dialog = try await OptimizeMediaOnTheFlyIntent.handleLongConversion(
                files: [(data: data, filename: url.lastPathComponent, sourceURL: url)],
                settings: SamiIntentServices.loadSettings(),
                predictedSeconds: SamiIntentServices.longConversionThreshold + 60,
                isForeground: true,
                canContinueInForeground: true,
                requestForegroundHop: {}
            )
            shortcutJobLog.info("QA hook: intent dialog — \(String(describing: dialog), privacy: .public)")
        } catch {
            shortcutJobLog.error("QA hook: handleLongConversion threw \(error, privacy: .public)")
        }

        // Bug 2 evidence: a board record exists the instant the app is
        // foregrounded, so the task list renders a live row without the user
        // tapping Run.
        for activity in ShortcutJobActivityBoard.shared.all() {
            shortcutJobLog.info("QA hook: board has job \(activity.jobID, privacy: .public) state=\(activity.state.rawValue, privacy: .public) frac=\(activity.progressFraction) detail=\(activity.detail ?? "-", privacy: .public)")
        }

        await runResumeProbeIfRequested()
    }

    /// Bug 1 evidence (sim): continued-processing is denied in the simulator,
    /// so the real expiration→resume path can't run end-to-end there. This
    /// proves the RESUMABLE CHECKPOINT survives expiration on disk (the part
    /// that replaces the "operation interrupted" death): write the manifest a
    /// real expiration would write, read it back, then clear it like a resume
    /// does. Driven by `-SamiQAResumeProbe`.
    static func runResumeProbeIfRequested() async {
        #if os(iOS)
        guard ProcessInfo.processInfo.arguments.contains("-SamiQAResumeProbe") else { return }
        guard let folder = OneOffShortcutJobFactory.stagingFolder(for: UUID()) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let id = UUID()
        ResumeCheckpoint(jobID: id, jobName: "QA Resume", files: ["b.mov", "c.mov"]).save(to: folder)
        if let loaded = ResumeCheckpoint.load(from: folder) {
            shortcutJobLog.info("QA resume probe: checkpoint round-trip OK — \(loaded.files.count) file(s) survive expiration: \(loaded.files.joined(separator: ", "), privacy: .public)")
        } else {
            shortcutJobLog.error("QA resume probe: checkpoint did NOT persist")
        }
        ResumeCheckpoint.remove(from: folder)
        shortcutJobLog.info("QA resume probe: checkpoint cleared after resume — present=\(ResumeCheckpoint.load(from: folder) != nil)")
        #endif
    }
}

#endif
