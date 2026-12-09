import Foundation
import DeleteGuard
import os

/// Outcome log at ~/Library/Logs/SamiDeleteHelper.log. Release builds record outcomes
/// only; QA builds also record the text of candidate sheets so wording can be verified.
enum Log {
    private static let logger = Logger(subsystem: "com.blainemiller.sami.deletehelper", category: "helper")
    private static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/SamiDeleteHelper.log")

    static func write(_ line: String) {
        logger.notice("\(line, privacy: .public)")
        let stamped = "\(ISO8601DateFormatter().string(from: Date())) \(line)\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(stamped.utf8))
            try? handle.close()
        } else {
            try? Data(stamped.utf8).write(to: url)
            // Owner-only: the log records which deletions were covered.
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    static func sheet(_ snapshot: SheetSnapshot) {
        #if QA_BUILD
        write("sheet texts=\(snapshot.texts) buttons=\(snapshot.buttonTitles)")
        #endif
    }
}
