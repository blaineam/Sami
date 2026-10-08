//
//  PreviewAndRunTests.swift
//  SamiUITests
//
//  A folder task over the fixture folder: its preview, a file's before and
//  after, a real run that ends in the Results sheet, and the run history.
//

import XCTest

final class PreviewAndRunTests: SamiUITestCase {

    @MainActor
    func testPreviewListsTheFolderFiles() {
        launch()
        waitForTaskList()
        tap(element("taskRow.\(Fixture.folderTask)"))

        let count = wait(element("preview.count"), timeout: 30)
        XCTAssertTrue(count.text.contains("5 files"), count.label)
        for name in Fixture.folderFiles {
            wait(element("preview.cell.\(name)"))
        }
        let run = element("preview.run")
        XCTAssertTrue(run.text.contains("Run All (5)"), run.label)
        XCTAssertTrue(run.isEnabled)
        XCTAssertTrue(text("No age filter").exists)
    }

    @MainActor
    func testAPhotosTaskWithoutALibraryMatchesNothing() {
        launch()
        waitForTaskList()
        tap(element("taskRow.\(Fixture.photosTask)"))
        wait(text("No Matching Assets"), timeout: 30)
        let run = element("preview.run")
        XCTAssertTrue(run.text.contains("Run All (0)"), run.label)
        XCTAssertFalse(run.isEnabled)
        XCTAssertFalse(element("preview.select").exists, "nothing to select")

        // The preview's own Settings opens the task's editor.
        tap(element("preview.settings"))
        let heading = wait(element("editor.heading"))
        XCTAssertEqual(heading.text, "Name & Source")
        tap(element("editor.cancel"))
        waitForDisappearance(heading)
    }

    @MainActor
    func testSelectingFilesRunsOnlyThose() {
        launch()
        waitForTaskList()
        tap(element("taskRow.\(Fixture.folderTask)"))
        wait(element("preview.count"), timeout: 30)

        tap(element("preview.select"))
        let run = element("preview.run")
        waitForLabel(run) { $0.contains("Run 0 Selected") }
        XCTAssertFalse(run.isEnabled, "nothing chosen yet")

        tap(element("preview.cell.Beach.jpg"))
        tap(element("preview.cell.Forest.jpg"))
        waitForLabel(run) { $0.contains("Run 2 Selected") }
        wait(text("2 selected"))

        tap(element("preview.selectionMenu"))
        tap(menuItem("Select All"))
        waitForLabel(run) { $0.contains("Run 5 Selected") }
        tap(element("preview.selectionMenu"))
        tap(menuItem("Deselect All"))
        waitForLabel(run) { $0.contains("Run 0 Selected") }

        tap(element("preview.select"))
        waitForLabel(run) { $0.contains("Run All (5)") }
    }

    @MainActor
    func testAFileOpensItsBeforeAndAfter() {
        launch()
        waitForTaskList()
        tap(element("taskRow.\(Fixture.folderTask)"))
        tap(element("preview.cell.Beach.jpg"))

        let original = wait(element("comparison.original"), timeout: 30)
        let optimized = wait(element("comparison.optimized"), timeout: 30)
        XCTAssertTrue(original.text.hasSuffix("KB") || original.text.hasSuffix("MB"), original.label)
        XCTAssertTrue(optimized.text.hasSuffix("KB") || optimized.text.hasSuffix("MB"), optimized.label)
        let savings = element("comparison.savings")
        XCTAssertTrue(savings.text.hasPrefix("−") || savings.text == "No change", savings.label)
        XCTAssertTrue(text("Beach.jpg").exists)

        tap(element("comparison.done"))
        waitForDisappearance(element("comparison.original"))
        XCTAssertTrue(element("preview.count").exists)
    }

    @MainActor
    func testRunningTheFolderTaskEndsInResultsAndHistory() {
        launch()
        waitForTaskList()
        tap(element("taskRow.\(Fixture.folderTask)"))
        wait(element("preview.count"), timeout: 30)
        tap(element("preview.run"))

        // The real optimizer, over five small files, with a backup.
        wait(app.navigationBars["Results"].exists ? app.navigationBars["Results"] : text("Optimization Complete"),
             timeout: 90)
        let processed = wait(element("completion.Successful")).text
        XCTAssertGreaterThan(Int(processed) ?? 0, 0, "processed count: \(processed)")
        XCTAssertTrue(element("completion.Original Size").exists)
        tap(element("completion.done"))
        waitForDisappearance(element("completion.Successful"))

        // The row now shows the run it just finished.
        let status = wait(element("taskRow.\(Fixture.folderTask).status"))
        XCTAssertTrue(status.text.contains("Done"), status.label)
        let saved = wait(element("taskRow.\(Fixture.folderTask).saved"))
        XCTAssertTrue(saved.text.hasSuffix("saved"), saved.label)
        XCTAssertTrue(text("\(processed) optimized").exists)
    }

    @MainActor
    func testRunningAPhotosTaskWithoutALibraryFindsNothingToDo() {
        launch()
        waitForTaskList()
        tap(element("taskRow.\(Fixture.photosTask).run"))
        let status = element("taskRow.\(Fixture.photosTask).status")
        waitForLabel(status) { $0.contains("Done") }
        wait(text("0 optimized"))
        XCTAssertFalse(element("completion.Successful").exists, "nothing ran, so no results to show")
        XCTAssertTrue(element("taskRow.\(Fixture.photosTask).run").isEnabled, "it can be run again")
    }

    @MainActor
    func testTheLastRunOpensTheTasksHistory() {
        launch()
        waitForTaskList()
        tap(element("taskRow.\(Fixture.folderTask).history"))
        let count = wait(element("history.count"))
        XCTAssertEqual(count.text, "2 past runs")
        XCTAssertTrue(text(Fixture.folderTask).exists)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "history.row").count, 2)
        tapDone()
        waitForDisappearance(count)
    }

    @MainActor
    func testRunHistoryDetailShowsTheSeededRun() {
        launch(open: "history")
        let count = wait(element("history.count"))
        XCTAssertEqual(count.text, "2 past runs")
        // The first row that is drawn: the Mac's list also reports a
        // frameless copy of a row.
        let rows = app.descendants(matching: .any).matching(identifier: "history.row")
        let row = rows.allElementsBoundByIndex.first { !$0.frame.isEmpty } ?? rows.firstMatch
        tap(row)
        let successful = wait(element("completion.Successful"))
        XCTAssertEqual(successful.text, "11")
        XCTAssertEqual(element("completion.Failed").text, "1")
        XCTAssertTrue(element("completion.saved").text.contains("saved"))
    }

    @MainActor
    func testClearHistoryLetsAnOptimizedFileBePreviewedAgain() {
        launch()
        waitForTaskList()
        // Run once so the folder's files are recorded as done…
        tap(element("taskRow.\(Fixture.folderTask).run"))
        let done = element("completion.done")
        wait(done, timeout: 90)
        done.tap()
        waitForDisappearance(done)

        // …then nothing is left to preview…
        tap(element("taskRow.\(Fixture.folderTask)"))
        wait(text("No Matching Assets"), timeout: 30)
        goBack()

        // …until the history is cleared.
        chooseFromMenu("menu.clearHistory")
        tap(element("taskRow.\(Fixture.folderTask)"))
        let count = wait(element("preview.count"), timeout: 30)
        XCTAssertFalse(count.text.hasPrefix("0"), count.label)
    }

    private func goBack() {
        #if os(macOS)
        tap(app.toolbars.buttons["Back"].firstMatch)
        #else
        app.navigationBars.buttons.element(boundBy: 0).tap()
        #endif
        waitForTaskList()
    }
}
