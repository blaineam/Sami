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
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-NSQuitAlwaysKeepsWindows", "NO"]
        #endif
        app.launch()
        self.app = app
        #if os(macOS)
        app.activate()
        openMainWindowIfMissing()
        #endif
        return app
    }

    #if os(macOS)
    /// A launch this test runner starts comes up with no main window — only
    /// the menu bar — on this Mac (macOS 27): AppKit restores nothing and
    /// SwiftUI opens nothing. ⌘N (File ▸ New Window) opens the same window a
    /// normal launch shows, so every test still starts from it. A keystroke
    /// rather than a menu click: a click aimed at a menu that redraws under
    /// it can land on another item.
    @MainActor
    private func openMainWindowIfMissing() {
        if app.windows.firstMatch.waitForExistence(timeout: 15) { return }
        app.activate()
        app.typeKey("n", modifierFlags: .command)
        _ = app.windows.firstMatch.waitForExistence(timeout: timeout)
    }
    #endif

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
            return predicate(element.text)
        }, evaluatedWith: element)
        XCTAssertEqual(XCTWaiter().wait(for: [matched], timeout: timeout ?? self.timeout), .completed,
                       "label never matched; last: \(element.exists ? element.text : "<missing>")",
                       file: file, line: line)
    }

    /// Visible text, matched exactly.
    ///
    /// On iOS that is a static text. On the Mac a static text's words are its
    /// value, and the texts inside a button or a check box are folded into
    /// its label ("Backup Location, Not Set"), so those count too.
    func text(_ value: String) -> XCUIElement {
        #if os(macOS)
        let folded = NSPredicate(format: """
            label == %@ OR value == %@ OR label BEGINSWITH %@ OR label ENDSWITH %@ OR label CONTAINS %@
            """, value, value, "\(value), ", ", \(value)", ", \(value), ")
        return app.descendants(matching: .any).matching(folded).firstMatch
        #else
        return app.staticTexts[value].firstMatch
        #endif
    }

    /// Visible text containing `fragment`.
    func text(containing fragment: String) -> XCUIElement {
        // The words are the label on iOS; on the Mac the value, or part of
        // the label of the button they sit in.
        #if os(macOS)
        // Only a static text's value is sure to be a string.
        app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@ OR (elementType == %d AND value CONTAINS %@)",
            fragment, XCUIElement.ElementType.staticText.rawValue, fragment)).firstMatch
        #else
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", fragment, fragment)).firstMatch
        #endif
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
        // A menu opened from a control in a window, not the menu bar's item
        // of the same title (Edit ▸ Select All, Edit ▸ Delete).
        let inWindow = app.windows.descendants(matching: .menuItem)[label].firstMatch
        return inWindow.waitForExistence(timeout: 3) ? inWindow : app.menuItems[label].firstMatch
        #else
        return app.buttons[label].firstMatch
        #endif
    }

    /// An alert: an alert on iOS; on the Mac, SwiftUI shows one as a sheet
    /// or a dialog.
    func alert(_ title: String) -> XCUIElement {
        #if os(macOS)
        // The sheet that says `title` — the innermost one, since an alert
        // over a sheet (the task editor) sits inside it.
        let titled = NSPredicate(format: "label == %@ OR (elementType == %d AND value == %@)",
                                 title, XCUIElement.ElementType.staticText.rawValue, title)
        let sheets = app.sheets.containing(titled)
        if sheets.firstMatch.waitForExistence(timeout: 5) {
            return sheets.element(boundBy: max(sheets.count - 1, 0))
        }
        let dialogs = app.dialogs.containing(titled)
        return dialogs.firstMatch.exists ? dialogs.firstMatch : app.sheets.firstMatch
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

extension XCUIElement {
    /// What the element reads as: its label on iOS. On the Mac a static
    /// text's words are its value and its label is empty.
    var text: String {
        if !label.isEmpty { return label }
        return value as? String ?? ""
    }
}

#if os(macOS)
extension XCUIElement {
    /// The same gesture the iOS tests use, as a click.
    func tap() { click() }
}
#endif
