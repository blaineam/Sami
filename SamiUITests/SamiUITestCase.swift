//
//  SamiUITestCase.swift
//  SamiUITests
//
//  The base every UI test launches Sami from: the app's DEBUG-only UI-test
//  mode (-UITestMode), which keeps tasks, bookmarks, settings and statistics
//  away from the person's real ones, writes small fixture files, never asks
//  for Photos or notification access and turns animations off. Every launch
//  starts from the same state, so no test depends on another.
//

import XCTest

class SamiUITestCase: XCTestCase {
    /// Names the populated scenario seeds (SamiUITestMode.Names in the app).
    enum Fixture {
        static let folderTask = "Folder Photos"
        static let photosTask = "Video Compression"
        static let shortcutJob = "Shortcut Clip"
        static let folderFiles = ["Beach.jpg", "Forest.jpg", "Harbour.jpg", "Diagram.png", "Notes.pdf"]
    }

    var app: XCUIApplication!

    /// Long enough for a cold launch on a loaded machine; most waits return
    /// far sooner.
    let timeout: TimeInterval = 20

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    override func tearDownWithError() throws {
        app?.terminate()
        app = nil
    }

    /// Launches Sami in UI-test mode.
    /// - Parameters:
    ///   - scenario: `populated` (three tasks, run history, statistics) or `empty`.
    ///   - open: a screen to open straight away (`-UITestOpen`).
    ///   - arguments: any other launch arguments.
    @MainActor
    @discardableResult
    func launch(scenario: String = "populated", open: String? = nil, arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestMode", "-UITestScenario", scenario,
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
            + (open.map { ["-UITestOpen", $0] } ?? [])
            + arguments
        #if os(macOS)
        // No windows restored from the last launch: each test starts from
        // the main window alone.
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        #endif
        app.launch()
        self.app = app
        #if os(macOS)
        app.activate()
        #endif
        return app
    }

    // MARK: - Finding things

    /// Anything with this accessibility identifier.
    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    /// Waits for `element` and fails the test if it never appears.
    @discardableResult
    func wait(_ element: XCUIElement, timeout: TimeInterval? = nil,
              file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        if !element.waitForExistence(timeout: timeout ?? self.timeout) {
            // What was on screen instead, in the log and the result bundle.
            let screen = app.debugDescription
            print("UI-TEST SCREEN when \(element) never appeared:\n\(screen)")
            let attachment = XCTAttachment(string: screen)
            attachment.name = "Screen"
            attachment.lifetime = .keepAlways
            add(attachment)
            XCTFail("never appeared: \(element)", file: file, line: line)
        }
        return element
    }

    /// Waits for `element` to go away.
    func waitForDisappearance(_ element: XCUIElement, timeout: TimeInterval? = nil,
                              file: StaticString = #filePath, line: UInt = #line) {
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: element)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: timeout ?? self.timeout), .completed,
                       "never went away: \(element)", file: file, line: line)
    }

    /// Waits until `element`'s label satisfies `predicate`.
    func waitForLabel(_ element: XCUIElement, timeout: TimeInterval? = nil,
                      file: StaticString = #filePath, line: UInt = #line,
                      _ predicate: @escaping (String) -> Bool) {
        let matched = expectation(for: NSPredicate { object, _ in
            guard let element = object as? XCUIElement, element.exists else { return false }
            return predicate(element.label)
        }, evaluatedWith: element)
        XCTAssertEqual(XCTWaiter().wait(for: [matched], timeout: timeout ?? self.timeout), .completed,
                       "label never matched; last: \(element.exists ? element.label : "<missing>")",
                       file: file, line: line)
    }

    /// Visible text, matched exactly.
    func text(_ value: String) -> XCUIElement {
        app.staticTexts[value].firstMatch
    }

    /// Visible text containing `fragment`.
    func text(containing fragment: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", fragment)).firstMatch
    }

    func button(_ label: String) -> XCUIElement {
        app.buttons[label].firstMatch
    }

    /// Taps `element` once it exists.
    func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        wait(element, file: file, line: line)
        element.tap()
    }

    /// Taps `element` once it can be hit and is enabled. For a control
    /// right after typing: the keyboard coming up moves an iPad's form sheet,
    /// and a tap aimed before it settles lands where the control was.
    func tapWhenReady(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let ready = expectation(for: NSPredicate(format: "isHittable == true AND isEnabled == true"),
                                evaluatedWith: element)
        guard XCTWaiter().wait(for: [ready], timeout: timeout) == .completed else {
            let state = element.exists ? "hittable \(element.isHittable), enabled \(element.isEnabled), frame \(element.frame)" : "missing"
            print("UI-TEST SCREEN when \(element) was not ready (\(state)):\n\(app.debugDescription)")
            XCTFail("never ready to tap: \(element) (\(state))", file: file, line: line)
            return
        }
        element.tap()
    }

    /// One segment of a segmented picker: a button on iOS, a radio button
    /// on the Mac.
    func segment(_ label: String, of picker: XCUIElement) -> XCUIElement {
        #if os(macOS)
        let radio = picker.radioButtons[label].firstMatch
        return radio.exists ? radio : picker.buttons[label].firstMatch
        #else
        return picker.buttons[label].firstMatch
        #endif
    }

    /// An item of a menu that is open: a menu item on the Mac, a button on iOS.
    func menuItem(_ label: String) -> XCUIElement {
        #if os(macOS)
        return app.menuItems[label].firstMatch
        #else
        return app.buttons[label].firstMatch
        #endif
    }

    /// An alert: an alert on iOS; on the Mac, SwiftUI shows one as a sheet
    /// or a dialog.
    func alert(_ title: String) -> XCUIElement {
        #if os(macOS)
        let sheet = app.sheets.firstMatch
        if sheet.waitForExistence(timeout: 2) { return sheet }
        return app.dialogs.firstMatch
        #else
        return app.alerts[title].firstMatch
        #endif
    }

    // MARK: - The main screen

    /// The task list is up: its Tools header is drawn.
    func waitForTaskList(file: StaticString = #filePath, line: UInt = #line) {
        wait(text("Tools"), file: file, line: line)
    }

    /// Opens the toolbar's overflow menu and picks `item` (a `menu.*` id).
    func chooseFromMenu(_ item: String, file: StaticString = #filePath, line: UInt = #line) {
        tap(element("toolbar.menu"), file: file, line: line)
        let byIdentifier = element(item)
        if byIdentifier.waitForExistence(timeout: 3) {
            byIdentifier.tap()
            return
        }
        // A menu item can surface without its identifier (an AppKit menu);
        // its title is the same everywhere in this English run.
        let titles = ["menu.settings": "Settings", "menu.statistics": "Statistics",
                      "menu.reviewQueue": "Review Queue", "menu.browseBackups": "Browse Backups",
                      "menu.clearHistory": "Clear History"]
        tap(menuItem(titles[item] ?? item), file: file, line: line)
    }

    /// The Done button of the frontmost sheet.
    func tapDone(file: StaticString = #filePath, line: UInt = #line) {
        tap(button("Done"), file: file, line: line)
    }

    var isMac: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    var isPad: Bool {
        #if os(iOS)
        return UIDevice.current.userInterfaceIdiom == .pad
        #else
        return false
        #endif
    }
}

#if os(macOS)
extension XCUIElement {
    /// The same gesture the iOS tests use, as a click.
    func tap() { click() }
}
#endif
