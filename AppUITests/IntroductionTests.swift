import XCTest

/// The first-run introduction and the connection form's guidance (release plan item 1.20).
/// No server: `COLOPHON_UITEST_SIGNED_OUT=1` starts signed out on throwaway in-memory state, and
/// About is reached on the synthetic library. Nothing is sent to any server.
final class IntroductionTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    private func launchSignedOut(_ arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["COLOPHON_UITEST_SIGNED_OUT"] = "1"
        app.launchArguments += arguments
        app.launch()
        return app
    }

    @MainActor
    private func screenshot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testFirstRunIntroductionLeadsToTheConnectionForm() {
        let app = launchSignedOut()
        XCTAssertTrue(app.element("intro.title").waitForExistence(timeout: 30), "introduction on first run")
        XCTAssertFalse(app.textFields["connection.serverURL"].exists, "the form comes after it")
        XCTAssertTrue(app.buttons["intro.skip"].exists, "skippable")
        XCTAssertTrue(app.staticTexts["Bring your own server"].exists)
        screenshot(app, "introduction-top")

        // What each permission unlocks, and where the sign-in is kept, further down.
        let keychain = app.staticTexts["Your sign-in stays on this device"]
        for _ in 0..<6 where !keychain.isHittable { app.swipeUp() }
        XCTAssertTrue(keychain.isHittable, "sign-in note")
        for permission in ["Download", "Edit", "Upload", "Admin"] {
            XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "\(permission):")).firstMatch.exists, permission)
        }
        XCTAssertTrue(app.element("intro.support").label.contains("Calibre-Web-Automated 4.x"), "support range")
        screenshot(app, "introduction-bottom")

        app.buttons["intro.continue"].tap()
        let server = app.textFields["connection.serverURL"]
        XCTAssertTrue(server.waitForExistence(timeout: 10), "connection form after the introduction")

        // A home server typed without http:// and port gets a hint; nothing is sent.
        server.tap()
        server.typeText("192.168.1.20")
        let hint = app.element("connection.addressHint")
        XCTAssertTrue(hint.waitForExistence(timeout: 5), "address hint")
        XCTAssertTrue(hint.label.contains("http://192.168.1.20:8083"), hint.label)
        screenshot(app, "connection-hint")

        app.buttons["connection.addressHelp"].tap()
        XCTAssertTrue(app.navigationBars["Which Address?"].waitForExistence(timeout: 10), "address help")
        XCTAssertTrue(app.staticTexts["On the same Wi-Fi"].exists || app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "On the same Wi-Fi")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "plain Calibre-Web")).firstMatch.exists,
                      "support range in the address help")
        screenshot(app, "address-help")
        app.buttons["addressHelp.done"].tap()
        XCTAssertTrue(server.waitForExistence(timeout: 5))
    }

    @MainActor
    func testSkipGoesStraightToTheForm() {
        let app = launchSignedOut()
        XCTAssertTrue(app.buttons["intro.skip"].waitForExistence(timeout: 30))
        app.buttons["intro.skip"].tap()
        XCTAssertTrue(app.textFields["connection.serverURL"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testIntroductionFromSettingsAbout() {
        let app = XCUIApplication()
        app.launchArguments += ["-ColophonSyntheticBooks", "30"]
        app.launch()
        XCTAssertTrue(app.element("library.resultCount").waitForExistence(timeout: 30), "synthetic library")
        app.openSettingsRoot()
        let row = app.buttons["settings.about.introduction"]
        for _ in 0..<8 where !row.isHittable { app.swipeUp() }
        XCTAssertTrue(row.isHittable, "Introduction under About")
        row.tap()
        XCTAssertTrue(app.element("intro.title").waitForExistence(timeout: 10), "introduction again")
        XCTAssertFalse(app.buttons["intro.skip"].exists, "nothing to skip from Settings")
        app.buttons["intro.continue"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 10), "back in Settings")
    }

    /// Screenshots for review: dark mode and the largest accessibility text size.
    @MainActor
    func testIntroductionAppearances() {
        var app = launchSignedOut(["-ColophonColorScheme", "dark"])
        XCTAssertTrue(app.element("intro.title").waitForExistence(timeout: 30))
        screenshot(app, "introduction-dark")
        app.buttons["intro.continue"].tap()
        XCTAssertTrue(app.textFields["connection.serverURL"].waitForExistence(timeout: 10))
        screenshot(app, "connection-dark")
        app.terminate()

        app = launchSignedOut(["-ColophonAccessibilityText", "YES"])
        XCTAssertTrue(app.element("intro.title").waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["intro.continue"].isHittable, "the button stays reachable at the largest size")
        screenshot(app, "introduction-accessibility-xxxl")
        for _ in 0..<4 { app.swipeUp() }
        screenshot(app, "introduction-accessibility-xxxl-scrolled")
        app.buttons["intro.continue"].tap()
        XCTAssertTrue(app.textFields["connection.serverURL"].waitForExistence(timeout: 10))
        screenshot(app, "connection-accessibility-xxxl")
    }
}
