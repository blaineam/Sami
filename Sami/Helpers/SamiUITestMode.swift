//
//  SamiUITestMode.swift
//  Sami
//
//  The deterministic launch the UI tests drive. DEBUG builds only: a
//  Release build has the inert stub at the bottom of this file, so every
//  `SamiUITestMode.isActive` check is a constant `false` there.
//
//  Launched with `-UITestMode`, Sami:
//    • keeps tasks and folder bookmarks in Keychain services of their own
//      (`*.ui-tests`), wiped at launch, and settings in a defaults suite of its
//      own, also wiped — never the person's real tasks, settings or bookmarks;
//    • keeps SwiftData in memory and statistics in an in-memory stand-in for
//      iCloud's key-value store;
//    • never asks for Photos or notification access, never posts a
//      notification, never asks for a review, never books background work,
//      never indexes Spotlight and never starts the schedule or a folder watch;
//    • writes small fixture files under the temporary directory and seeds
//      tasks over them, per `-UITestScenario empty|populated` (default
//      populated);
//    • opens a screen directly with `-UITestOpen <route>` (see LaunchRoute).
//
//  Other flags: `-UITestShowWelcome` shows the onboarding, `-UITestMenuBar`
//  installs the Mac menu bar item.
//

import Foundation

#if DEBUG

import AVFoundation
import CoreGraphics
import ImageIO
import PDFKit
import Security
import SwiftData
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

nonisolated enum SamiUITestMode {
    static let isActive = ProcessInfo.processInfo.arguments.contains("-UITestMode")

    /// The value after `flag` on the command line, if any.
    static func value(after flag: String, in arguments: [String] = ProcessInfo.processInfo.arguments) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    /// What the app starts with: `empty` (no tasks) or `populated`.
    static var scenario: Scenario {
        Scenario(rawValue: value(after: "-UITestScenario") ?? "") ?? .populated
    }

    /// A screen to open once the task list is up.
    static var openRoute: String? { value(after: "-UITestOpen") }

    /// How many fixture Flash movies to deliver as if dropped on the main window.
    static var dropSWFCount: Int? { value(after: "-UITestDropSWF").flatMap(Int.init) }

    static var showsWelcome: Bool { ProcessInfo.processInfo.arguments.contains("-UITestShowWelcome") }
    static var showsMenuBar: Bool { ProcessInfo.processInfo.arguments.contains("-UITestMenuBar") }

    enum Scenario: String, CaseIterable, Sendable {
        case empty
        case populated
    }

    // MARK: - Isolated storage

    static let defaultsSuiteName = "com.blainemiller.Sami.uitests"

    /// Settings, the welcome flag and statistics live here in test mode.
    static let defaults: UserDefaults = UserDefaults(suiteName: defaultsSuiteName) ?? .standard

    /// The Keychain services a UI-test launch uses instead of the real ones.
    static let keychainServices = [
        "com.sami.tasks.ui-tests",
        "com.sami.bookmarks.ui-tests",
        "com.blainemiller.Sami.tmdb.ui-tests",
    ]

    /// Clears everything a previous UI-test launch left behind.
    static func resetStorage() {
        defaults.removePersistentDomain(forName: defaultsSuiteName)
        for service in keychainServices {
            SecItemDelete([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
            ] as CFDictionary)
        }
        try? FileManager.default.removeItem(at: Fixtures.root)
        #if os(macOS)
        // The windows the last launch had open. The runner ends every launch
        // abruptly, so AppKit would otherwise reopen them — a Tag Editor or
        // Flash Player window, say — in place of the main window. Only this
        // unsandboxed DEBUG build's copies: the shipping app keeps its state
        // in its own container.
        let bundle = Bundle.main.bundleIdentifier ?? "com.blainemiller.Sami"
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        for folder in [URL(fileURLWithPath: NSTemporaryDirectory()),
                       library.appendingPathComponent("Saved Application State")] {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(bundle).savedState"))
        }
        #endif
    }

    // MARK: - Names the tests look for

    enum Names {
        static let folderTask = "Folder Photos"
        static let photosTask = "Video Compression"
        static let shortcutJob = "Shortcut Clip"
        static let backupFolder = "Sami Backup"
    }
}

// MARK: - Statistics without iCloud

/// An in-memory stand-in for `NSUbiquitousKeyValueStore`, so a UI-test
/// launch neither reads nor writes the person's iCloud statistics.
final class InMemoryCloudKeyValueStore: CloudKeyValueStore {
    private var values: [String: Any] = [:]

    var dictionaryRepresentation: [String: Any] { values }
    func data(forKey key: String) -> Data? { values[key] as? Data }
    func longLong(forKey key: String) -> Int64 { values[key] as? Int64 ?? 0 }
    func double(forKey key: String) -> Double { values[key] as? Double ?? 0 }
    func set(_ value: Data?, forKey key: String) { values[key] = value }
    func set(_ value: Double, forKey key: String) { values[key] = value }
    func removeObject(forKey key: String) { values.removeValue(forKey: key) }
    @discardableResult func synchronize() -> Bool { true }
}

extension SamiUITestMode {
    /// The statistics service a UI-test launch uses.
    @MainActor
    static func makeCloudStats() -> CloudStatsService {
        CloudStatsService(cloud: InMemoryCloudKeyValueStore(), defaults: defaults, syncEnabled: { false })
    }
}

// MARK: - Fixtures

extension SamiUITestMode {
    /// Small files written at launch for the tests to work on.
    nonisolated enum Fixtures {
        static var root: URL {
            FileManager.default.temporaryDirectory.appendingPathComponent("SamiUITest", isDirectory: true)
        }
        /// What the folder task optimizes: three JPEGs, a PNG and a PDF.
        static var folder: URL { root.appendingPathComponent("Folder Photos", isDirectory: true) }
        /// Where the folder task backs up to, laid out as Sami's archive is.
        static var backup: URL { root.appendingPathComponent(Names.backupFolder, isDirectory: true) }
        /// Loose media for the quick task and the tag editor.
        static var media: URL { root.appendingPathComponent("Media", isDirectory: true) }

        static let folderFileNames = ["Beach.jpg", "Forest.jpg", "Harbour.jpg", "Diagram.png", "Notes.pdf"]

        /// Writes the still fixtures synchronously; returns once they exist.
        static func writeStillFixtures() throws {
            let fm = FileManager.default
            for folder in [self.folder, backup, media] {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            try jpeg(width: 640, height: 480, seed: 1).write(to: folder.appendingPathComponent("Beach.jpg"))
            try jpeg(width: 600, height: 400, seed: 2).write(to: folder.appendingPathComponent("Forest.jpg"))
            try jpeg(width: 480, height: 360, seed: 3).write(to: folder.appendingPathComponent("Harbour.jpg"))
            try png(width: 320, height: 240, seed: 4).write(to: folder.appendingPathComponent("Diagram.png"))
            try pdf(seed: 5).write(to: folder.appendingPathComponent("Notes.pdf"))

            try jpeg(width: 400, height: 300, seed: 6).write(to: media.appendingPathComponent("Sunset.jpg"))
            try png(width: 200, height: 200, seed: 7).write(to: media.appendingPathComponent("Icon.png"))
            try SWFFixtures.movingSquare().write(to: media.appendingPathComponent("Square.swf"))
            try SWFFixtures.movingSquare(width: 200, height: 100).write(to: media.appendingPathComponent("Wide.swf"))

            try writeBackup()
        }

        /// The video and audio fixtures take a moment to encode, so they are
        /// written after launch; everything that uses them awaits this.
        static func writeTimedFixtures() async {
            let clip = media.appendingPathComponent("Clip.mp4")
            let sound = media.appendingPathComponent("Song.m4a")
            if !FileManager.default.fileExists(atPath: clip.path) {
                // Written beside it and moved into place, so a launch that
                // was stopped mid-encode never leaves half a clip behind.
                let partial = media.appendingPathComponent("Clip.partial.mp4")
                try? FileManager.default.removeItem(at: partial)
                if (try? await writeClip(to: partial)) != nil {
                    try? FileManager.default.moveItem(at: partial, to: clip)
                }
            }
            if !FileManager.default.fileExists(atPath: sound.path) {
                try? writeSound(to: sound)
            }
        }

        /// The quick task's inputs: two stills, a clip and a song.
        static var quickTaskFiles: [URL] {
            ["Sunset.jpg", "Icon.png", "Clip.mp4", "Song.m4a"].map { media.appendingPathComponent($0) }
        }

        /// What the tag editor is seeded with.
        static var tagFiles: [URL] {
            ["Clip.mp4", "Song.m4a"].map { media.appendingPathComponent($0) }
        }

        static var swfMovie: URL { media.appendingPathComponent("Square.swf") }
        static var swfMovies: [URL] { ["Square.swf", "Wide.swf"].map { media.appendingPathComponent($0) } }

        // MARK: Backup layout

        /// Two dated archive entries with manifests and previews, one loose
        /// photo and one loose video — the shapes the browser tells apart.
        static func writeBackup() throws {
            let fm = FileManager.default
            let day1 = backup.appendingPathComponent("2024/06/15", isDirectory: true)
            let day2 = backup.appendingPathComponent("2023/12/24", isDirectory: true)
            for day in [day1, day2] { try fm.createDirectory(at: day, withIntermediateDirectories: true) }

            try archived(name: "IMG_0001", in: day1, seed: 11,
                         date: date(2024, 6, 15), favorite: true, albums: ["Summer"])
            try archived(name: "IMG_0002", in: day2, seed: 12,
                         date: date(2023, 12, 24), favorite: false, albums: [])
            try jpeg(width: 320, height: 240, seed: 13).write(to: day2.appendingPathComponent("Loose.jpg"))
            try png(width: 160, height: 120, seed: 14).write(to: day1.appendingPathComponent("Screenshot.png"))
        }

        private static func archived(
            name: String, in folder: URL, seed: Int, date: Date, favorite: Bool, albums: [String]
        ) throws {
            let photo = try jpeg(width: 480, height: 360, seed: seed)
            let photoName = "\(name).JPG"
            try photo.write(to: folder.appendingPathComponent(photoName))
            let thumbnail = name + ArchiveManifest.thumbnailSuffix
            try jpeg(width: 96, height: 72, seed: seed).write(to: folder.appendingPathComponent(thumbnail))
            // Written as JSON, the way a backup on disk holds it, and read
            // back through the manifest's own decoder so a fixture can never
            // drift from the format.
            let stamp = ISO8601DateFormatter().string(from: date)
            let manifest: [String: Any] = [
                "version": ArchiveManifest.currentVersion,
                "archivedAt": stamp,
                "appVersion": "ui-test",
                "original": ["localIdentifier": "ui-test/\(name)"],
                "kind": "photo",
                "creationDate": stamp,
                "modificationDate": stamp,
                "isFavorite": favorite,
                "isHidden": false,
                "pixelWidth": 480,
                "pixelHeight": 360,
                "duration": 0,
                "albums": albums.enumerated().map { ["localIdentifier": "album-\($0.offset)", "title": $0.element] },
                "files": [[
                    "role": "photo", "name": photoName, "originalFilename": photoName,
                    "uniformTypeIdentifier": UTType.jpeg.identifier,
                    "size": photo.count, "sha256": "",
                ]],
                "thumbnail": thumbnail,
            ]
            let data = try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
            _ = try ArchiveManifest.decoder.decode(ArchiveManifest.self, from: data)
            try data.write(to: folder.appendingPathComponent(name + ArchiveManifest.fileSuffix))
        }

        private static func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
            var components = DateComponents()
            components.year = year
            components.month = month
            components.day = day
            components.hour = 12
            return Calendar(identifier: .gregorian).date(from: components) ?? Date(timeIntervalSince1970: 0)
        }

        // MARK: Pictures

        /// A gradient with a few shapes: detailed enough to compress like a
        /// photograph, small enough to write in a few milliseconds.
        static func image(width: Int, height: Int, seed: Int) -> CGImage? {
            guard let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            let hue = Double(seed % 7) / 7
            for row in 0..<height where row % 2 == 0 {
                let t = Double(row) / Double(max(height, 1))
                context.setFillColor(red: hue, green: t, blue: 1 - t, alpha: 1)
                context.fill(CGRect(x: 0, y: row, width: width, height: 2))
            }
            for index in 0..<8 {
                let x = (seed * 37 + index * 53) % max(width - 40, 1)
                let y = (seed * 29 + index * 41) % max(height - 40, 1)
                context.setFillColor(red: 1 - hue, green: Double(index) / 8, blue: 0.4, alpha: 0.9)
                context.fillEllipse(in: CGRect(x: x, y: y, width: 40 + index * 6, height: 30 + index * 4))
            }
            return context.makeImage()
        }

        static func jpeg(width: Int, height: Int, seed: Int) throws -> Data {
            try encode(width: width, height: height, seed: seed, type: .jpeg,
                       options: [kCGImageDestinationLossyCompressionQuality: 1.0])
        }

        static func png(width: Int, height: Int, seed: Int) throws -> Data {
            try encode(width: width, height: height, seed: seed, type: .png, options: [:])
        }

        private static func encode(
            width: Int, height: Int, seed: Int, type: UTType, options: [CFString: Any]
        ) throws -> Data {
            guard let picture = image(width: width, height: height, seed: seed) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            CGImageDestinationAddImage(destination, picture, options as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
            return data as Data
        }

        /// A one-page PDF with a picture on it, so the PDF optimizer has an
        /// image to recompress.
        static func pdf(seed: Int) throws -> Data {
            let data = NSMutableData()
            var box = CGRect(x: 0, y: 0, width: 612, height: 792)
            guard let consumer = CGDataConsumer(data: data),
                  let context = CGContext(consumer: consumer, mediaBox: &box, nil),
                  let picture = image(width: 600, height: 450, seed: seed) else {
                throw CocoaError(.fileWriteUnknown)
            }
            context.beginPDFPage(nil)
            context.draw(picture, in: CGRect(x: 6, y: 300, width: 600, height: 450))
            context.endPDFPage()
            context.closePDF()
            return data as Data
        }

        // MARK: Sound and video

        /// A second of a quiet tone as AAC.
        static func writeSound(to url: URL) throws {
            let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
            let file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 64_000,
            ])
            let frames = AVAudioFrameCount(44_100)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
                  let samples = buffer.floatChannelData?[0] else { throw CocoaError(.fileWriteUnknown) }
            buffer.frameLength = frames
            for index in 0..<Int(frames) {
                samples[index] = Float(0.1 * sin(Double(index) * 2 * .pi * 440 / 44_100))
            }
            try file.write(from: buffer)
        }

        /// A second of 160×120 H.264 at ten frames a second.
        static func writeClip(to url: URL) async throws {
            let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: 160, AVVideoHeightKey: 120,
            ])
            input.expectsMediaDataInRealTime = false
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: input, sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: 160,
                    kCVPixelBufferHeightKey as String: 120,
                ])
            writer.add(input)
            guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
            writer.startSession(atSourceTime: .zero)

            let frameCount = 10
            nonisolated(unsafe) let output = writer
            let writerStatus = { output.status }
            nonisolated(unsafe) let track = input
            nonisolated(unsafe) let pixels = adaptor
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                let position = FramePosition()
                track.requestMediaDataWhenReady(on: DispatchQueue(label: "sami.uitest.clip")) {
                    // A writer that has failed tears its pool down under
                    // the adaptor; stop instead of asking it for buffers.
                    while track.isReadyForMoreMediaData, position.next < frameCount,
                          writerStatus() == .writing {
                        // Plain buffers, not the adaptor's pool: the pool can be torn down on
                        // another thread while we ask it for a buffer (the app exiting at the end
                        // of a UI test, or the writer failing), which crashed inside CoreVideo
                        // (CVPixelBufferPool::createPixelBuffer) and failed
                        // TaskListTests.testShortcutHistoryClearRemovesFinishedJobs.
                        var buffer: CVPixelBuffer?
                        let made = CVPixelBufferCreate(kCFAllocatorDefault, 160, 120, kCVPixelFormatType_32BGRA,
                                                       [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary,
                                                       &buffer)
                        if made == kCVReturnSuccess, let frame = buffer {
                            CVPixelBufferLockBaseAddress(frame, [])
                            memset(CVPixelBufferGetBaseAddress(frame), Int32(40 + position.next * 18),
                                   CVPixelBufferGetDataSize(frame))
                            CVPixelBufferUnlockBaseAddress(frame, [])
                            pixels.append(frame, withPresentationTime: CMTime(
                                value: CMTimeValue(position.next), timescale: 10))
                        }
                        position.next += 1
                    }
                    let failed = writerStatus() != .writing
                    if position.next >= frameCount || failed, !position.finished {
                        position.finished = true
                        if !failed { track.markAsFinished() }
                        done.resume()
                    }
                }
            }
            await writer.finishWriting()
            if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        }

        /// Where the clip writer has got to; only touched on its own queue.
        private final class FramePosition: @unchecked Sendable {
            var next = 0
            var finished = false
        }
    }
}

// MARK: - Launch

extension SamiUITestMode {
    /// Encoding the clip and the song, started at launch; whatever uses
    /// them awaits it.
    @MainActor static var timedFixtures: Task<Void, Never>?
    @MainActor private static var launchPrepared = false

    /// Everything a UI-test launch does before AppState exists: clear the
    /// last launch's state, write the fixtures, save the scenario's tasks.
    @MainActor
    static func prepareLaunch() {
        // Once per process: SwiftUI may build the App value more than once,
        // and a second pass would wipe and rewrite the fixtures while the
        // first is still encoding them.
        guard !launchPrepared else { return }
        launchPrepared = true
        resetStorage()
        try? Fixtures.writeStillFixtures()
        timedFixtures = Task.detached(priority: .userInitiated) { await Fixtures.writeTimedFixtures() }
        #if os(iOS)
        UIView.setAnimationsEnabled(false)
        #endif
        TaskDefinition.saveAll(scenarioTasks())
    }

    /// The tasks the scenario starts with.
    @MainActor
    static func scenarioTasks(scenario: Scenario = scenario, now: Date = Date()) -> [TaskDefinition] {
        guard scenario == .populated else { return [] }

        let folderKey = "ui-test-folder"
        let backupKey = "ui-test-backup"
        try? FolderService.saveBookmark(for: Fixtures.folder, key: folderKey)
        try? FolderService.saveBookmark(for: Fixtures.backup, key: backupKey)

        var folder = TaskDefinition(
            name: Names.folderTask, sourceType: .localFolder(bookmark: Data(folderKey.utf8)))
        folder.description = "Recompress the pictures in a folder"
        folder.mediaTypeFilter.olderThan = .immediately
        folder.mediaTypeFilter.minFileSize = 0
        folder.mediaTypeFilter.favoriteFilter = .all
        folder.optimizationConfig.imageQuality = 0.5
        folder.optimizationConfig.createBackup = true
        folder.optimizationConfig.backupFolderBookmark = Data(backupKey.utf8)
        folder.notifyOnSuccess = false
        folder.notifyOnFailure = false
        folder.lastRunDate = now.addingTimeInterval(-3600)
        folder.lastRunSummary = demoSummary

        var photos = TaskDefinition(name: Names.photosTask, sourceType: .photosLibrary)
        photos.description = "Convert 4K clips to HEVC"
        var rules = AutomationRules()
        rules.isAutomated = true
        rules.runOnSchedule = true
        rules.scheduleInterval = .weekly
        photos.automationRules = rules

        // A finished one-off job from Shortcuts, for the Shortcut History section.
        var job = TaskDefinition(
            name: Names.shortcutJob,
            sourceType: .localFolder(bookmark: Data((OneOffShortcutJobFactory.bookmarkKeyPrefix + "ui-test").utf8)))
        job.lastRunDate = now.addingTimeInterval(-120)
        job.lastRunSummary = OptimizationSummary(
            totalAssets: 1, successfulOptimizations: 1, failedOptimizations: 0,
            totalOriginalSize: 3_000_000, totalOptimizedSize: 1_000_000, duration: 4)

        return [folder, photos, job]
    }

    static let demoSummary = OptimizationSummary(
        totalAssets: 12, successfulOptimizations: 11, failedOptimizations: 1,
        totalOriginalSize: 48_000_000, totalOptimizedSize: 12_000_000, duration: 21)

    /// Run history and statistics for the populated scenario.
    @MainActor
    static func seedRecords(
        in container: ModelContainer, tasks: [TaskDefinition],
        scenario: Scenario = scenario, stats: CloudStatsService? = nil
    ) {
        guard scenario == .populated, let folder = tasks.first(where: { $0.name == Names.folderTask }) else { return }
        let context = ModelContext(container)
        for (index, days) in [1.0, 8.0].enumerated() {
            context.insert(TaskRunRecord(
                taskId: folder.id, taskName: folder.name,
                runDate: Date().addingTimeInterval(-days * 86_400),
                totalAssets: 12 - index, successfulOptimizations: 11 - index, failedOptimizations: 1,
                totalOriginalSize: 48_000_000, totalOptimizedSize: 12_000_000, duration: 21))
        }
        try? context.save()
        (stats ?? .shared).recordOptimization(
            itemsSaved: 42, originalSize: 420_000_000, optimizedSize: 105_000_000, type: "JPEG")
    }
}

#else

/// Release builds have no UI-test mode.
nonisolated enum SamiUITestMode {
    static let isActive = false
}

#endif

/// True when the app runs for a capture or a UI test: no prompts, no
/// background work, nothing that reaches beyond the process.
enum SamiDeterministic {
    static var isActive: Bool { SamiScreenshotMode.isActive || SamiUITestMode.isActive }
}

/// The defaults the app keeps its own state in: the standard ones, or a
/// UI-test launch's suite of its own.
nonisolated enum SamiAppDefaults {
    static var store: UserDefaults {
        #if DEBUG
        if SamiUITestMode.isActive { return SamiUITestMode.defaults }
        #endif
        return .standard
    }
}
