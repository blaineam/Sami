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
    }
}

#endif
