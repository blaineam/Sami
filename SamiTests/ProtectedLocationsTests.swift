//
//  ProtectedLocationsTests.swift
//  SamiTests
//
//  The 1.4.0 macOS rejection: App Review selected the HOME folder, the scan
//  recursed into ~/Desktop, ~/Documents, and the Apple Music library, and macOS
//  raised a GENERIC permission dialog for each because no purpose strings existed.
//
//  The fix is purpose strings, not avoidance — Desktop/Documents/Downloads are
//  still scanned and TCC is allowed to ask, and a denial narrows the scan via
//  FolderService's enumerator errorHandler. What these pin is the narrower rule:
//  managed-state locations are refused for CORRECTNESS, because optimizing a file
//  inside one corrupts the database that owns it.
//
//  Hermetic: every path is synthetic and `home` is injected, so nothing here
//  touches the real filesystem or depends on the machine it runs on.
//

import Foundation
import Testing
@testable import Sami

@Suite("Protected locations")
struct ProtectedLocationsTests {

    private let home = URL(fileURLWithPath: "/Users/testuser")

    private func skips(_ path: String, root: String) -> Bool {
        ProtectedLocations.shouldSkip(URL(fileURLWithPath: path),
                                      scanRoot: URL(fileURLWithPath: root),
                                      home: home)
    }

    // MARK: - Folders we deliberately DO enter (and let macOS prompt for)

    @Test("A Home-rooted scan enters Desktop/Documents/Downloads rather than dodging the prompt")
    func homeScanEntersUserFolders() {
        for name in ["Desktop", "Documents", "Downloads"] {
            #expect(!skips("/Users/testuser/\(name)", root: "/Users/testuser"),
                    "~/\(name) is a legitimate place to optimize media — prompt, don't dodge")
        }
    }

    @Test("Loose files under ~/Music are fair game — only the library itself is off-limits")
    func plainMusicFolderIsScanned() {
        #expect(!skips("/Users/testuser/Music", root: "/Users/testuser"))
        #expect(!skips("/Users/testuser/Music/Ringtones", root: "/Users/testuser"))
    }

    @Test("An ordinary chosen folder is scanned untouched")
    func ordinaryFolderIsScanned() {
        #expect(!skips("/Volumes/Backup/Photos 2019", root: "/Volumes/Backup/Photos 2019"))
        #expect(!skips("/Volumes/Backup/Photos 2019/June", root: "/Volumes/Backup/Photos 2019"))
    }

    // MARK: - Managed state we refuse regardless of permission

    @Test("A Home-rooted scan refuses the Apple Music library, ~/Library and the Trash")
    func homeScanRefusesManagedState() {
        for path in ["Music/Music", "Music/iTunes", "Library", ".Trash"] {
            #expect(skips("/Users/testuser/\(path)", root: "/Users/testuser"),
                    "~/\(path) is managed state — rewriting inside it corrupts its owner")
        }
    }

    @Test("Refusal covers everything nested under managed state, not just its root")
    func nestedManagedStateIsRefused() {
        #expect(skips("/Users/testuser/Music/Music/Media.localized/Music/Artist",
                      root: "/Users/testuser"))
        #expect(skips("/Users/testuser/Library/Caches/something", root: "/Users/testuser"))
    }

    @Test("Library bundles are refused wherever they turn up, including external drives")
    func libraryBundlesAlwaysRefused() {
        for bundle in ["Photos Library.photoslibrary", "Media.musiclibrary", "Cut.fcpbundle"] {
            #expect(skips("/Volumes/Backup/\(bundle)", root: "/Volumes/Backup"),
                    "\(bundle) is a database, not a folder of media")
        }
    }

    @Test("A library bundle is refused even when it IS the chosen root")
    func libraryBundleAsRootIsRefused() {
        let p = "/Volumes/Backup/Photos Library.photoslibrary"
        #expect(skips(p, root: p))
    }

    // MARK: - Explicit choice wins

    @Test("Pointing Sami straight at the Music library is an explicit instruction, so it is honoured")
    func explicitlyChosenMusicLibraryIsScanned() {
        #expect(!skips("/Users/testuser/Music/Music", root: "/Users/testuser/Music/Music"))
        #expect(!skips("/Users/testuser/Music/Music/Media.localized",
                       root: "/Users/testuser/Music/Music"))
    }

    // MARK: - The containment check itself

    @Test("A lookalike sibling is not treated as living inside a refused folder")
    func prefixLookalikeIsNotADescendant() {
        // "~/Music/Musicals" shares a string prefix with "~/Music/Music" but is a different folder.
        // A `hasPrefix` check would wrongly refuse it and silently drop it from every Home scan.
        #expect(!skips("/Users/testuser/Music/Musicals", root: "/Users/testuser"))
        #expect(!skips("/Users/testuser/Library Books", root: "/Users/testuser"))
    }

    @Test("Trailing-slash and dot-segment spellings resolve to the same decision")
    func pathSpellingDoesNotChangeTheAnswer() {
        #expect(skips("/Users/testuser/Library/", root: "/Users/testuser"))
        #expect(skips("/Users/testuser/./Library", root: "/Users/testuser"))
    }
}

/// Distinguishing "macOS said no" from "that file is gone" decides whether the scan offers an
/// "Allow…" button. Offering it for a disconnected drive sends someone to the wrong place; failing
/// to offer it for a real refusal leaves the folder invisible forever.
@Suite("Permission error classification")
struct PermissionErrorTests {

    @Test("A refused read or write is a permission error")
    func refusalsAreRecognised() {
        for code in [NSFileReadNoPermissionError, NSFileWriteNoPermissionError] {
            #expect(FolderService.isPermissionError(NSError(domain: NSCocoaErrorDomain, code: code)))
        }
        for code in [EPERM, EACCES] {
            #expect(FolderService.isPermissionError(
                NSError(domain: NSPOSIXErrorDomain, code: Int(code))))
        }
    }

    @Test("A missing file, an unreadable volume, or an unrelated failure is NOT a permission error")
    func nonRefusalsAreNotMisreported() {
        #expect(!FolderService.isPermissionError(
            NSError(domain: NSCocoaErrorDomain, code: NSFileNoSuchFileError)))
        #expect(!FolderService.isPermissionError(
            NSError(domain: NSCocoaErrorDomain, code: NSFileReadCorruptFileError)))
        #expect(!FolderService.isPermissionError(
            NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))))
        #expect(!FolderService.isPermissionError(
            NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)))
    }
}
