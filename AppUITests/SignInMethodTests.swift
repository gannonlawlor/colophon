import XCTest

/// Phase 7 B3 against the local test server: signing in without giving the app a password.
///
/// - Web page: through `test-server/gateway_fixture.py`, an SSO gateway stand-in in front of
///   CWA (scripts/test-ui.sh starts it on 127.0.0.1:18085). The address test detects the SSO
///   redirect and suggests the web page; the user signs in at the gateway and on CWA's form; the
///   library syncs through the gateway with the transferred cookies (covers, pages and book
///   details all need the gateway's cookie). When the gateway ends its sessions, the app asks to
///   sign in again and only the gateway step is repeated.
/// - Headers only: CWA's reverse-proxy header login, switched on by scripts/test-ui.sh for the
///   run (test-server/header_login.py) and restored afterwards.
final class SignInMethodTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private var environment: [String: String] { ProcessInfo.processInfo.environment }

    /// The button of the server's own sign-in form: CWA 4's, or CWA 5's web app.
    @MainActor
    private static func signInButton(_ web: XCUIElement) -> XCUIElement {
        web.buttons.matching(NSPredicate(format: "label IN %@", ["Login", "Open the library"])).firstMatch
    }

    @MainActor
    private func waitForLabel(_ element: XCUIElement, matching predicate: String, _ value: String, timeout: TimeInterval) -> Bool {
        XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label \(predicate) %@", value), object: element)],
                         timeout: timeout) == .completed
    }

    @MainActor
    private func type(_ text: String, into field: XCUIElement, _ name: String) {
        XCTAssertTrue(field.waitForExistence(timeout: 30), name)
        // Web fields can need a second tap once the keyboard (from the previous field) settles.
        for _ in 0..<3 {
            field.tap()
            if XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: field)],
                                timeout: 2) == .completed { break }
        }
        field.typeText(text)
    }

    /// Moves to the next web field with the keyboard's form toolbar (it covers fields lower on the
    /// page, so tapping them can land on the toolbar) and types.
    @MainActor
    private func typeInNextField(_ text: String, fallback field: XCUIElement, _ name: String, app: XCUIApplication) {
        let next = app.buttons["Next"]
        if next.exists, next.isEnabled {
            next.tap()
            app.typeText(text)
        } else {
            type(text, into: field, name)
        }
    }

    /// Taps a web form's submit button with the keyboard closed first. With the keyboard up, the
    /// button can lie under it while XCUITest still reports it hittable: the tap then types a letter
    /// into the focused password field instead of submitting (seen in the full UI run of
    /// 2026-12-10: CWA's Login button at y 574–622, the keyboard from y 590, 18 characters in the
    /// 17-character password field, and no login attempt in the server log).
    @MainActor
    private func submitWebForm(_ button: XCUIElement, app: XCUIApplication) {
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            let done = app.buttons["Done"].firstMatch
            if done.exists, done.isHittable { done.tap() }
            if !keyboard.waitForNonExistence(timeout: 5) {
                // The keyboard stayed: submit with Return in the focused field, which is what the button does.
                app.typeText("\n")
                return
            }
        }
        XCTAssertTrue(button.waitForExistence(timeout: 10), "submit button")
        button.tap()
    }

    /// Signs in on the gateway's own page in the sign-in sheet.
    @MainActor
    private func signInAtGateway(_ app: XCUIApplication, password: String) {
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.waitForExistence(timeout: 30), "sign-in page")
        XCTAssertTrue(web.staticTexts["Test Gateway"].waitForExistence(timeout: 30), "the gateway's page first")
        type("reader", into: web.textFields.firstMatch, "gateway account field")
        typeInNextField(password, fallback: web.secureTextFields.firstMatch, "gateway password field", app: app)
        submitWebForm(web.buttons["Continue"], app: app)
    }

    @MainActor
    func testWebSignInThroughAnSSOGatewayAndSigningInAgain() throws {
        guard let account = TestServerAccount.fromEnvironment,
              let gateway = environment["COLOPHON_UITEST_GATEWAY_URL"], !gateway.isEmpty,
              let gatewayPassword = environment["COLOPHON_UITEST_GATEWAY_PASSWORD"]
        else {
            throw XCTSkip("Run through scripts/test-ui.sh (it starts the gateway fixture).")
        }
        let app = XCUIApplication()
        app.launchEnvironment["COLOPHON_UITEST_RESET"] = "1"
        app.launch()
        app.passIntroductionIfShown()

        // 1. Detection: the address test sees the SSO redirect and suggests the web page.
        type(gateway, into: app.textFields["connection.serverURL"], "server address")
        app.buttons["connection.test"].tap()
        let suggestion = app.element("address.suggestion")
        XCTAssertTrue(suggestion.waitForExistence(timeout: 30), "a sign-in method is suggested")
        XCTAssertTrue(suggestion.label.contains("Web Page"), suggestion.label)
        XCTAssertTrue(app.staticTexts["Sent to a sign-in page"].exists)
        // The address report's longer explanations put the button below the fold, under the
        // keyboard from the address field: close the keyboard (Return does nothing else in the
        // address field) and scroll the button into view first.
        let returnKey = app.keyboards.buttons["Return"]
        // (A keyboard already sliding away still exists, off screen: tapping it fails.)
        if returnKey.exists, returnKey.isHittable { returnKey.tap() }
        _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 5)
        let use = app.buttons["connection.useSuggestion"]
        for _ in 0..<4 where !use.isHittable { app.swipeUp() }
        use.tap()
        XCTAssertTrue(app.secureTextFields["connection.password"].waitForNonExistence(timeout: 5), "no password field for a web sign-in")

        // 2. The web page: the gateway, then CWA's own form (the app never sees either password).
        app.buttons["connection.connect"].tap()
        signInAtGateway(app, password: gatewayPassword)
        let web = app.webViews.firstMatch
        // Wait for CWA's own form before typing. Right after Continue the gateway's page is still
        // on screen: typing then lands in its "Account" field, which goes away with the page, and
        // CWA receives an empty username (seen on 2026-12-10: `Login failed for user ""` in the
        // server log, after the test had tapped the gateway's field and typed "editor").
        XCTAssertTrue(web.staticTexts["Test Gateway"].waitForNonExistence(timeout: 30), "the gateway's page goes away")
        XCTAssertTrue(Self.signInButton(web).waitForExistence(timeout: 30), "CWA's sign-in form")
        type(account.username, into: web.textFields.firstMatch, "CWA username field")
        XCTAssertEqual(web.textFields.firstMatch.value as? String, account.username, "the username is in CWA's field")
        typeInNextField(account.password, fallback: web.secureTextFields.firstMatch, "CWA password field", app: app)
        submitWebForm(Self.signInButton(web), app: app)

        let continueButton = app.buttons["connection.continue"]
        // The result rows are at the end of a long form: scroll to them once they appear.
        _ = app.element("connection.version").waitForExistence(timeout: 60)
        for _ in 0..<6 where !(continueButton.exists && continueButton.isHittable) { app.swipeUp() }
        if !continueButton.waitForExistence(timeout: 5) {
            let status = app.element("browser.status")
            let error = app.staticTexts["connection.error"]
            XCTFail("Web sign-in did not finish: \(status.exists ? status.label : "") \(error.exists ? error.label : "")")
        }
        XCTAssertTrue(app.staticTexts["connection.version"].exists)
        continueButton.tap()
        app.dismissSavePasswordPromptIfShown()

        // 3. The library syncs through the gateway.
        app.waitForHome()
        app.dismissEarlierJobReport()
        app.waitForSyncUpdated(timeout: 180)
        app.showLibrary(timeout: 120)

        // 4. The gateway ends its sessions: the next sync asks to sign in again.
        var request = URLRequest(url: URL(string: gateway + "/_gateway/expire")!)
        request.httpMethod = "POST"
        let expired = expectation(description: "gateway sessions ended")
        URLSession.shared.dataTask(with: request) { _, response, _ in
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
            expired.fulfill()
        }.resume()
        wait(for: [expired], timeout: 10)

        app.tabBars.buttons["Settings"].tap()
        let syncNow = app.buttons["Sync Now"]
        for _ in 0..<6 where !(syncNow.exists && syncNow.isHittable) { app.swipeUp() }
        syncNow.tap()
        XCTAssertTrue(app.navigationBars["Sign In Again"].waitForExistence(timeout: 60), "asked to sign in again")
        // Only the gateway: CWA's session is still good and carried into the page.
        signInAtGateway(app, password: gatewayPassword)
        XCTAssertTrue(app.navigationBars["Sign In Again"].waitForNonExistence(timeout: 60), "the sheet closes once signed in")
        app.waitForSyncUpdated(timeout: 180)
    }

    @MainActor
    func testHeaderOnlySignIn() throws {
        guard let account = TestServerAccount.fromEnvironment,
              let header = environment["COLOPHON_UITEST_HEADER_NAME"], !header.isEmpty
        else {
            throw XCTSkip("Run through scripts/test-ui.sh (it switches CWA's reverse-proxy header login on for the run).")
        }
        let app = XCUIApplication()
        app.launchEnvironment["COLOPHON_UITEST_RESET"] = "1"
        app.launch()
        app.passIntroductionIfShown()

        type(account.url, into: app.textFields["connection.serverURL"], "server address")
        app.segmentedControls["connection.method"].buttons["Headers Only"].tap()
        XCTAssertFalse(app.secureTextFields["connection.password"].exists)
        // The form is long and lazy: the button exists only once scrolled near.
        let connectBefore = app.buttons["connection.connect"]
        for _ in 0..<4 where !connectBefore.exists { app.swipeUp() }
        XCTAssertTrue(connectBefore.exists, "the Connect button")
        XCTAssertFalse(connectBefore.isEnabled, "a header is needed first")
        let add = app.buttons["Add Header"]
        // Clear of the navigation bar: a button partly under it is "hittable", but the tap misses.
        func addIsClear() -> Bool { add.exists && add.frame.minY > app.navigationBars.firstMatch.frame.maxY + 8 && add.isHittable }
        for _ in 0..<4 where !addIsClear() { app.swipeDown(velocity: .slow) }
        for _ in 0..<4 where !addIsClear() { app.swipeUp(velocity: .slow) }
        add.tap()
        type(header, into: app.textFields["Header name"], "header name")
        type(account.username, into: app.textFields["Value"], "header value")
        let connect = app.buttons["connection.connect"]
        for _ in 0..<4 where !connect.isHittable { app.swipeUp() }
        connect.tap()

        let continueButton = app.buttons["connection.continue"]
        // The result rows are at the end of a long form: scroll to them once they appear.
        _ = app.element("connection.version").waitForExistence(timeout: 60)
        for _ in 0..<6 where !(continueButton.exists && continueButton.isHittable) { app.swipeUp() }
        if !continueButton.waitForExistence(timeout: 5) {
            let error = app.staticTexts["connection.error"]
            XCTFail("Header sign-in did not finish: \(error.exists ? error.label : "no error shown")")
        }
        continueButton.tap()
        app.waitForHome()
        app.dismissEarlierJobReport()
        app.waitForSyncUpdated(timeout: 180)
        app.showLibrary(timeout: 120)
    }
}
