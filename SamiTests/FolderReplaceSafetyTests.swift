//
//  FolderReplaceSafetyTests.swift
//  SamiTests
//
//  A folder task rewrites people's files in place, so the order of
//  operations is the feature: the backup must exist (and match) before the
//  original changes, a failed backup or a failed write must leave the
//  original exactly as it was, and a result that is not smaller is never
//  written. Everything here runs on temporary folders.
//

import CryptoKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Sami

@MainActor
@Suite("Folder replace and backup safety", .serialized)
struct FolderReplaceSafetyTests {

    // MARK: Fixtures

    private static func digest(_ url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
    }

    /// A large, detailed JPEG at full quality — a re-encode at ordinary
    /// quality is reliably smaller. `taken` lands in EXIF DateTimeOriginal,
    /// which is the date a folder backup files the copy under.
    @discardableResult
    private static func writeNoisyJPEG(
        to url: URL, width: Int = 800, height: Int = 600, seed: UInt64 = 3, taken: String? = nil
    ) throws -> URL {
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 1.0]
        if let taken {
            properties[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: taken]
        }
        return try MediaFixtures.writeImage(
            MediaFixtures.noise(width: width, height: height, seed: seed),
            to: url, type: .jpeg, properties: properties)
    }

    private static func settings(backup: Bool) -> OptimizationSettings {
        var settings = OptimizationSettings()
        settings.imageQuality = 0.5
        settings.createBackup = backup
        settings.visuallyLosslessImagesStored = false
        settings.visuallyLosslessVideoStored = false
        return settings
    }

    private static func optimize(
        _ url: URL, settings: OptimizationSettings, backup: BackupService?
    ) async throws -> OptimizationResult {
        try await FolderService().optimizeFileInPlace(
            at: url, settings: settings,
            imageOptimizer: ImageOptimizer(), videoOptimizer: VideoOptimizer(),
            pdfOptimizer: PDFOptimizer(), backupService: backup,
            parentFolderAccessed: true)
    }

    private static func files(under root: URL) -> [URL] {
        let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey])
        return (enumerator?.allObjects as? [URL] ?? []).filter {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }

    // MARK: atomicReplace

    @Test("atomicReplace in place leaves exactly the new bytes and no staging behind")
    func atomicReplaceInPlace() throws {
        let directory = try MediaFixtures.directory("atomic")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("doc.pdf")
        try Data(repeating: 0xAA, count: 4096).write(to: url)
        let replacement = Data((0..<1000).map { UInt8($0 % 251) })

        try FolderService.atomicReplace(at: url, finalURL: url, writing: replacement)

        #expect(try Data(contentsOf: url) == replacement)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["doc.pdf"],
                "no staging or hidden temp files may be left in the folder")
    }

    @Test("atomicReplace to a new extension writes the new file, then removes the old one")
    func atomicReplaceRenames() throws {
        let directory = try MediaFixtures.directory("atomic-rename")
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = directory.appendingPathComponent("photo.jpg")
        let final = directory.appendingPathComponent("photo.heic")
        try Data(repeating: 1, count: 2048).write(to: original)

        try FolderService.atomicReplace(at: original, finalURL: final, writing: Data("heic".utf8))

        #expect(!FileManager.default.fileExists(atPath: original.path))
        #expect(try Data(contentsOf: final) == Data("heic".utf8))
    }

    @Test("A replace that cannot land leaves the original byte-for-byte as it was")
    func failedReplaceKeepsOriginal() throws {
        let directory = try MediaFixtures.directory("atomic-fail")
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = directory.appendingPathComponent("photo.jpg")
        let bytes = Data((0..<5000).map { UInt8($0 % 256) })
        try bytes.write(to: original)
        // The renamed output's folder does not exist, so the final move fails
        // after the staged write succeeded.
        let unreachable = directory.appendingPathComponent("gone/photo.heic")

        #expect(throws: (any Error).self) {
            try FolderService.atomicReplace(at: original, finalURL: unreachable, writing: Data("new".utf8))
        }
        #expect(try Data(contentsOf: original) == bytes, "the original must be untouched")
    }

    @Test("A replace into a folder that refuses writes throws and keeps the original")
    func readOnlyFolderKeepsOriginal() throws {
        let directory = try MediaFixtures.directory("atomic-readonly")
        let original = directory.appendingPathComponent("photo.jpg")
        let bytes = Data(repeating: 7, count: 3000)
        try bytes.write(to: original)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }

        #expect(throws: (any Error).self) {
            try FolderService.atomicReplace(at: original, finalURL: original, writing: Data("x".utf8))
        }
        #expect(try Data(contentsOf: original) == bytes)
    }

    @Test("The replacement directory exists, is not the folder itself, and is the caller's to remove")
    func replacementDirectory() throws {
        let directory = try MediaFixtures.directory("replacement-dir")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("a.mov")
        try Data("a".utf8).write(to: file)

        let staging = try FolderService.makeReplacementDirectory(near: file)
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: staging.path, isDirectory: &isDirectory))
        #expect(isDirectory.boolValue)
        #expect(staging.standardizedFileURL != directory.standardizedFileURL)
        // Same volume as the file, so the final move is a rename, not a copy.
        let volume = { (url: URL) in try url.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject }
        #expect(try volume(staging) == volume(directory))
        try FileManager.default.removeItem(at: staging)
        #expect(!FileManager.default.fileExists(atPath: staging.path))
    }

    // MARK: optimizeFileInPlace with a backup

    @Test("With backup on, a byte-identical copy exists in the backup before the original is replaced")
    func backupBeforeReplace() async throws {
        let folder = try MediaFixtures.directory("folder-task")
        let backupRoot = try MediaFixtures.directory("folder-backup")
        defer {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: backupRoot)
        }
        let url = folder.appendingPathComponent("IMG_0001.jpg")
        try Self.writeNoisyJPEG(to: url, taken: "2021:03:04 10:11:12")
        let originalDigest = try Self.digest(url)
        let originalSize = try #require(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize)

        let result = try await Self.optimize(
            url, settings: Self.settings(backup: true), backup: BackupService(backupFolder: backupRoot))

        #expect(result.success)
        #expect(result.optimizedSize < result.originalSize)
        let backupPath = try #require(result.backupPath, "a successful replace must report its backup")
        let backup = URL(fileURLWithPath: backupPath)
        #expect(try Self.digest(backup) == originalDigest, "the backup is the original, byte for byte")
        // Filed by the photo's own date, not today's.
        #expect(backup.deletingLastPathComponent().path.hasSuffix("2021/03/04"))
        // And the original was then replaced by the smaller HEIF.
        #expect(!FileManager.default.fileExists(atPath: url.path))
        let replaced = folder.appendingPathComponent("IMG_0001.heic")
        let replacedSize = try #require(try replaced.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(replacedSize < originalSize)
        #expect(Int64(replacedSize) == result.optimizedSize)
    }

    @Test("A backup folder that can't be written means the call throws and the original is untouched")
    func failedBackupMeansNoReplace() async throws {
        let folder = try MediaFixtures.directory("folder-task-nobackup")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("IMG_0002.jpg")
        try Self.writeNoisyJPEG(to: url)
        let originalDigest = try Self.digest(url)

        // A file where the backup folder should be: no date folders can be made.
        let notAFolder = folder.appendingPathComponent("backup-is-a-file")
        try Data("x".utf8).write(to: notAFolder)

        await #expect(throws: (any Error).self) {
            _ = try await Self.optimize(
                url, settings: Self.settings(backup: true), backup: BackupService(backupFolder: notAFolder))
        }
        #expect(try Self.digest(url) == originalDigest)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("IMG_0002.heic").path))
    }

    @Test("A backup folder that is read-only stops the replace too")
    func readOnlyBackupMeansNoReplace() async throws {
        let folder = try MediaFixtures.directory("folder-task-robackup")
        let backupRoot = try MediaFixtures.directory("folder-backup-ro")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: backupRoot.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: backupRoot.path)
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: backupRoot)
        }
        let url = folder.appendingPathComponent("IMG_0003.jpg")
        try Self.writeNoisyJPEG(to: url)
        let originalDigest = try Self.digest(url)

        await #expect(throws: (any Error).self) {
            _ = try await Self.optimize(
                url, settings: Self.settings(backup: true), backup: BackupService(backupFolder: backupRoot))
        }
        #expect(try Self.digest(url) == originalDigest)
        #expect(Self.files(under: backupRoot).isEmpty)
    }

    @Test("A result that is not smaller leaves the original exactly as it was")
    func notSmallerKeepsOriginal() async throws {
        let folder = try MediaFixtures.directory("folder-not-smaller")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("flat.jpg")
        // Noise squeezed into the lowest-quality JPEG: re-encoding what that
        // decodes to at full quality cannot come out smaller.
        let noisy = try MediaFixtures.noise(width: 96, height: 96, seed: 11)
        try MediaFixtures.writeImage(
            noisy, to: url, type: .jpeg, properties: [kCGImageDestinationLossyCompressionQuality: 0.0])
        let originalDigest = try Self.digest(url)
        var settings = Self.settings(backup: false)
        settings.imageQuality = 1.0

        let result = try await Self.optimize(url, settings: settings, backup: nil)

        #expect(result.success)
        #expect(result.optimizedSize == result.originalSize)
        #expect(result.backupPath == nil)
        #expect(try Self.digest(url) == originalDigest)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["flat.jpg"])
    }

    @Test("A file that is already HEIF is reported and left alone")
    func heifIsANoOp() async throws {
        let folder = try MediaFixtures.directory("folder-heif")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("already.heic")
        try MediaFixtures.writeImage(MediaFixtures.noise(width: 200, height: 150, seed: 9), to: url, type: .heic)
        let originalDigest = try Self.digest(url)

        let result = try await Self.optimize(url, settings: Self.settings(backup: false), backup: nil)

        #expect(result.success)
        #expect(result.optimizedSize == result.originalSize)
        #expect(try Self.digest(url) == originalDigest)
    }

    // MARK: BackupService

    @Test("Backing up the same name twice never overwrites the first copy")
    func backupCollisionNaming() async throws {
        let source = try MediaFixtures.directory("backup-src")
        let root = try MediaFixtures.directory("backup-root")
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: root)
        }
        let first = source.appendingPathComponent("a/IMG.jpg")
        let second = source.appendingPathComponent("b/IMG.jpg")
        for (url, byte) in [(first, UInt8(1)), (second, UInt8(2))] {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: byte, count: 1024).write(to: url)
        }
        let date = try #require(Calendar.current.date(from: DateComponents(year: 2018, month: 12, day: 31)))
        let service = BackupService(backupFolder: root)

        let firstBackup = try #require(try await service.backupFile(at: first, creationDate: date))
        let secondBackup = try #require(try await service.backupFile(at: second, creationDate: date))
        let third = try #require(try await service.backupFile(at: first, creationDate: date))

        #expect(firstBackup.lastPathComponent == "IMG.jpg")
        #expect(secondBackup.lastPathComponent == "IMG_1.jpg")
        #expect(third.lastPathComponent == "IMG_2.jpg")
        #expect(try Data(contentsOf: firstBackup) == Data(repeating: 1, count: 1024))
        #expect(try Data(contentsOf: secondBackup) == Data(repeating: 2, count: 1024))
        for backup in [firstBackup, secondBackup, third] {
            #expect(backup.deletingLastPathComponent().path.hasSuffix("2018/12/31"))
        }
    }

    @Test("A backup with no date is filed under today's date")
    func backupWithoutDateUsesToday() async throws {
        let source = try MediaFixtures.directory("backup-src-nodate")
        let root = try MediaFixtures.directory("backup-root-nodate")
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: root)
        }
        let file = source.appendingPathComponent("doc.pdf")
        try Data(repeating: 9, count: 100).write(to: file)

        let backup = try #require(try await BackupService(backupFolder: root).backupFile(at: file, creationDate: nil))

        let parts = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        let expected = String(format: "%04d/%02d/%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        #expect(backup.deletingLastPathComponent().path.hasSuffix(expected))
    }

    @Test("An empty source is refused rather than backed up as nothing")
    func emptySourceRefused() async throws {
        let source = try MediaFixtures.directory("backup-empty")
        let root = try MediaFixtures.directory("backup-root-empty")
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: root)
        }
        let empty = source.appendingPathComponent("empty.jpg")
        try Data().write(to: empty)

        await #expect(throws: BackupServiceError.self) {
            _ = try await BackupService(backupFolder: root).backupFile(at: empty, creationDate: nil)
        }
        #expect(Self.files(under: root).isEmpty)
    }

    // MARK: Scanning and analysis

    @Test("A folder scan finds supported media, skips small, HEIF, optimized and unsupported files")
    func scanFolderFilters() async throws {
        let root = try MediaFixtures.directory("scan")
        defer { try? FileManager.default.removeItem(at: root) }
        let nested = root.appendingPathComponent("trip/day1", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)

        let big = try Self.writeNoisyJPEG(to: root.appendingPathComponent("big.jpg"), width: 900, height: 700)
        let nestedBig = try Self.writeNoisyJPEG(to: nested.appendingPathComponent("deep.jpg"), width: 700, height: 500)
        let done = try Self.writeNoisyJPEG(to: root.appendingPathComponent("done.jpg"), width: 700, height: 500)
        try MediaFixtures.writeImage(MediaFixtures.image(width: 16, height: 16, seed: 2),
                                     to: root.appendingPathComponent("tiny.png"), type: .png)
        try MediaFixtures.writeImage(MediaFixtures.noise(width: 700, height: 500, seed: 4),
                                     to: root.appendingPathComponent("already.heic"), type: .heic)
        try Data("notes".utf8).write(to: root.appendingPathComponent("notes.txt"))
        try Data("hidden".utf8).write(to: root.appendingPathComponent(".hidden.jpg"))

        var settings = OptimizationSettings()
        settings.minImageSizeBytes = 10_000
        let service = FolderService()
        let assets = try await service.scanFolder(
            at: root, settings: settings, optimizedPaths: [done.path])

        let names = Set(assets.map(\.fileName))
        #expect(names == [big.lastPathComponent, nestedBig.lastPathComponent])
        // Largest first, so the biggest wins come first.
        #expect(assets.map(\.fileSize) == assets.map(\.fileSize).sorted(by: >))
        #expect(await service.lastScanPermissionDenied.isEmpty)
    }

    @Test("A package's insides are never scanned")
    func scanSkipsPackages() async throws {
        let root = try MediaFixtures.directory("scan-package")
        defer { try? FileManager.default.removeItem(at: root) }
        let package = root.appendingPathComponent("Library.photoslibrary/originals", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try Self.writeNoisyJPEG(to: package.appendingPathComponent("inside.jpg"))
        let outside = try Self.writeNoisyJPEG(to: root.appendingPathComponent("outside.jpg"))

        var settings = OptimizationSettings()
        settings.minImageSizeBytes = 1
        let assets = try await FolderService().scanFolder(at: root, settings: settings, optimizedPaths: [])

        #expect(assets.map(\.fileName) == [outside.lastPathComponent])
    }

    @Test("A folder analysis adds up what it found and estimates a saving")
    func analyzeFolderTotals() async throws {
        let root = try MediaFixtures.directory("analyze")
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try Self.writeNoisyJPEG(to: root.appendingPathComponent("a.jpg"), seed: 1)
        let b = try Self.writeNoisyJPEG(to: root.appendingPathComponent("b.jpg"), seed: 2)
        var settings = OptimizationSettings()
        settings.minImageSizeBytes = 1
        settings.imageQuality = 0.6

        let analysis = try await FolderService().analyzeFolder(at: root, settings: settings, optimizedPaths: [])

        let sizes = try [a, b].map { Int64(try #require(try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize)) }
        #expect(analysis.totalCount == 2)
        #expect(analysis.currentSize == sizes.reduce(0, +))
        #expect(analysis.estimatedSize < analysis.currentSize)
        #expect(analysis.estimatedSize > 0)
        #expect(analysis.byType.map(\.name) == [MediaResourceType.jpeg.rawValue])
        #expect(analysis.byType.first?.count == 2)
        #expect(analysis.savings == analysis.currentSize - analysis.estimatedSize)
        #expect(analysis.savingsPercentage > 0 && analysis.savingsPercentage < 100)
    }

    @Test("Only a real refusal counts as a permission error")
    func permissionErrorClassification() {
        #expect(FolderService.isPermissionError(CocoaError(.fileReadNoPermission)))
        #expect(FolderService.isPermissionError(CocoaError(.fileWriteNoPermission)))
        #expect(FolderService.isPermissionError(NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))))
        #expect(FolderService.isPermissionError(NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))))
        #expect(!FolderService.isPermissionError(CocoaError(.fileReadNoSuchFile)))
        #expect(!FolderService.isPermissionError(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))))
        #expect(!FolderService.isPermissionError(URLError(.notConnectedToInternet)))
    }
}
