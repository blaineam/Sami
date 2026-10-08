//
//  MacWindowTests.swift
//  SamiUITests
//
//  What only the Mac has: the Settings window behind ⌘, and the tools that
//  open windows of their own rather than sheets.
//

#if os(macOS)

import XCTest

final class MacWindowTests: SamiUITestCase {

    @MainActor
    func testCommandCommaOpensTheSettingsWindow() {
        launch()
        waitForTaskList()
        app.typeKey(",", modifierFlags: .command)
        wait(text("App Settings"))
        wait(element("settings.section.menubar.rectangle"))
    }

    @MainActor
    func testTheTagsCardOpensTheTagEditorWindow() {
        launch()
        waitForTaskList()
        tap(element("tool.tags"))
        wait(app.windows["Tag Editor"])
        wait(element("tags.item.Clip.mp4"), timeout: 40)
    }

    @MainActor
    func testTheFlashCardOpensThePlayerWindow() {
        launch()
        waitForTaskList()
        tap(element("tool.swf"))
        wait(app.windows["Flash Player"])
        wait(text("Open a Flash Movie"))
    }

    @MainActor
    func testThePreviewWindowSaysNothingIsSelected() {
        launch()
        waitForTaskList()
        let windowMenu = app.menuBars.menuBarItems["Window"]
        tap(windowMenu)
        tap(windowMenu.menuItems["Preview"])
        wait(text("No Preview Selected"))
    }
}

#endif
