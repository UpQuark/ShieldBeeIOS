//
//  SmokeTests.swift
//  ShieldBeeUITests
//
//  Milestone 0 — proves XCUITest launches the app and can drive it.
//  Elements are addressed by literal label text; accessibility identifiers come later.
//

import XCTest

final class SmokeTests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testLaunchShowsAllFourTabs() throws {
        let app = XCUIApplication()
        app.launch()

        for tab in ["Block", "Schedule", "Setup", "Settings"] {
            XCTAssertTrue(
                app.tabBars.buttons[tab].waitForExistence(timeout: 10),
                "Expected a \"\(tab)\" tab"
            )
        }
    }

    @MainActor
    func testAddingASiteShowsItInTheList() throws {
        let app = XCUIApplication()
        app.launch()

        app.tabBars.buttons["Block"].tap()

        let domain = "reddit.com"
        app.navigationBars.buttons["Add"].firstMatch.tap()

        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "Expected the Add Site alert")
        field.typeText(domain)
        app.alerts.buttons["Add"].tap()

        XCTAssertTrue(
            app.staticTexts[domain].waitForExistence(timeout: 5),
            "Expected \(domain) to appear in the blocked sites list"
        )
    }
}
