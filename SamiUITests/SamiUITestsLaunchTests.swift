//
//  SamiUITestsLaunchTests.swift
//  SamiUITests
//
//  Created by Blaine Miller on 1/28/26.
//

import XCTest

final class SamiUITestsLaunchTests: SamiUITestCase {

    override class var runsForEachTargetApplicationUIConfiguration: Bool {
        true
    }

    /// The main screen comes up drawn — in every language, appearance and
    /// orientation the runner tries — with its tools and tasks, and a
    /// screenshot of it is kept with the results. Identifiers only: the
    /// runner launches each localization in turn, so no English text.
    @MainActor
    func testLaunch() throws {
        launch()
        wait(element("tool.convert"))
        wait(element("taskRow.\(Fixture.folderTask)"))
        XCTAssertTrue(element("tool.tags").exists)
        XCTAssertTrue(element("toolbar.newTask").exists)

        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Launch Screen"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
