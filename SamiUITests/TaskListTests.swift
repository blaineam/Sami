//
//  TaskListTests.swift
//  SamiUITests
//
//  The main screen: the welcome overlay, the empty state, the seeded task
//  rows, the tool cards and the Shortcut History section.
//

import XCTest

final class WelcomeTests: SamiUITestCase {

    @MainActor
    func testWelcomeShowsTitleAndTaglineThenGetsOutOfTheWay() {
        launch(arguments: ["-UITestShowWelcome"])
        wait(text("Smart media optimization"))
        XCTAssertTrue(text("Sami").exists)

        tap(element("welcome.getStarted"))
        waitForDisappearance(element("welcome.getStarted"))
        waitForTaskList()
        XCTAssertTrue(element("taskRow.\(Fixture.folderTask)").exists)
    }

    @MainActor
    func testWelcomeIsHiddenUnlessAsked() {
        launch()
        waitForTaskList()
        XCTAssertFalse(element("welcome.getStarted").exists)
    }
}

final class TaskListTests: SamiUITestCase {

    // MARK: - Empty

    @MainActor
    func testEmptyStateOffersTheFirstTask() {
        launch(scenario: "empty")
        waitForTaskList()
        wait(text("No Tasks"))
        XCTAssertFalse(text("Tasks").exists, "no Tasks header without tasks")

        tap(element("taskList.createFirst"))
        let heading = wait(element("editor.heading"))
        XCTAssertEqual(heading.text, "Name & Source")
        XCTAssertTrue(app.navigationBars["New Task"].exists || text("New Task").exists || isMac)
    }

    // MARK: - Populated

    @MainActor
    func testRowsShowNamesAndStatus() {
        launch()
        waitForTaskList()

        wait(element("taskRow.\(Fixture.folderTask)"))
        wait(element("taskRow.\(Fixture.photosTask)"))
        wait(text("Tasks"))

        // The folder task's last run: an hour ago, the seeded summary.
        let lastRun = wait(element("taskRow.\(Fixture.folderTask).history"))
        XCTAssertTrue(lastRun.text.hasPrefix("Last: 1 hr"), lastRun.label)
        XCTAssertTrue(lastRun.text.contains("11 items, 36 MB saved"), lastRun.label)

        // The automated Photos task carries its badge.
        let badge = element("taskRow.\(Fixture.photosTask).status")
        wait(badge)
        XCTAssertTrue(badge.text.contains("Auto"), badge.label)

        // Both are idle, so both offer Run and Edit.
        XCTAssertTrue(element("taskRow.\(Fixture.folderTask).run").exists)
        XCTAssertTrue(element("taskRow.\(Fixture.photosTask).edit").isEnabled)
    }

    @MainActor
    func testToolCardsShowTheirTitles() {
        launch()
        waitForTaskList()
        let titles = ["convert": "Convert & Combine", "tags": "Edit Tags",
                      "live": "Live Photos", "swf": "Flash Movies"]
        for (id, title) in titles {
            let card = wait(element("tool.\(id)"))
            XCTAssertTrue(card.text.contains(title), "\(id): \(card.label)")
        }
    }

    @MainActor
    func testToolCardsFillOneRowWhereTheyFit() {
        launch()
        waitForTaskList()
        let frames = ["convert", "tags", "live", "swf"].map { wait(element("tool.\($0)")).frame }
        if isPad || isMac {
            // Wide enough for four: one row.
            let tops = Set(frames.map { Int($0.minY.rounded()) })
            XCTAssertEqual(tops.count, 1, "cards: \(frames)")
        } else {
            // A phone: two to a row.
            XCTAssertEqual(frames[0].minY, frames[1].minY, accuracy: 1)
            XCTAssertGreaterThan(frames[2].minY, frames[0].maxY - 1)
            XCTAssertEqual(frames[2].minY, frames[3].minY, accuracy: 1)
        }
    }

    @MainActor
    func testShortcutHistoryClearRemovesFinishedJobs() {
        launch()
        waitForTaskList()
        let row = element("shortcutHistory.row.\(Fixture.shortcutJob)")
        scrollTo(row)
        wait(text("Shortcut History"))
        wait(text("2 MB saved"))

        tap(element("shortcutHistory.clear"))
        waitForDisappearance(row)
        XCTAssertFalse(text("Shortcut History").exists)
        XCTAssertTrue(element("taskRow.\(Fixture.folderTask)").exists, "user tasks stay")
    }

    @MainActor
    func testDeleteFromTheContextMenu() {
        launch()
        waitForTaskList()
        let title = wait(element("taskRow.\(Fixture.photosTask)"))
        #if os(macOS)
        title.rightClick()
        #else
        title.press(forDuration: 1.2)
        #endif
        tap(menuItem("Delete"))
        waitForDisappearance(title)
        XCTAssertTrue(element("taskRow.\(Fixture.folderTask)").exists)
    }

    @MainActor
    func testInjectedErrorShowsAnAlertThatOKClears() {
        launch(open: "error")
        waitForTaskList()
        let dialog = alert("Error")
        wait(dialog)
        XCTAssertTrue(dialog.staticTexts["The folder could not be read."].exists)
        dialog.buttons["OK"].tap()
        waitForDisappearance(dialog)
    }

    // MARK: - Helpers

    /// Scrolls the task list until `element` is on screen.
    private func scrollTo(_ element: XCUIElement) {
        if element.waitForExistence(timeout: 5), element.isHittable { return }
        #if os(iOS)
        for _ in 0..<6 where !(element.exists && element.isHittable) {
            app.swipeUp()
        }
        #else
        for _ in 0..<6 where !(element.exists && element.isHittable) {
            app.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -300)
        }
        #endif
        wait(element)
    }
}
