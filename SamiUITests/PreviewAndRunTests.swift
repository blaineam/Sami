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
        XCTAssertTrue(count.label.contains("5 files"), count.label)
        for name in Fixture.folderFiles {
            wait(element("preview.cell.\(name)"))
        }
        let run = element("preview.run")
        XCTAssertTrue(run.label.contains("Run All (5)"), run.label)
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
        XCTAssertTrue(run.label.contains("Run All (0)"), run.label)
        XCTAssertFalse(run.isEnabled)
        XCTAssertFalse(element("preview.select").exists, "nothing to select")

        // The preview's own Settings opens the task's editor.
        tap(element("preview.settings"))
        let heading = wait(element("editor.heading"))
        XCTAssertEqual(heading.label, "Name & Source")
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
        XCTAssertTrue(original.label.hasSuffix("KB") || original.label.hasSuffix("MB"), original.label)
        XCTAssertTrue(optimized.label.hasSuffix("KB") || optimized.label.hasSuffix("MB"), optimized.label)
        let savings = element("comparison.savings")
        XCTAssertTrue(savings.label.hasPrefix("−") || savings.label == "No change", savings.label)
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
        let processed = wait(element("completion.Successful")).label
        XCTAssertGreaterThan(Int(processed) ?? 0, 0, "processed count: \(processed)")
        XCTAssertTrue(element("completion.Original Size").exists)
        tap(element("completion.done"))
        waitForDisappearance(element("completion.Successful"))

        // The row now shows the run it just finished.
        let status = wait(element("taskRow.\(Fixture.folderTask).status"))
        XCTAssertTrue(status.label.contains("Done"), status.label)
        let saved = wait(element("taskRow.\(Fixture.folderTask).saved"))
        XCTAssertTrue(saved.label.hasSuffix("saved"), saved.label)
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
        XCTAssertEqual(count.label, "2 past runs")
        XCTAssertTrue(text(Fixture.folderTask).exists)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "history.row").count, 2)
        tapDone()
        waitForDisappearance(count)
    }

    @MainActor
    func testRunHistoryDetailShowsTheSeededRun() {
        launch(open: "history")
        let count = wait(element("history.count"))
        XCTAssertEqual(count.label, "2 past runs")
        app.descendants(matching: .any).matching(identifier: "history.row").element(boundBy: 0).tap()
        let successful = wait(element("completion.Successful"))
        XCTAssertEqual(successful.label, "11")
        XCTAssertEqual(element("completion.Failed").label, "1")
        XCTAssertTrue(element("completion.saved").label.contains("saved"))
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
        XCTAssertFalse(count.label.hasPrefix("0"), count.label)
    }

    private func goBack() {
        #if os(macOS)
        app.typeKey("[", modifierFlags: .command)
        #else
        app.navigationBars.buttons.element(boundBy: 0).tap()
        #endif
        waitForTaskList()
    }
}
