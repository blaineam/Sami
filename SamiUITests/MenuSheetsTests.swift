//
//  MenuSheetsTests.swift
//  SamiUITests
//
//  What the toolbar's overflow menu opens: Statistics, the Deletion Queue and
//  the backup browser.
//

import XCTest

final class MenuSheetsTests: SamiUITestCase {

    @MainActor
    func testStatisticsShowTheSeededTotals() {
        launch()
        waitForTaskList()
        chooseFromMenu("menu.statistics")
        let total = wait(element("stat.Total Optimized"))
        XCTAssertEqual(total.label, "42 items")
        XCTAssertEqual(element("stat.Compression Ratio").label, "75%")
        XCTAssertTrue(element("stat.Total Savings").label.contains("MB"), element("stat.Total Savings").label)
        XCTAssertEqual(element("stat.JPEG").label, "42 items")
        tapDone()
        waitForDisappearance(total)
    }

    @MainActor
    func testStatisticsAreEmptyWithNothingDone() {
        launch(scenario: "empty", open: "statistics")
        wait(text("No Statistics Yet"))
    }

    @MainActor
    func testReviewQueueIsEmptyWithoutALibrary() {
        launch()
        waitForTaskList()
        chooseFromMenu("menu.reviewQueue")
        wait(text("Queue Empty"))
        XCTAssertTrue(text("No original files pending review. After optimization, replaced originals appear here for batch deletion.").exists)
        tapDone()
        waitForDisappearance(text("Queue Empty"))
    }

    @MainActor
    func testBrowseBackupsListsFilterSearchAndDetail() {
        launch()
        waitForTaskList()
        chooseFromMenu("menu.browseBackups")

        let count = wait(element("backups.count"), timeout: 30)
        XCTAssertEqual(count.label, "4 of 4 items")
        for name in ["IMG_0001.JPG", "IMG_0002.JPG", "Loose.jpg", "Screenshot.png"] {
            wait(element("backups.item.\(name)"))
        }
        wait(text("June 2024"))
        wait(text("December 2023"))

        // Filtering by kind: every fixture is a still photo, none a video.
        let filter = wait(element("backups.filter"))
        segment("Videos", of: filter).tap()
        waitForLabel(count) { $0 == "0 of 4 items" }
        segment("Photos", of: filter).tap()
        waitForLabel(count) { $0 == "4 of 4 items" }
        segment("All", of: filter).tap()

        // Search narrows by file name.
        let search = isMac ? app.searchFields.firstMatch : app.searchFields["File name"]
        tap(search)
        search.typeText("IMG")
        waitForLabel(count) { $0 == "2 of 4 items" }
        XCTAssertFalse(element("backups.item.Loose.jpg").exists)
    }

    @MainActor
    func testABackedUpItemShowsItsManifest() {
        launch(open: "backups")
        tap(element("backups.item.IMG_0001.JPG"), file: #filePath, line: #line)
        let backedUp = wait(element("backups.detail.Backed Up"))
        XCTAssertTrue(backedUp.label.contains("2024"), backedUp.label)
        XCTAssertEqual(element("backups.detail.Dimensions").label, "480 × 360")
        XCTAssertEqual(element("backups.detail.Favorite").label, "Yes")
        XCTAssertEqual(element("backups.detail.Albums").label, "Summer")
        XCTAssertEqual(element("backups.detail.In Library").label, "Not in your library")
    }

    @MainActor
    func testALooseBackupHasNoManifest() {
        launch(open: "backups")
        tap(element("backups.item.Loose.jpg"))
        wait(text("Not backed up by a Photos task, so it has no saved date, place or albums. Photos reads what is inside the file."))
        XCTAssertTrue(element("backups.detail.Size").exists)
        XCTAssertFalse(element("backups.detail.Backed Up").exists)
    }

    @MainActor
    func testNoBackupDestinationAsksForAFolder() {
        launch(scenario: "empty", open: "backups")
        wait(text("Choose a Backup"))
        XCTAssertTrue(button("Choose Folder…").exists)
    }
}
