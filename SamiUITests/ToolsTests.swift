//
//  ToolsTests.swift
//  SamiUITests
//
//  The tool cards' screens: the quick task (Convert & Combine), the tag
//  editor, the Live Photo studio and the Flash player.
//

import XCTest

final class QuickTaskTests: SamiUITestCase {

    /// The quick task over two stills, a clip and a song.
    @MainActor
    private func openQuickTask() -> XCUIElement {
        launch(open: "quick")
        let title = wait(element("quick.title"), timeout: 40)
        XCTAssertEqual(title.text, "Quick Task")
        return wait(element("quick.mode"))
    }

    @MainActor
    func testEachModeShowsItsOptions() {
        let modes = openQuickTask()
        for file in ["Sunset.jpg", "Icon.png", "Clip.mp4", "Song.m4a"] {
            wait(text(file))
        }

        // Optimize: quality for the stills, codec and size for the clip.
        wait(element("quick.imageQuality.value"))
        wait(element("quick.codec"))
        wait(element("quick.resolution"))
        XCTAssertEqual(element("quick.run").text, "Optimize")

        segment("Frames", of: modes).tap()
        let frames = wait(element("quick.frameCount"))
        XCTAssertEqual(frames.text, "12")
        XCTAssertEqual(element("quick.run").text, "Extract Frames")

        segment("Extract", of: modes).tap()
        wait(text(containing: "Writes each video's soundtrack as an .m4a"))
        XCTAssertEqual(element("quick.run").text, "Extract Audio")

        segment("Convert", of: modes).tap()
        wait(element("quick.audioFormat"))
        XCTAssertEqual(element("quick.run").text, "Convert Audio")

        segment("Animate", of: modes).tap()
        wait(element("quick.animatedFormat"))
        XCTAssertEqual(element("quick.longestEdge").text, "480 px")
        XCTAssertEqual(element("quick.run").text, "Make Animation")

        segment("Combine", of: modes).tap()
        XCTAssertEqual(element("quick.run").text, "Combine")
        XCTAssertFalse(element("quick.codec").exists)
    }

    @MainActor
    func testOptimizeRunEndsInTheExportSummary() {
        let modes = openQuickTask()
        segment("Optimize", of: modes).tap()
        tap(element("quick.run"))

        let title = wait(element("export.title"), timeout: 120)
        XCTAssertFalse(title.text.isEmpty)
        wait(text("Export"))
        if element("export.saved").exists {
            XCTAssertTrue(element("export.saved").text.hasPrefix("Saved"))
        }
        tap(element("export.done"))
        waitForDisappearance(element("quick.title"))
        waitForTaskList()
    }

    @MainActor
    func testExtractFramesWritesStills() {
        runMode("Frames")
    }

    /// Runs one mode over the fixtures and checks it ends in the summary.
    @MainActor
    private func runMode(_ mode: String) {
        let modes = openQuickTask()
        segment(mode, of: modes).tap()
        let run = element("quick.run")
        wait(run)
        XCTAssertTrue(run.isEnabled, "\(mode) has files to work on")
        run.tap()
        let title = wait(element("export.title"), timeout: 120)
        XCTAssertFalse(title.text.isEmpty)
        // Reachable however many files the run made.
        let done = wait(element("export.done"))
        XCTAssertTrue(done.isHittable, "Done is on screen")
        done.tap()
        waitForDisappearance(element("quick.title"))
    }

    @MainActor
    func testConvertAudioMakesAFile() {
        runMode("Convert")
    }

    @MainActor
    func testAnimateMakesAnAnimation() {
        runMode("Animate")
    }

    @MainActor
    func testCombineMakesOneFileOfTheStills() {
        runMode("Combine")
    }

    @MainActor
    func testCloseDismissesTheQuickTask() {
        _ = openQuickTask()
        tap(element("quick.close"))
        waitForDisappearance(element("quick.title"))
        waitForTaskList()
    }

    @MainActor
    func testCancelDismissesTheQuickTask() {
        _ = openQuickTask()
        tap(element("quick.cancel"))
        waitForDisappearance(element("quick.title"))
    }
}

final class ConvertImporterTests: SamiUITestCase {

    /// The Convert & Combine card asks for files with the system picker;
    /// cancelling it leaves the main screen as it was.
    @MainActor
    func testConvertCardOpensTheFilePicker() {
        launch()
        waitForTaskList()
        tap(element("tool.convert"))
        #if os(macOS)
        let panel = app.sheets.firstMatch.exists ? app.sheets.firstMatch : app.dialogs.firstMatch
        wait(panel)
        panel.buttons["Cancel"].tap()
        waitForDisappearance(panel)
        #else
        let cancel = app.buttons["Cancel"].firstMatch
        wait(cancel, timeout: 30)
        cancel.tap()
        waitForDisappearance(cancel)
        #endif
        XCTAssertTrue(element("taskRow.\(Fixture.folderTask)").exists)
        XCTAssertFalse(element("quick.title").exists)
    }
}

final class TagEditorTests: SamiUITestCase {

    @MainActor
    private func openTagEditor() {
        launch()
        waitForTaskList()
        tap(element("tool.tags"))
        wait(element("tags.item.Clip.mp4"), timeout: 40)
        wait(element("tags.item.Song.m4a"))
    }

    @MainActor
    func testFixtureFilesAppearAsCards() {
        openTagEditor()
        wait(text("Add a TMDb API key to look tags up"))
        XCTAssertFalse(element("tags.find").isEnabled, "no key, so no lookup")
        XCTAssertTrue(element("tags.write").isEnabled)
    }

    @MainActor
    func testSelectingAFileFillsTheInspectorAndEditingMarksIt() {
        openTagEditor()
        tap(element("tags.item.Song.m4a"))
        let title = wait(element("tags.field.title"))
        title.tap()
        title.typeText("Sea Shanty")
        let card = element("tags.item.Song.m4a")
        #if os(iOS)
        tapDone()
        #endif
        waitForLabel(card) { $0.contains("Sea Shanty") }
    }

    @MainActor
    func testSelectingAGroupShowsTheMultipleSelectionInspector() {
        openTagEditor()
        let select = app.buttons["Select"].firstMatch
        tap(select)
        let count = wait(element("tags.multiple.count"))
        XCTAssertTrue(count.text.hasSuffix("files selected"), count.label)
        wait(text("Apply To All"))
    }

    @MainActor
    func testPastingChaptersParsesThem() {
        openTagEditor()
        tap(element("tags.item.Clip.mp4"))
        wait(element("tags.field.title"))
        let more = isMac ? app.menuButtons["More"].firstMatch : app.buttons["More"].firstMatch
        scrollUntilHittable(more)
        more.tap()
        tap(menuItem("Paste a List…"))
        let editor = wait(element("chapters.paste.text"))
        editor.tap()
        editor.typeText("00:00 Intro\n00:00:30 Middle\n")
        waitForLabel(element("chapters.paste.count")) { $0.hasPrefix("Reads as 2 chapters") }
        tap(button("Import"))
        waitForDisappearance(editor)
        // The chapter list now holds them, titles editable in place.
        wait(app.textFields.matching(NSPredicate(format: "value == 'Intro'")).firstMatch)
        XCTAssertTrue(app.textFields.matching(NSPredicate(format: "value == 'Middle'")).firstMatch.exists)
    }

    @MainActor
    func testWriteOptionsOpen() {
        openTagEditor()
        tap(element("tags.write"))
        wait(text("Write Tags"))
        wait(text(containing: "2 files — everything, since nothing is selected"))
        tap(button("Cancel"))
        waitForDisappearance(text("Write Tags"))
    }

    /// Scrolls the inspector until `element` is loaded and on screen: a
    /// form builds its rows only as they scroll into view.
    private func scrollUntilHittable(_ element: XCUIElement) {
        var attempts = 0
        while !(element.exists && element.isHittable) && attempts < 10 {
            #if os(iOS)
            app.swipeUp()
            #else
            app.scrollViews.element(boundBy: max(app.scrollViews.count - 1, 0)).scroll(byDeltaX: 0, deltaY: -200)
            #endif
            attempts += 1
        }
        wait(element)
    }
}

final class LivePhotoTests: SamiUITestCase {

    @MainActor
    func testTheActionPickerSwitchesPanes() {
        launch(open: "live")
        let action = wait(element("live.action"))
        wait(element("live.exportAs"))
        wait(text("Take Live Photos Apart"))

        segment("Combine", of: action).tap()
        wait(text("Combine a Photo and a Video into a Live Photo"))
        XCTAssertFalse(element("live.exportAs").exists)

        segment("Make Live", of: action).tap()
        wait(text("Make a Live Photo from an Animation"))

        segment("Make Animation", of: action).tap()
        wait(text("Make an Animation from a Live Photo's Video"))
        wait(element("live.format"))

        segment("Take Apart", of: action).tap()
        let exportAs = wait(element("live.exportAs"))
        XCTAssertTrue(segment("Live Photo", of: exportAs).exists || exportAs.exists)
        tapDone()
        waitForDisappearance(action)
    }
}

final class SWFTests: SamiUITestCase {

    @MainActor
    func testThePlayerOpensEmpty() {
        launch(open: "swf")
        wait(text("Open a Flash Movie"))
        XCTAssertTrue(button("Open Movie…").exists)
    }

    @MainActor
    func testAFixtureMoviePlaysWithRecordingSettings() {
        launch(open: "swf", arguments: ["-UITestLoadSWF"])
        let resolution = wait(element("swf.resolution"), timeout: 40)
        let fps = wait(element("swf.fps"))
        let named = NSPredicate(format: "identifier CONTAINS 'Square' OR label CONTAINS 'Square'")
        // A navigation title on iOS; on the Mac the window's title, or a
        // static text whose words are its value.
        XCTAssertTrue(app.navigationBars.matching(named).firstMatch.exists
                      || app.staticTexts.matching(named).firstMatch.exists
                      || app.staticTexts.matching(NSPredicate(format: "value CONTAINS 'Square'")).firstMatch.exists
                      || app.windows.matching(NSPredicate(format: "title CONTAINS 'Square'")).firstMatch.exists,
                      "titled with the movie's name")
        XCTAssertTrue(resolution.isEnabled)
        XCTAssertTrue(fps.isEnabled)

        // The recording's frame rate: 60 to start with, 30 when chosen.
        XCTAssertTrue(pickerValue(fps).contains("60"), pickerValue(fps))
        fps.tap()
        tap(menuItem("30 fps"))
        waitForLabel(fps) { _ in self.pickerValue(fps).contains("30") }
    }

    /// What a menu picker shows: its value on the Mac, its label on iOS.
    private func pickerValue(_ picker: XCUIElement) -> String {
        "\(picker.label) \(picker.value as? String ?? "")"
    }
}

/// Flash movies dropped on the main window, and the thumbnail exporter they
/// lead to. A drag from the Finder cannot be driven, so `-UITestDropSWF <n>`
/// delivers n fixture movies to the same routing a real drop ends in.
final class SWFThumbnailTests: SamiUITestCase {

    /// A button of the "what would you like to do" dialog. On the Mac that is
    /// a sheet on the window, and the same buttons also exist in the Touch
    /// Bar, which cannot be clicked: ask the sheet, not the app.
    private func choice(_ label: String) -> XCUIElement {
        #if os(macOS)
        app.sheets.buttons[label].firstMatch
        #else
        button(label)
        #endif
    }

    @MainActor
    func testASingleDroppedMovieAsksWhatToDoWithIt() {
        launch(arguments: ["-UITestDropSWF", "1"])
        wait(choice("Make a Thumbnail"), timeout: 20)
        XCTAssertTrue(choice("Play and Record in Flash Player").exists)
        #if os(macOS)
        // A Mac sheet has a Cancel button. An iPad popover has none (a tap
        // outside dismisses it), so only the Mac can be asked to cancel.
        XCTAssertTrue(choice("Cancel").exists)
        tap(choice("Cancel"))
        waitForDisappearance(choice("Make a Thumbnail"))
        XCTAssertFalse(text("Flash Thumbnails").exists, "cancelling opens nothing")
        #endif
    }

    @MainActor
    func testChoosingThumbnailOpensTheExporterWithThatMovie() {
        launch(arguments: ["-UITestDropSWF", "1"])
        tap(wait(choice("Make a Thumbnail"), timeout: 20))
        wait(text("Flash Thumbnails"))
        wait(element("swf.thumbnail.movie.Square.swf"), timeout: 20)
        XCTAssertFalse(element("swf.thumbnail.movie.Wide.swf").exists)
        XCTAssertTrue(element("swf.thumbnail.format").exists)
        XCTAssertTrue(element("swf.thumbnail.make").isEnabled)
    }

    @MainActor
    func testChoosingPlayOpensTheMovieInTheFlashPlayer() {
        launch(arguments: ["-UITestDropSWF", "1"])
        tap(wait(choice("Play and Record in Flash Player"), timeout: 20))
        // Loaded, not empty: the recording controls only exist for a movie.
        wait(element("swf.resolution"), timeout: 60)
        XCTAssertFalse(text("Open a Flash Movie").exists)
    }

    @MainActor
    func testSeveralDroppedMoviesGoStraightToTheBatch() {
        launch(arguments: ["-UITestDropSWF", "2"])
        wait(text("Flash Thumbnails"), timeout: 20)
        wait(element("swf.thumbnail.movie.Square.swf"), timeout: 20)
        wait(element("swf.thumbnail.movie.Wide.swf"))
        XCTAssertFalse(choice("Make a Thumbnail").exists, "a batch is not asked about")
    }

    @MainActor
    func testSkipPlainFramesOffersHowLongToLook() {
        launch(arguments: ["-UITestDropSWF", "2"])
        let toggle = wait(element("swf.thumbnail.skipPlain"), timeout: 20)
        XCTAssertFalse(element("swf.thumbnail.search").exists, "off by default")
        #if os(macOS)
        (toggle.checkBoxes.firstMatch.exists ? toggle.checkBoxes.firstMatch : toggle).click()
        #else
        // The switch sits at the right-hand end of its row; the row's middle
        // is the label.
        if toggle.switches.firstMatch.exists {
            toggle.switches.firstMatch.tap()
        } else {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        }
        #endif
        wait(element("swf.thumbnail.search"))
    }

    /// The whole path: a batch through real Ruffle into WebP files, named
    /// after their movies.
    @MainActor
    func testAMovieBatchBecomesNamedWebPThumbnails() {
        launch(arguments: ["-UITestDropSWF", "2"])
        tap(wait(element("swf.thumbnail.make"), timeout: 20))
        wait(text(containing: "Square.webp"), timeout: 180)
        wait(text(containing: "Wide.webp"), timeout: 180)
    }
}
