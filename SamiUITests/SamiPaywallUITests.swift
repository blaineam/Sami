import XCTest

/// The graphic paywall as it opens, without an App Store: the pictures, the free tier line and every way out or onward that
/// App Review asks for (Close, Restore, Terms, Privacy) are there and can be tapped.
final class SamiPaywallUITests: XCTestCase {
    @MainActor
    func testPaywallShowsItsHeadlineAndKeepsRestoreTermsAndPrivacyInReach() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-SamiScreenshotMode", "1", "-SamiScreenshotScene", "paywall", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
        XCTAssertTrue(element("SuiteShowcaseHeadline").waitForExistence(timeout: 60), "the new paywall opens")
        for id in ["SuiteShowcaseClose", "SuiteShowcaseRestore", "SuiteShowcaseTerms", "SuiteShowcasePrivacy"] {
            XCTAssertTrue(element(id).waitForExistence(timeout: 10), id)
            XCTAssertTrue(element(id).isHittable, id)
        }
    }
}
