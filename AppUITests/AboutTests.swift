import XCTest

/// Settings → About on the synthetic library (no server): version and build, and the licences.
final class AboutTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testAcknowledgementsListTheReaderAndItsFont() {
        let app = XCUIApplication()
        app.launchArguments += ["-ColophonSyntheticBooks", "30"]
        app.launch()
        XCTAssertTrue(app.element("library.resultCount").waitForExistence(timeout: 30), "synthetic library")
        app.openSettingsRoot()

        let version = app.element("settings.about.version")
        let acknowledgements = app.buttons["settings.about.acknowledgements"]
        for _ in 0..<8 where !acknowledgements.isHittable { app.swipeUp() }
        XCTAssertTrue(version.exists, "version row")
        XCTAssertTrue(acknowledgements.isHittable, "Acknowledgements row")
        acknowledgements.tap()

        XCTAssertTrue(app.navigationBars["Acknowledgements"].waitForExistence(timeout: 10))
        for name in ["swift-toolkit", "nuke", "grdb.swift", "swiftsoup"] {
            XCTAssertTrue(app.buttons["acknowledgement.\(name)"].waitForExistence(timeout: 5), name)
        }
        XCTAssertFalse(app.buttons["acknowledgement.gcdwebserver"].exists, "resolved but not shipped")
        app.buttons["acknowledgement.swift-toolkit"].tap()
        XCTAssertTrue(app.staticTexts["BSD 3-Clause License"].waitForExistence(timeout: 5)
                      || app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "BSD 3-Clause")).firstMatch.exists,
                      "Readium licence")
        XCTAssertTrue(app.staticTexts["AccessibleDfA (font)"].exists, "fonts bundled with Readium are listed under it")
    }
}
