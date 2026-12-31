import XCTest

/// App Review pictures, one per purchase, on the real paywall against a local StoreKit configuration. Not part of the test
/// target: copy it into the UI tests in a test VM, with a StoreKit file in `TEST_RUNNER_SUITE_STOREKIT`.
final class SamiReviewShotUITests: XCTestCase {
    @MainActor
    func testReviewScreenshots() throws {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        let out = try XCTUnwrap(env["REVIEW_SHOT_OUT"], "REVIEW_SHOT_OUT not set")
        let app = XCUIApplication()
        app.launchArguments = ["-SamiScreenshotMode", "1", "-SamiScreenshotScene", "paywall", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["SUITE_STOREKIT"] = env["SUITE_STOREKIT"] ?? ""
        app.launch()
        func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
        func shoot(_ id: String) throws {
            let tile = element("SuiteOffer." + id)
            XCTAssertTrue(tile.waitForExistence(timeout: 30), id)
            tile.tap()
            sleep(3)
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: out + "/" + id + ".png"))
        }
        XCTAssertTrue(element("SuiteOffer.com.blainemiller.Sami.pro.yearly").waitForExistence(timeout: 90), "products load from the StoreKit configuration")
        for id in ["com.blainemiller.Sami.pro.monthly", "com.blainemiller.Sami.lifetime", "com.blainemiller.Sami.pro.yearly"] { try shoot(id) }
        for tier in ["suite", "ultimate"] {
            let bundle = element("SuiteBundle." + tier)
            for _ in 0..<20 where !(bundle.exists && bundle.isHittable) { app.swipeUp(velocity: .slow) }
            XCTAssertTrue(bundle.isHittable, tier)
            bundle.tap()
            for period in tier == "suite" ? ["monthly", "yearly"] : ["monthly", "lifetime", "yearly"] {
                try shoot("com.blainemiller.Sami.suite." + tier + "." + period)
            }
            let back = element("SuiteShowcaseBack")
            XCTAssertTrue(back.waitForExistence(timeout: 10))
            back.tap()
        }
    }

    /// The plans button on the main screen, in light and dark, to see that its tile sits well there.
    @MainActor
    func testPlansButtonTiles() throws {
        let out = try XCTUnwrap(ProcessInfo.processInfo.environment["REVIEW_SHOT_OUT"], "REVIEW_SHOT_OUT not set")
        for (name, appearance) in [("light", XCUIDevice.Appearance.light), ("dark", .dark)] {
            XCUIDevice.shared.appearance = appearance
            let app = XCUIApplication()
            // An ordinary launch of a fresh install: the test-mode arguments unlock everything, which is the quiet gray gem.
            app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
            app.launch()
            // A debug build greets every ordinary launch.
            let start = app.buttons["Get Started"].firstMatch
            if start.waitForExistence(timeout: 30) { start.tap() }
            let no = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Don’t Allow"].firstMatch
            if no.waitForExistence(timeout: 10) { no.tap() }
            XCTAssertTrue(app.buttons["SuitePlansButton"].firstMatch.waitForExistence(timeout: 60))
            sleep(3)
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: out + "/tile-" + name + ".png"))
            app.terminate()
        }
    }
}
