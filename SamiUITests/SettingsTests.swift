//
//  SettingsTests.swift
//  SamiUITests
//
//  App-wide settings: every section opens onto its controls, a change shows
//  in the section's summary and survives closing the sheet, and About leads
//  to the licences.
//

import XCTest

final class SettingsTests: SamiUITestCase {

    @MainActor
    func testEachSectionOpensOntoItsControls() {
        openSettings()
        wait(text("App Settings"))

        expand("bolt.slash")
        wait(app.switches["Pause in Low Power Mode"].exists
             ? app.switches["Pause in Low Power Mode"] : control("Pause in Low Power Mode"))

        expand("speedometer")
        wait(element("settings.cpuUsage"))

        #if os(iOS)
        expand("clock.arrow.circlepath")
        wait(control("Run Scheduled Tasks in the Background"))
        #else
        expand("menubar.rectangle")
        wait(control("Keep running when window is closed"))
        expand("arrow.down.circle")
        wait(text(containing: "the Lathe downloader will save what it fetches"))
        #endif

        expand("tag")
        wait(text(containing: "Edit Tags can look up titles"))

        expand("info.circle")
        wait(element("settings.ack"))
    }

    @MainActor
    func testCPUUsageShowsInTheSummaryAndIsKept() {
        openSettings()
        let header = wait(element("settings.section.speedometer"))
        XCTAssertTrue(header.text.contains("Normal, auto concurrency"), header.label)

        header.tap()
        let picker = wait(element("settings.cpuUsage"))
        segment("Maximum", of: picker).tap()
        wait(text("Run as fast as possible — best for overnight batches."))
        header.tap()
        waitForLabel(header) { $0.contains("Maximum, auto concurrency") }

        closeSettings()
        openSettings()
        waitForLabel(element("settings.section.speedometer")) { $0.contains("Maximum, auto concurrency") }
    }

    @MainActor
    func testRunConditionGatesShowInTheSummary() {
        openSettings()
        let header = wait(element("settings.section.bolt.slash"))
        // On by default: Low Power Mode, metered networks and Low Data Mode.
        XCTAssertTrue(header.text.hasSuffix("LPM, metered, low data"), header.label)
        header.tap()
        flip(control("Require external power"))
        flip(control("Pause in Low Power Mode"))
        header.tap()
        waitForLabel(header) { $0.hasSuffix("power, metered, low data") }
    }

    @MainActor
    func testAboutLeadsToTheLicences() {
        openSettings()
        expand("info.circle")
        tap(element("settings.ack"))
        wait(text(containing: "Sami is built on open-source software."))
        let licence = app.buttons["Licence Text"].firstMatch
        tap(licence)
        // The licence itself, verbatim: long, and about permission.
        let body = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'permission' OR label CONTAINS[c] 'license' OR label CONTAINS[c] 'licence' OR value CONTAINS[c] 'permission' OR value CONTAINS[c] 'license' OR value CONTAINS[c] 'licence'")).firstMatch
        wait(body)
        XCTAssertGreaterThan(body.text.count, 200)
    }

    @MainActor
    func testATMDbKeyIsKeptAndCanBeRemoved() {
        openSettings()
        let header = element("settings.section.tag")
        scrollIntoView(header)
        XCTAssertTrue(header.text.contains("No key"), header.label)
        header.tap()
        let field = app.secureTextFields["TMDb API key"].firstMatch
        tap(field)
        // A made-up key, kept in the UI-test launch's own Keychain service.
        field.typeText("ui-test-not-a-real-key")
        // On an iPad's shorter form sheet the keyboard can leave Save below
        // the visible part of the list.
        scrollIntoView(button("Save Key"))
        tapWhenReady(button("Save Key"))
        wait(text("A key is saved in the keychain, on this device only."))
        XCTAssertFalse(field.exists, "a saved key is never shown again")

        tap(button("Remove Key"))
        wait(app.secureTextFields["TMDb API key"].firstMatch)
        header.tap()
        waitForLabel(header) { $0.contains("No key") }
    }

    @MainActor
    func testStatisticsSectionShowsTheTotals() {
        openSettings()
        let header = element("settings.section.chart.bar")
        scrollIntoView(header)
        waitForLabel(header) { $0.contains("42 items optimized") }
        header.tap()
        let total = wait(element("stat.Total Optimized"))
        XCTAssertEqual(total.text, "42 items")
        XCTAssertEqual(element("stat.Compression Ratio").text, "75%")
        scrollIntoView(button("Clear Optimization History"))
        XCTAssertTrue(control("Sync to iCloud across devices").exists)
    }

    // MARK: - Helpers

    @MainActor
    private func openSettings() {
        if app == nil {
            launch()
            waitForTaskList()
        }
        chooseFromMenu("menu.settings")
        wait(element("settings.section.speedometer"))
    }

    private func closeSettings() {
        tapDone()
        waitForDisappearance(element("settings.section.speedometer"))
    }

    private func expand(_ icon: String) {
        let header = element("settings.section.\(icon)")
        scrollIntoView(header)
        header.tap()
    }

    private func control(_ label: String) -> XCUIElement {
        #if os(macOS)
        return app.checkBoxes[label].firstMatch.exists ? app.checkBoxes[label].firstMatch : app.switches[label].firstMatch
        #else
        return app.switches[label].firstMatch
        #endif
    }

    private func flip(_ toggle: XCUIElement) {
        wait(toggle)
        #if os(macOS)
        toggle.click()
        #else
        if toggle.switches.firstMatch.exists {
            toggle.switches.firstMatch.tap()
        } else {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        }
        #endif
    }

    private func scrollIntoView(_ element: XCUIElement) {
        wait(element)
        var attempts = 0
        while !element.isHittable && attempts < 8 {
            #if os(iOS)
            app.swipeUp()
            #else
            app.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -200)
            #endif
            attempts += 1
        }
    }
}
