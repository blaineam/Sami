//
//  TaskEditorTests.swift
//  SamiUITests
//
//  The five-step task editor: creating, editing, cancelling, and the
//  controls each step reveals.
//

import XCTest

final class TaskEditorTests: SamiUITestCase {

    private let steps = ["Name & Source", "What to Optimize", "Targeting Rules",
                         "Quality Settings", "Safety & Automation"]

    @MainActor
    func testCreateAPhotosTaskThroughEveryStep() {
        launch()
        waitForTaskList()
        tap(element("toolbar.newTask"))

        let heading = wait(element("editor.heading"))
        XCTAssertEqual(heading.text, steps[0])
        typeName("Holiday Clean-up")

        for step in steps.dropFirst() {
            tapWhenReady(element("editor.next"))
            waitForLabel(element("editor.heading")) { $0 == step }
        }
        XCTAssertFalse(element("editor.next").exists, "the last step saves instead")

        tap(element("editor.save"))
        wait(element("taskRow.Holiday Clean-up"))
        XCTAssertTrue(element("taskRow.Holiday Clean-up.run").exists)
    }

    @MainActor
    func testBackReturnsToThePreviousStep() {
        launch()
        waitForTaskList()
        tap(element("toolbar.newTask"))
        wait(element("editor.heading"))
        XCTAssertFalse(element("editor.back").exists, "nothing to go back to on the first step")
        tap(element("editor.next"))
        waitForLabel(element("editor.heading")) { $0 == "What to Optimize" }
        tap(element("editor.back"))
        waitForLabel(element("editor.heading")) { $0 == "Name & Source" }
    }

    @MainActor
    func testSaveWithDefaultsFromTheFirstStep() {
        launch(scenario: "empty")
        waitForTaskList()
        tap(element("toolbar.newTask"))
        wait(element("editor.heading"))
        let saveDefaults = element("editor.saveDefaults")
        wait(saveDefaults)
        XCTAssertFalse(saveDefaults.isEnabled, "a task needs a name first")

        typeName("Quick Defaults")
        XCTAssertTrue(saveDefaults.isEnabled)
        tapWhenReady(saveDefaults)
        wait(element("taskRow.Quick Defaults"))
        XCTAssertFalse(text("No Tasks").exists)
    }

    @MainActor
    func testStepDotsJumpStraightToAStep() {
        launch()
        waitForTaskList()
        tap(element("toolbar.newTask"))
        wait(element("editor.heading"))
        tap(element("editor.step.3"))
        waitForLabel(element("editor.heading")) { $0 == "Quality Settings" }
        tap(element("editor.step.1"))
        waitForLabel(element("editor.heading")) { $0 == "What to Optimize" }
    }

    @MainActor
    func testTurningOffEveryMediaTypeLeavesNothingToTune() {
        launch()
        waitForTaskList()
        tap(element("toolbar.newTask"))
        tap(element("editor.step.1"))
        waitForLabel(element("editor.heading")) { $0 == "What to Optimize" }

        for kind in ["Photos", "Videos", "PDFs"] {
            let toggle = wait(element("editor.toggle.\(kind)"))
            XCTAssertEqual("\(switchElement(toggle).value ?? "")", "1", "\(kind) starts on")
            toggleSwitch(toggle)
            waitForValue(switchElement(toggle), "0")
        }

        tap(element("editor.step.3"))
        wait(element("editor.noMediaTypes"))
        XCTAssertTrue(text("Go back to Step 2 and enable at least one media type.").exists)
    }

    @MainActor
    func testAdvancedPhotoTypesAppearWhenExpanded() {
        launch()
        waitForTaskList()
        tap(element("toolbar.newTask"))
        tap(element("editor.step.1"))
        XCTAssertFalse(element("editor.toggle.RAW").exists)
        tap(element("editor.expand.Advanced Options"))
        for kind in ["RAW", "JPEG", "PNG", "GIF", "Include Screenshots"] {
            wait(element("editor.toggle.\(kind)"))
        }
        // A Photos task decides Live Photos with a picker, not a toggle.
        XCTAssertFalse(element("editor.toggle.Exclude Live Photos").exists)
    }

    @MainActor
    func testImageQualityChangesAndPersists() {
        launch()
        waitForTaskList()
        tap(element("taskRow.\(Fixture.folderTask).edit"))
        tap(element("editor.step.3"))
        let value = wait(element("editor.imageQuality.value"))
        XCTAssertEqual(value.text, "50%", "the seeded task's quality")

        let slider = element("editor.imageQuality")
        wait(slider)
        slider.adjust(toNormalizedSliderPosition: 1.0)
        waitForLabel(value) { $0 == "100%" }

        tap(element("editor.step.4"))
        tap(element("editor.save"))
        waitForDisappearance(element("editor.heading"))

        tap(element("taskRow.\(Fixture.folderTask).edit"))
        tap(element("editor.step.3"))
        waitForLabel(element("editor.imageQuality.value")) { $0 == "100%" }
    }

    @MainActor
    func testAutomationRevealsTheSchedule() {
        launch()
        waitForTaskList()
        tap(element("toolbar.newTask"))
        tap(element("editor.step.4"))
        waitForLabel(element("editor.heading")) { $0 == "Safety & Automation" }

        tap(element("editor.expand.Automation"))
        let automation = wait(element("editor.automation"))
        XCTAssertFalse(element("editor.schedule").exists)
        toggleSwitch(automation)
        wait(element("editor.schedule"))
        wait(element("editor.charging"))
        wait(element("editor.wifi"))

        toggleSwitch(automation)
        waitForDisappearance(element("editor.schedule"))
    }

    @MainActor
    func testBackupWithoutALocationAsksForOne() {
        launch()
        waitForTaskList()
        tap(element("toolbar.newTask"))
        typeName("Needs a backup")
        tapWhenReady(element("editor.step.4"))
        let backup = wait(element("editor.backup"))
        toggleSwitch(backup)
        wait(text("Backup Location"))
        wait(text("Not Set"))

        tap(element("editor.save"))
        let dialog = alert("Choose a Backup Location")
        wait(dialog)
        dialog.buttons["Cancel"].firstMatch.tap()
        waitForDisappearance(dialog)
        XCTAssertTrue(element("editor.heading").exists, "nothing saved yet")
    }

    @MainActor
    func testFolderTaskShowsItsFolderOptions() {
        launch()
        waitForTaskList()
        tap(element("taskRow.\(Fixture.folderTask).edit"))
        wait(text("Folder Selected"))

        let concurrency = wait(element("editor.networkConcurrency.value"))
        XCTAssertEqual(concurrency.text, "1")
        incrementStepper("editor.networkConcurrency")
        waitForLabel(concurrency) { $0 == "2" }
        XCTAssertTrue(element("editor.evict").exists)

        #if os(macOS)
        // Watching a folder is a Mac feature.
        let watch = wait(element("editor.watch"))
        toggleSwitch(watch)
        let debounce = wait(element("editor.debounce"))
        XCTAssertEqual(debounce.text, "10s")
        #else
        XCTAssertFalse(element("editor.watch").exists)
        #endif
    }

    @MainActor
    func testSavingAnEditKeepsWhatTheEditorDoesNotShow() {
        launch()
        waitForTaskList()
        // The seeded folder task has a description, which the editor has no field for.
        wait(text("Recompress the pictures in a folder"))
        tap(element("taskRow.\(Fixture.folderTask).edit"))
        tap(element("editor.step.4"))
        tap(element("editor.save"))
        waitForDisappearance(element("editor.heading"))
        wait(element("taskRow.\(Fixture.folderTask)"))
        XCTAssertTrue(text("Recompress the pictures in a folder").exists, "the description survives an edit")
    }

    @MainActor
    func testCancelDiscardsTheNewTask() {
        launch()
        waitForTaskList()
        tap(element("toolbar.newTask"))
        typeName("Never Saved")
        tapWhenReady(element("editor.cancel"))
        waitForDisappearance(element("editor.heading"))
        XCTAssertFalse(element("taskRow.Never Saved").exists)
        XCTAssertTrue(element("taskRow.\(Fixture.folderTask)").exists)
    }

    @MainActor
    func testAlbumPickerSaysThereAreNoAlbums() {
        launch()
        waitForTaskList()
        tap(element("toolbar.newTask"))
        tap(element("editor.step.2"))
        waitForLabel(element("editor.heading")) { $0 == "Targeting Rules" }
        tap(element("editor.expand.Advanced Options"))
        wait(text("No specific album rules configured"))
        tap(element("editor.addAlbumRule"))
        wait(element("albums.empty"))
        XCTAssertFalse(text("Loading albums...").exists)
        tapDone()
        waitForDisappearance(element("albums.empty"))
    }

    // MARK: - Helpers

    /// A stepper's increment control, however the platform exposes it.
    private func incrementStepper(_ identifier: String) {
        #if os(macOS)
        let stepper = app.steppers[identifier].firstMatch
        wait(stepper)
        stepper.incrementArrows.firstMatch.click()
        #else
        let byIdentifier = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label CONTAINS[c] 'increment'", identifier))
        if byIdentifier.count > 0 {
            byIdentifier.firstMatch.tap()
        } else {
            let stepper = element(identifier)
            wait(stepper)
            let increment = stepper.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'increment'")).firstMatch
            XCTAssertTrue(increment.exists, stepper.debugDescription)
            increment.tap()
        }
        #endif
    }

    private func typeName(_ name: String) {
        let field = wait(element("editor.name"))
        field.tap()
        field.typeText(name)
        waitForValue(field, name)
    }

    /// The element that carries a switch's on/off value: on the Mac, the
    /// check box inside the identified row when there is one.
    private func switchElement(_ toggle: XCUIElement) -> XCUIElement {
        #if os(macOS)
        return toggle.checkBoxes.firstMatch.exists ? toggle.checkBoxes.firstMatch : toggle
        #else
        return toggle
        #endif
    }

    /// Flips a switch whatever the platform draws it as.
    private func toggleSwitch(_ toggle: XCUIElement) {
        #if os(macOS)
        let box = toggle.checkBoxes.firstMatch.exists ? toggle.checkBoxes.firstMatch : toggle
        box.click()
        #else
        if toggle.switches.firstMatch.exists {
            toggle.switches.firstMatch.tap()
        } else {
            // The switch itself, at its right-hand end.
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        }
        #endif
    }

    private func waitForValue(_ element: XCUIElement, _ expected: String,
                              file: StaticString = #filePath, line: UInt = #line) {
        let matched = expectation(for: NSPredicate { object, _ in
            ((object as? XCUIElement)?.value as? String) == expected
                || "\((object as? XCUIElement)?.value ?? "")" == expected
        }, evaluatedWith: element)
        XCTAssertEqual(XCTWaiter().wait(for: [matched], timeout: timeout), .completed,
                       "value never became \(expected); is \(String(describing: element.value))",
                       file: file, line: line)
    }
}
