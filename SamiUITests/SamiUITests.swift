//
//  SamiUITests.swift
//  SamiUITests
//
//  Created by Blaine Miller on 1/28/26.
//

import XCTest

final class SamiUITests: SamiUITestCase {

    @MainActor
    func testExample() throws {
        launch()
        waitForTaskList()
        XCTAssertTrue(element("taskRow.\(Fixture.folderTask)").exists)
        XCTAssertTrue(element("tool.convert").exists)
    }

    @MainActor
    func testLaunchPerformance() throws {
        // How long a launch takes, in the same deterministic mode as every
        // other test here — so the number never includes a permission prompt
        // or the person's own library.
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            let app = XCUIApplication()
            app.launchArguments = ["-UITestMode", "-UITestScenario", "empty"]
            app.launch()
        }
    }
}
