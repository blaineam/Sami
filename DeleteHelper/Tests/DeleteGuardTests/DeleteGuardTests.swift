import Foundation
import Testing
@testable import DeleteGuard

private func sheet(title: String = "Allow \u{201C}Sami\u{201D} to delete this photo?",
                   buttons: [String] = ["Don\u{2019}t Allow", "Delete"],
                   owner: String = SheetGuard.ownerPath,
                   subrole: String = "AXSystemDialog",
                   desc: String = "alert") -> SheetSnapshot {
    SheetSnapshot(ownerBundlePath: owner, windowRole: "AXWindow", windowSubrole: subrole,
                  windowDescription: desc,
                  texts: [title, "This photo will be deleted from the library. It will be in Recently Deleted for 30 days."],
                  buttonTitles: buttons)
}

private func request(name: String = "Sami", count: Int = 1, ttl: TimeInterval = 30, now: Date = Date()) -> ArmedRequest {
    ArmedRequest(requestID: "r1", appName: name, itemCount: count, deadline: now.addingTimeInterval(ttl))
}

@Suite("SheetGuard") struct SheetGuardTests {
    @Test func confirmsTheVerifiedSingleItemSheet() {
        #expect(SheetGuard.evaluate(sheet(), for: request()) == .press)
    }

    @Test func rejectsAfterTheDeadline() {
        let now = Date()
        #expect(SheetGuard.evaluate(sheet(), for: request(ttl: -1, now: now), now: now) == .reject(.expired))
    }

    @Test func rejectsASheetFromAnotherApp() {
        let other = sheet(title: "Allow \u{201C}Safari\u{201D} to delete this photo?")
        #expect(SheetGuard.evaluate(other, for: request()) == .reject(.titleMismatch))
    }

    @Test func rejectsAnAppNamePrefixTrick() {
        // "Sami" must not match a sheet for "SamiEvil".
        let other = sheet(title: "Allow \u{201C}SamiEvil\u{201D} to delete this photo?")
        #expect(SheetGuard.evaluate(other, for: request()) == .reject(.titleMismatch))
    }

    @Test func rejectsAWindowNotOwnedByTheSystemDialogProcess() {
        #expect(SheetGuard.evaluate(sheet(owner: "/Applications/Evil.app"), for: request()) == .reject(.wrongOwner))
    }

    @Test func rejectsANonSystemDialogWindow() {
        #expect(SheetGuard.evaluate(sheet(subrole: "AXStandardWindow"), for: request()) == .reject(.notSystemDialog))
        #expect(SheetGuard.evaluate(sheet(desc: "sheet"), for: request()) == .reject(.notSystemDialog))
    }

    @Test func rejectsUnexpectedButtons() {
        #expect(SheetGuard.evaluate(sheet(buttons: ["Delete", "Don\u{2019}t Allow", "Always"]), for: request()) == .reject(.buttonsMismatch))
        #expect(SheetGuard.evaluate(sheet(buttons: ["Allow", "Don\u{2019}t Allow"]), for: request()) == .reject(.buttonsMismatch))
    }

    @Test func rejectsPluralWordingNotYetVerified() {
        // Only "photos" has been captured from a real sheet; videos and mixed items fail closed.
        let videos = sheet(title: "Allow \u{201C}Sami\u{201D} to delete 3 videos?")
        #expect(SheetGuard.evaluate(videos, for: request(count: 3)) == .reject(.unknownWording))
        let guess = sheet(title: "Allow \u{201C}Sami\u{201D} to delete these 3 photos?")
        #expect(SheetGuard.evaluate(guess, for: request(count: 3)) == .reject(.unknownWording))
    }

    @Test func comparesTheCountForTheVerifiedPluralForm() {
        // The exact title macOS 27.0.1 shows, captured in the VM.
        let plural = sheet(title: "Allow \u{201C}Sami\u{201D} to delete 3 photos?")
        #expect(SheetGuard.evaluate(plural, for: request(count: 3)) == .press)
        #expect(SheetGuard.evaluate(plural, for: request(count: 2)) == .reject(.countMismatch(found: 3, expected: 2)))
    }

    @Test func aBatchTitleNeverMatchesASingleItemRequest() {
        let plural = sheet(title: "Allow \u{201C}Sami\u{201D} to delete 2 photos?")
        #expect(SheetGuard.evaluate(plural, for: request(count: 1)) == .reject(.countMismatch(found: 2, expected: 1)))
    }

    @Test func pressesOnlyWhenExactlyOneSheetQualifies() {
        let one = sheet()
        let other = sheet(title: "Allow \u{201C}Sami\u{201D} to delete 2 photos?")
        #expect(SheetGuard.selectPressable([one], for: request()) == .success(0))
        #expect(SheetGuard.selectPressable([other, one], for: request()) == .success(1))
        // A leftover sheet identical to the live one: which is ours is unknowable.
        #expect(SheetGuard.selectPressable([one, one], for: request()) == .failure(.ambiguous))
        #expect(SheetGuard.selectPressable([other], for: request()) == .failure(.countMismatch(found: 2, expected: 1)))
        #expect(SheetGuard.selectPressable([], for: request()) == .failure(.notSystemDialog))
    }

    @Test func aSingularSheetNeverMatchesABatch() {
        #expect(SheetGuard.evaluate(sheet(), for: request(count: 4)) == .reject(.countMismatch(found: 1, expected: 4)))
    }

    @Test func clampsAndRefusesBadArmRequests() {
        let now = Date()
        #expect(SheetGuard.clampedRequest(requestID: "", appName: "Sami", itemCount: 1, ttl: 5, now: now) == nil)
        #expect(SheetGuard.clampedRequest(requestID: "a", appName: "", itemCount: 1, ttl: 5, now: now) == nil)
        #expect(SheetGuard.clampedRequest(requestID: "a", appName: "Sami", itemCount: 0, ttl: 5, now: now) == nil)
        #expect(SheetGuard.clampedRequest(requestID: "a", appName: "Sami", itemCount: 1, ttl: 0, now: now) == nil)
        let long = SheetGuard.clampedRequest(requestID: "a", appName: "Sami", itemCount: 1, ttl: 9_999, now: now)
        #expect(long?.deadline == now.addingTimeInterval(SheetGuard.maxTTL))
    }
}
