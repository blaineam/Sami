import XCTest

/// App Review screenshot of the Ultimate Lifetime purchase: opens the real paywall against a local StoreKit configuration
/// (SUITE_STOREKIT, set by Tools/review-shot/run-review-shot.sh), scrolls until the Ultimate Lifetime card is on screen and saves a PNG.
final class SamiReviewShotUITests: XCTestCase {
    func testUltimateLifetimeReviewScreenshot() throws {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        let out = try XCTUnwrap(env["REVIEW_SHOT_OUT"], "REVIEW_SHOT_OUT not set")
        let app = XCUIApplication()
        app.launchArguments = ["-SamiScreenshotMode", "1", "-SamiScreenshotScene", "paywall"] + ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["SUITE_STOREKIT"] = env["SUITE_STOREKIT"] ?? ""
        app.launch()
        let card = app.staticTexts["Ultimate Lifetime"]
        XCTAssertTrue(card.waitForExistence(timeout: 60), "the Ultimate Lifetime card must load from the StoreKit configuration")
        for _ in 0..<12 where !(card.isHittable && card.frame.maxY < app.windows.firstMatch.frame.height * 0.72) { app.swipeUp(velocity: .slow) }
        sleep(2)
        XCTAssertTrue(card.isHittable)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: out))
        app.terminate()
    }
}
