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

    /// Waits for the signed-in app, signing in first when it starts signed out. The app opens
    /// on Home (the sidebar's Home on iPad).
    @MainActor
    func waitForHome(_ account: TestServerAccount? = nil, timeout: TimeInterval = 120,
                     file: StaticString = #filePath, line: UInt = #line) {
        let home = element("home.screen")
        if let account {
            let first = XCTWaiter().wait(for: [
                XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"), object: home),
            ], timeout: 15)
            if first != .completed, showsSignedOutScreen {
                signIn(account, file: file, line: line)
            }
        }
        XCTAssertTrue(home.waitForExistence(timeout: timeout), "Home after launch", file: file, line: line)
    }

    /// Shows the whole library (the Library tab; the sidebar's Library on iPad) and waits for
    /// its book count.
    @MainActor
    @discardableResult
    func showLibrary(timeout: TimeInterval = 30, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let tab = tabBars.buttons["Library"].firstMatch
        let row = element("sidebar.library")
        let shown = XCTWaiter().wait(for: [
            XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in tab.exists || row.exists }, object: nil),
        ], timeout: timeout)
        XCTAssertEqual(shown, .completed, "Library tab or sidebar row", file: file, line: line)
        let count = element("library.resultCount")
        // A tap can be lost to the system's late "Save Password?" prompt after a sign-in.
        for _ in 0..<3 where !count.exists {
            if tab.exists { tab.tap() } else { row.tap() }
            if count.waitForExistence(timeout: 8) { break }
            dismissSavePasswordPromptIfShown()
        }
        XCTAssertTrue(count.waitForExistence(timeout: timeout), "library", file: file, line: line)
        return count
    }

    /// Waits for the library (signing in first when the app starts signed out) and switches it
    /// to the list layout.
    @MainActor
    func openLibraryList(_ account: TestServerAccount, file: StaticString = #filePath, line: UInt = #line) {
        waitForHome(account, file: file, line: line)
        dismissEarlierJobReport(file: file, line: line)
        // Let the launch sync finish, so the local index matches the server (a book deleted
        // elsewhere, e.g. by an earlier upload test, is gone) before a test selects or counts.
        waitForSyncUpdated(timeout: 120, file: file, line: line)
        showLibrary(timeout: 120, file: file, line: line)
        setLibraryLayout("list", file: file, line: line)
    }

    /// Opens the "…" menu of the library, the Search tab or a collection.
    @MainActor
    func openLibraryMenu(file: StaticString = #filePath, line: UInt = #line) {
        let more = buttons["library.more"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 10), "the … menu", file: file, line: line)
        more.tap()
    }

    /// An item of the open "…" menu, by identifier or (menus do not always carry it) by title.
    @MainActor
    func libraryMenuItem(_ identifier: String, title: String) -> XCUIElement {
        let byIdentifier = buttons[identifier].firstMatch
        if byIdentifier.waitForExistence(timeout: 3) { return byIdentifier }
        return buttons[title].firstMatch
    }

    /// Closes the open "…" menu without choosing anything.
    @MainActor
    func dismissLibraryMenu() {
        coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.92)).tap()
    }

    /// Chooses an item in the "…" menu.
    @MainActor
    func chooseInLibraryMenu(_ identifier: String, title: String, file: StaticString = #filePath, line: UInt = #line) {
        openLibraryMenu(file: file, line: line)
        let item = libraryMenuItem(identifier, title: title)
        XCTAssertTrue(item.waitForExistence(timeout: 10), "\(title) in the … menu", file: file, line: line)
        item.tap()
    }

    /// Opens the "…" menu on the book detail screen.
    @MainActor
    func openBookMenu(file: StaticString = #filePath, line: UInt = #line) {
        let more = buttons["detail.more"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 10), "the book detail … menu", file: file, line: line)
        more.tap()
    }

    /// An item of the open book detail "…" menu, by identifier or title.
    @MainActor
    func bookMenuItem(_ identifier: String, title: String) -> XCUIElement {
        libraryMenuItem(identifier, title: title)
    }

    /// Chooses an item in the book detail "…" menu.
    @MainActor
    func chooseInBookMenu(_ identifier: String, title: String, file: StaticString = #filePath, line: UInt = #line) {
        openBookMenu(file: file, line: line)
        let item = bookMenuItem(identifier, title: title)
        XCTAssertTrue(item.waitForExistence(timeout: 10), "\(title) in the book detail … menu", file: file, line: line)
        item.tap()
    }

    /// Switches the showing collection to `layout` ("list" or "grid") through the "…" menu.
    @MainActor
    func setLibraryLayout(_ layout: String, file: StaticString = #filePath, line: UInt = #line) {
        if !element("library.\(layout)").exists {
            chooseInLibraryMenu("library.layout.\(layout)", title: layout == "list" ? "List" : "Grid", file: file, line: line)
        }
        XCTAssertTrue(element("library.\(layout)").waitForExistence(timeout: 10), "\(layout) layout", file: file, line: line)
    }

    /// Starts selecting books: Select in the "…" menu (beside Sort while a search is active).
    @MainActor
    func beginSelection(file: StaticString = #filePath, line: UInt = #line) {
        let inline = buttons["library.select"].firstMatch
        if inline.exists, inline.isHittable {
            inline.tap()
        } else {
            chooseInLibraryMenu("library.select", title: "Select", file: file, line: line)
        }
        XCTAssertTrue(buttons["Select All"].firstMatch.waitForExistence(timeout: 10), "selection bar", file: file, line: line)
    }

    /// Opens the filter sheet: its button beside Sort while a search is active, otherwise
    /// Filters… in the "…" menu.
    @MainActor
    func openLibraryFilters(file: StaticString = #filePath, line: UInt = #line) {
        let inline = buttons["library.filters"].firstMatch
        if inline.exists, inline.isHittable {
            inline.tap()
        } else {
            chooseInLibraryMenu("library.filters", title: "Filters…", file: file, line: line)
        }
        XCTAssertTrue(element("filter.done").waitForExistence(timeout: 10), "filter sheet", file: file, line: line)
    }

    /// Chooses a sort or a direction by its title: in the Sort menu while a search is active,
    /// otherwise in the "…" menu, where the directions are one level down (behind a row that
    /// is titled with the current direction).
    @MainActor
    func chooseLibrarySort(_ option: String, file: StaticString = #filePath, line: UInt = #line) {
        let sortMenu = element("library.sortMenu")
        let isDirection = option.hasSuffix("First") || option.hasSuffix("to A") || option.hasSuffix("to Z")
        if sortMenu.exists, sortMenu.isHittable {
            sortMenu.tap()
        } else {
            openLibraryMenu(file: file, line: line)
            if isDirection {
                var order = buttons["library.sortOrder"].firstMatch
                if !order.waitForExistence(timeout: 3) {
                    let directions = ["Newest First", "Oldest First", "A to Z", "Z to A", "Series A to Z", "Series Z to A"]
                    order = buttons.matching(NSPredicate(format: "label IN %@", directions)).firstMatch
                }
                XCTAssertTrue(order.waitForExistence(timeout: 10), "sort direction row", file: file, line: line)
                if order.label == option {
                    // Already this direction.
                    dismissLibraryMenu()
                    return
                }
                order.tap()
            }
        }
        let button = buttons[option].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), "sort option \(option)", file: file, line: line)
        button.tap()
    }

    /// A tab at its root: a second tap on the selected tab pops what is pushed there.
    @MainActor
    func openTabRoot(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let tab = tabBars.buttons[name].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "\(name) tab", file: file, line: line)
        tab.tap()
        if !navigationBars[name].waitForExistence(timeout: 3) { tab.tap() }
        XCTAssertTrue(navigationBars[name].waitForExistence(timeout: 10), "\(name) root", file: file, line: line)
    }

    /// The Library tab at its root.
    @MainActor
    func openLibraryRoot(file: StaticString = #filePath, line: UInt = #line) {
        openTabRoot("Library", file: file, line: line)
    }

    /// Recently Added and Shelves open from their sections on Home (their sidebar rows on iPad).
    @MainActor
    private func openHomeSection(_ identifier: String, sidebar: String, file: StaticString, line: UInt) {
        let row = element(sidebar)
        if !tabBars.firstMatch.exists, row.exists {
            row.tap()
            return
        }
        openTabRoot("Home", file: file, line: line)
        let header = buttons[identifier].firstMatch
        let tabBarTop = tabBars.firstMatch.frame.minY
        func isClear() -> Bool { header.exists && header.isHittable && header.frame.maxY < tabBarTop - 8 }
        for _ in 0..<8 where !isClear() { element("home.screen").swipeUp(velocity: .slow) }
        XCTAssertTrue(isClear(), "\(identifier) on Home", file: file, line: line)
        header.tap()
    }

    @MainActor
    func openRecentlyAdded(file: StaticString = #filePath, line: UInt = #line) {
        openHomeSection("home.recentlyAdded", sidebar: "sidebar.recentlyAdded", file: file, line: line)
        XCTAssertTrue(element("recent.list").waitForExistence(timeout: 10), "Recently Added", file: file, line: line)
    }

    @MainActor
    func openShelves(file: StaticString = #filePath, line: UInt = #line) {
        openHomeSection("home.shelves", sidebar: "sidebar.shelves", file: file, line: line)
        XCTAssertTrue(element("shelves.new").waitForExistence(timeout: 10), "Shelves", file: file, line: line)
    }

    /// The Settings tab at its root (or the Settings sidebar row on iPad).
    @MainActor
    func openSettingsRoot(file: StaticString = #filePath, line: UInt = #line) {
        let sidebar = element("sidebar.settings")
        if !tabBars.firstMatch.exists, sidebar.exists {
            sidebar.tap()
            XCTAssertTrue(navigationBars["Settings"].waitForExistence(timeout: 10), "Settings root", file: file, line: line)
        } else {
            openTabRoot("Settings", file: file, line: line)
        }
    }

    /// Waits for the current sync to finish by reading the Sync section footer in Settings.
    @MainActor
    func waitForSyncUpdated(timeout: TimeInterval = 180, file: StaticString = #filePath, line: UInt = #line) {
        openSettingsRoot(file: file, line: line)
        let status = element("sync.status")
        for _ in 0..<8 where !status.exists { swipeUp() }
        let synced = XCTWaiter().wait(for: [
            XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Updated just now"), object: status),
        ], timeout: timeout)
        XCTAssertEqual(synced, .completed, "sync finished", file: file, line: line)
    }

    /// Scrolls the Settings list until a row is clear of the bars, and returns it. The list is lazy:
    /// a row further down does not exist until it is scrolled near.
    @MainActor
    @discardableResult
    func scrollToSettingsRow(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let row = element(identifier)
        let tabBarTop = tabBars.firstMatch.exists ? tabBars.firstMatch.frame.minY : windows.firstMatch.frame.maxY
        let banner = element("offline.banner")
        // The frame first: asking whether a row is hittable while the list has it clipped above
        // its top edge (under the server banner) is a test failure, not a "no".
        func isClear() -> Bool {
            guard row.exists else { return false }
            let bar = navigationBars["Settings"]
            let top = max(bar.exists ? bar.frame.maxY : 0, banner.exists ? banner.frame.maxY : 0)
            let frame = row.frame
            return frame.minY > top + 4 && frame.maxY < tabBarTop - 8 && row.isHittable
        }
        for _ in 0..<6 where !isClear() { swipeUp() }
        for _ in 0..<6 where !isClear() { swipeDown() }
        XCTAssertTrue(row.waitForExistence(timeout: 10), "\(identifier) in Settings", file: file, line: line)
        return row
    }

    /// Opens a sub-screen from the Settings tab root.
    @MainActor
    func openSettingsSection(_ identifier: String, title: String, file: StaticString = #filePath, line: UInt = #line) {
        openSettingsRoot(file: file, line: line)
        let row = scrollToSettingsRow(identifier, file: file, line: line)
        for _ in 0..<2 where !navigationBars[title].exists {
            row.tap()
            if navigationBars[title].waitForExistence(timeout: 5) { return }
        }
        XCTAssertTrue(navigationBars[title].waitForExistence(timeout: 10), "\(title) screen", file: file, line: line)
    }

    /// Searches the library: on the Search tab (in the Library's own field on iPad, which has
    /// no tab bar). An empty string ends the search and goes back to the whole Library.
    @MainActor
    func searchLibrary(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let searchTab = tabBars.buttons["Search"].firstMatch
        let usesTabs = searchTab.exists
        let field = searchFields.firstMatch
        if usesTabs, !text.isEmpty {
            if !searchTab.isSelected { searchTab.tap() }
            // A second tap on the selected tab pops what is pushed over the results.
            if !field.waitForExistence(timeout: 3) { searchTab.tap() }
        }
        if text.isEmpty, usesTabs, !field.exists {
            // Not searching (e.g. a book is open over the results): just go back to the Library.
            openLibraryRoot(file: file, line: line)
            return
        }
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
            if usesTabs { openLibraryRoot(file: file, line: line) }
            XCTAssertTrue(buttons["library.more"].firstMatch.waitForExistence(timeout: 10), "search ended", file: file, line: line)
        } else {
            // Return runs the search and puts the keyboard away; the field stays active.
            field.typeText(text + "\n")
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
