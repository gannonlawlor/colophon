import XCTest

/// The test server and editor account, passed in by `scripts/test-ui.sh` from the untracked
/// `.env.test`. `nil` when the tests run some other way (they skip).
struct TestServerAccount {
    let url: String
    let username: String
    let password: String

    static var fromEnvironment: TestServerAccount? {
        let environment = ProcessInfo.processInfo.environment
        guard let url = environment["COLOPHON_UITEST_URL"], !url.isEmpty,
              let username = environment["COLOPHON_UITEST_USER"],
              let password = environment["COLOPHON_UITEST_PASSWORD"]
        else { return nil }
        return TestServerAccount(url: url, username: username, password: password)
    }
}

extension XCUIApplication {
    /// The first element with this accessibility identifier, of any type.
    func element(_ identifier: String) -> XCUIElement {
        descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    func elements(_ identifier: String) -> XCUIElementQuery {
        descendants(matching: .any).matching(identifier: identifier)
    }

    /// The signed-out screen is showing: the first-run introduction or the connection form.
    @MainActor
    var showsSignedOutScreen: Bool {
        textFields["connection.serverURL"].exists || buttons["intro.skip"].exists
    }

    /// Skips the first-run introduction (shown once per install, before the connection form).
    @MainActor
    func passIntroductionIfShown() {
        let skip = buttons["intro.skip"]
        let server = textFields["connection.serverURL"]
        let shown = XCTWaiter().wait(for: [
            XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"), object: skip),
        ], timeout: server.exists ? 0.5 : 5)
        if shown == .completed { skip.tap() }
    }

    /// Fills the connection form and continues to the library. Costs one login on the server.
    @MainActor
    func signIn(_ account: TestServerAccount, file: StaticString = #filePath, line: UInt = #line) {
        passIntroductionIfShown()
        let server = textFields["connection.serverURL"]
        XCTAssertTrue(server.waitForExistence(timeout: 20), "connection screen", file: file, line: line)
        server.tap()
        server.typeText(account.url)

        let user = textFields["connection.username"]
        user.tap()
        user.typeText(account.username)

        let secret = secureTextFields["connection.password"]
        secret.tap()
        secret.typeText(account.password)

        // The form is long (sign-in method, headers, other addresses) and lazy: rows below
        // the fold do not exist until scrolled to.
        let connect = buttons["connection.connect"]
        for _ in 0..<6 where !(connect.exists && connect.isHittable) { swipeUp() }
        connect.tap()

        let continueButton = buttons["connection.continue"]
        let versionShown = element("connection.version").waitForExistence(timeout: 60)
        for _ in 0..<6 where !(continueButton.exists && continueButton.isHittable) { swipeUp() }
        if !continueButton.waitForExistence(timeout: 5) {
            let error = staticTexts["connection.error"]
            XCTFail("Validation did not succeed: \(error.exists ? error.label : "no error shown")", file: file, line: line)
        }
        XCTAssertTrue(versionShown, "server version shown", file: file, line: line)
        continueButton.tap()
        dismissSavePasswordPromptIfShown()
    }

    /// A bulk job report left unseen by an earlier run (the app shows it on launch) covers the
    /// library; close it.
    @MainActor
    func dismissEarlierJobReport(file: StaticString = #filePath, line: UInt = #line) {
        let reportDone = buttons["job.done"]
        if reportDone.waitForExistence(timeout: 2) {
            reportDone.tap()
            XCTAssertTrue(reportDone.waitForNonExistence(timeout: 5), "earlier job report dismissed", file: file, line: line)
        }
    }

    /// Waits for the library (signing in first when the app starts signed out) and switches it
    /// to the list layout.
    @MainActor
    func openLibraryList(_ account: TestServerAccount, file: StaticString = #filePath, line: UInt = #line) {
        let count = element("library.resultCount")
        let first = XCTWaiter().wait(for: [
            XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"), object: count),
        ], timeout: 15)
        if first != .completed, showsSignedOutScreen {
            signIn(account, file: file, line: line)
        }
        XCTAssertTrue(count.waitForExistence(timeout: 120), "library after sync", file: file, line: line)
        dismissEarlierJobReport(file: file, line: line)
        // Let the launch sync finish, so the local index matches the server (a book deleted
        // elsewhere, e.g. by an earlier upload test, is gone) before a test selects or counts.
        let synced = XCTWaiter().wait(for: [
            XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Updated just now"), object: element("sync.status")),
        ], timeout: 120)
        XCTAssertEqual(synced, .completed, "launch sync finished", file: file, line: line)
        if element("library.grid").exists {
            element("library.layoutToggle").tap()
        }
        XCTAssertTrue(element("library.list").waitForExistence(timeout: 10), "list layout", file: file, line: line)
    }

    /// The Library tab at its root: a second tap on the selected tab pops what is pushed there.
    @MainActor
    func openLibraryRoot(file: StaticString = #filePath, line: UInt = #line) {
        let library = tabBars.buttons["Library"].firstMatch
        XCTAssertTrue(library.waitForExistence(timeout: 10), "Library tab", file: file, line: line)
        library.tap()
        if !navigationBars["Library"].waitForExistence(timeout: 3) { library.tap() }
        XCTAssertTrue(navigationBars["Library"].waitForExistence(timeout: 10), "Library root", file: file, line: line)
    }

    /// Recently Added and Shelves open from the Library's Filters, unless they are switched on
    /// as tabs (off by default; `TabBarTests` switches them on and off again).
    @MainActor
    private func openLibraryPlace(_ place: String, tab: String, file: StaticString, line: UInt) {
        let ownTab = tabBars.buttons[tab].firstMatch
        if ownTab.exists {
            ownTab.tap()
            return
        }
        openLibraryRoot(file: file, line: line)
        let filters = buttons["library.filters"].firstMatch
        XCTAssertTrue(filters.waitForExistence(timeout: 10), "Filters", file: file, line: line)
        filters.tap()
        let row = element("filter.place.\(place)")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "\(place) under Filters", file: file, line: line)
        row.tap()
    }

    @MainActor
    func openRecentlyAdded(file: StaticString = #filePath, line: UInt = #line) {
        openLibraryPlace("recentlyAdded", tab: "Recently Added", file: file, line: line)
        XCTAssertTrue(element("recent.list").waitForExistence(timeout: 10), "Recently Added", file: file, line: line)
    }

    @MainActor
    func openShelves(file: StaticString = #filePath, line: UInt = #line) {
        openLibraryPlace("shelves", tab: "Shelves", file: file, line: line)
        XCTAssertTrue(element("shelves.new").waitForExistence(timeout: 10), "Shelves", file: file, line: line)
    }

    /// The Settings tab at its root.
    @MainActor
    func openSettingsRoot(file: StaticString = #filePath, line: UInt = #line) {
        let settings = tabBars.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 10), "Settings tab", file: file, line: line)
        settings.tap()
        if !navigationBars["Settings"].waitForExistence(timeout: 3) { settings.tap() }
        XCTAssertTrue(navigationBars["Settings"].waitForExistence(timeout: 10), "Settings root", file: file, line: line)
    }

    /// Opens a sub-screen from the Settings tab root.
    @MainActor
    func openSettingsSection(_ identifier: String, title: String, file: StaticString = #filePath, line: UInt = #line) {
        openSettingsRoot(file: file, line: line)
        let row = element(identifier)
        let tabBarTop = tabBars.firstMatch.exists ? tabBars.firstMatch.frame.minY : windows.firstMatch.frame.maxY
        let navBarBottom = navigationBars["Settings"].exists ? navigationBars["Settings"].frame.maxY : 0
        func isClear() -> Bool {
            row.exists && row.isHittable && row.frame.minY > navBarBottom + 4 && row.frame.maxY < tabBarTop - 8
        }
        for _ in 0..<6 where !isClear() { swipeUp() }
        for _ in 0..<6 where !isClear() { swipeDown() }
        XCTAssertTrue(row.waitForExistence(timeout: 10), "\(title) row in Settings", file: file, line: line)
        for _ in 0..<2 where !navigationBars[title].exists {
            row.tap()
            if navigationBars[title].waitForExistence(timeout: 5) { return }
        }
        XCTAssertTrue(navigationBars[title].waitForExistence(timeout: 10), "\(title) screen", file: file, line: line)
    }

    /// Replaces the library search text; an empty string clears it and ends the search.
    @MainActor
    func searchLibrary(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let field = searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "search field", file: file, line: line)
        field.tap()
        let clear = field.buttons["Clear text"]
        if clear.exists {
            clear.tap()
        } else if let current = field.value as? String, !current.isEmpty, current != field.placeholderValue {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        if text.isEmpty {
            let close = navigationBars.buttons.matching(NSPredicate(format: "label IN %@", ["Close", "Cancel"])).firstMatch
            if close.exists { close.tap() }
            XCTAssertTrue(element("library.layoutToggle").waitForExistence(timeout: 10), "search ended", file: file, line: line)
        } else {
            field.typeText(text)
        }
    }

    /// Clears a text field and types `text`.
    @MainActor
    func replaceText(in field: XCUIElement, with text: String) {
        // Tapping the far end puts the insertion point after the last character.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        if !keyboards.firstMatch.waitForExistence(timeout: 3) {
            // The first tap can land while the form is still settling after a scroll.
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
            _ = keyboards.firstMatch.waitForExistence(timeout: 5)
        }
        let current = field.value as? String ?? ""
        let placeholder = field.placeholderValue ?? ""
        let length = current == placeholder ? 0 : current.count
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: length + 2))
        if !text.isEmpty { field.typeText(text) }
    }

    /// iOS may offer to save the password once the login form disappears.
    @MainActor
    func dismissSavePasswordPromptIfShown() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let notNow = springboard.buttons["Not Now"]
        if notNow.waitForExistence(timeout: 3) {
            notNow.tap()
        }
    }
}

extension XCTestCase {
    /// Waits (without sleeping) until `predicate` holds for `element`.
    @MainActor
    func waitUntil(_ element: Any, _ format: String, _ arguments: CVarArg..., timeout: TimeInterval = 20,
                   _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        let predicate = NSPredicate(format: format, argumentArray: arguments)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        let result = XCTWaiter().wait(for: [expectation], timeout: timeout)
        if result != .completed {
            XCTFail("Timed out waiting for \(format) \(arguments) \(message)", file: file, line: line)
        }
    }

    /// The labels of the matched elements, in on-screen order.
    @MainActor
    func labels(of query: XCUIElementQuery) -> [String] {
        query.allElementsBoundByIndex.map(\.label)
    }
}
