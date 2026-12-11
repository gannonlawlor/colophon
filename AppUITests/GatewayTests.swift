import XCTest

/// Release plan 1.9: the connection life cycle through real sign-in gateways in front of CWA
/// (`test-server/gateways/`), run by `scripts/test-gateways.sh`, which starts nothing itself: it
/// reads the addresses of the fixtures that are up and skips the others.
///
/// Each test drives the whole life cycle the way a user would:
/// Test Address (certificate, detection and suggestion) → first sign-in → first sync → reading a
/// book (a download through the gateway) → an edit (CSRF through the proxy) → an upload (the
/// background session must carry the gateway's cookies or headers) → Kobo position requests →
/// the gateway's session ending → CWA's session ending → a second address without the gateway →
/// sign-out.
final class GatewayTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    private var environment: [String: String] { ProcessInfo.processInfo.environment }

    // MARK: - Fixtures

    /// One gateway setup from the environment (`COLOPHON_UITEST_GW_<NAME>_…`).
    struct Gateway {
        /// The fixture's name for the control endpoint (`authelia`, `authentik`, …).
        let fixture: String
        let url: String
        let user: String
        let password: String
        /// The words the gateway's own sign-in page shows (to know it is on screen).
        let pageMarker: String
    }

    private func gateway(_ key: String, fixture: String, marker: String) -> Gateway? {
        let name = fixture.uppercased().replacingOccurrences(of: "-", with: "_")
        guard let url = environment["COLOPHON_UITEST_GW_\(key)_URL"], !url.isEmpty,
              let user = environment["COLOPHON_UITEST_GW_\(name)_USER"],
              let password = environment["COLOPHON_UITEST_GW_\(name)_PASSWORD"]
        else { return nil }
        return Gateway(fixture: fixture, url: url, user: user, password: password, pageMarker: marker)
    }

    // MARK: - Tests

    /// Authelia (forward auth at Caddy, private CA): the gateway in front, then CWA's own form.
    /// No Kobo bypass at this address, so Kobo position requests are stopped and the app says so.
    @MainActor
    func testAutheliaInFrontOfCWALogin() async throws {
        guard let account = TestServerAccount.fromEnvironment,
              let gateway = gateway("AUTHELIA_A", fixture: "authelia", marker: "Sign in") else {
            throw XCTSkip("Run through scripts/test-gateways.sh with the Authelia fixture up.")
        }
        try await runLifeCycle(gateway, account: account, cwaFormFollows: true, koboPasses: false, product: "Authelia")
    }

    /// Authelia, single sign-on: the gateway passes Remote-User and CWA's reverse-proxy login
    /// trusts it, so the web page signs in at the gateway only. `/kobo/` is let through.
    @MainActor
    func testAutheliaSingleSignOn() async throws {
        guard let account = TestServerAccount.fromEnvironment,
              let gateway = gateway("AUTHELIA_B", fixture: "authelia", marker: "Sign in") else {
            throw XCTSkip("Run through scripts/test-gateways.sh with the Authelia fixture up.")
        }
        try await runLifeCycle(gateway, account: account, cwaFormFollows: false, koboPasses: true, product: "Authelia")
    }

    /// Authelia in front of CWA served under a path prefix (`/books/`, `X-Script-Name`): every
    /// route, the gateway's return address and CWA's own form keep the prefix.
    @MainActor
    func testAutheliaUnderAPathPrefix() async throws {
        guard let account = TestServerAccount.fromEnvironment,
              let gateway = gateway("AUTHELIA_PREFIX", fixture: "authelia", marker: "Sign in") else {
            throw XCTSkip("Run through scripts/test-gateways.sh with the Authelia fixture up.")
        }
        try await runLifeCycle(gateway, account: account, cwaFormFollows: true, koboPasses: false, product: "Authelia")
    }

    /// HTTP Basic auth at the reverse proxy (Caddy `basic_auth`, its own account) in front of CWA's
    /// own sign-in: Test Address diagnoses the proxy's password; Password plus Add Proxy Password
    /// signs in; the proxy's header reaches every request (covers, downloads, background upload)
    /// while CWA's Basic routes stay unused. `/kobo/` is exempt at the proxy.
    @MainActor
    func testHTTPBasicAtTheProxy() async throws {
        guard let account = TestServerAccount.fromEnvironment,
              let gateway = gateway("BASIC", fixture: "basic-auth", marker: "") else {
            throw XCTSkip("Run through scripts/test-gateways.sh with the basic-auth fixture up.")
        }
        app = XCUIApplication()
        app.launchEnvironment["COLOPHON_UITEST_RESET"] = "1"
        app.launchEnvironment["COLOPHON_UITEST_UPLOAD"] = "1"
        app.launch()
        let skip = app.buttons["intro.skip"]
        if skip.waitForExistence(timeout: 20) { skip.tap() }

        XCTContext.runActivity(named: "Test Address: certificate, then the proxy's password is diagnosed") { _ in
            type(gateway.url, into: app.textFields["connection.serverURL"], "server address")
            app.buttons["connection.test"].tap()
            let trust = app.buttons["address.trustCertificate"]
            if trust.waitForExistence(timeout: 30) {
                closeKeyboard()
                for _ in 0..<4 where !trust.isHittable { app.swipeUp() }
                trust.tap()
            }
            let line = app.staticTexts["The proxy asks for a password"]
            XCTAssertTrue(line.waitForExistence(timeout: 30), "the report line")
            let suggestion = app.element("address.suggestion")
            XCTAssertTrue(suggestion.exists && suggestion.label.contains("Add Proxy Password"), suggestion.label)
        }

        XCTContext.runActivity(named: "Add Proxy Password, then CWA's own password") { _ in
            closeKeyboard()
            let add = app.buttons["headers.proxyPassword"]
            for _ in 0..<6 where !(add.exists && add.isHittable) { app.swipeUp() }
            add.tap()
            let alert = app.alerts["Proxy Password"]
            XCTAssertTrue(alert.waitForExistence(timeout: 5))
            alert.textFields.firstMatch.tap()
            alert.textFields.firstMatch.typeText(gateway.user)
            alert.secureTextFields.firstMatch.tap()
            alert.secureTextFields.firstMatch.typeText(gateway.password)
            alert.buttons["Add"].tap()
            // The alert's secure field makes iOS offer to save the password: it covers the form.
            app.dismissSavePasswordPromptIfShown()
            for _ in 0..<6 where !app.textFields["connection.username"].isHittable { app.swipeDown() }
            type(account.username, into: app.textFields["connection.username"], "user name")
            type(account.password, into: app.secureTextFields["connection.password"], "password")
            closeKeyboard()
            let connect = app.buttons["connection.connect"]
            for _ in 0..<6 where !connect.isHittable { app.swipeUp() }
            connect.tap()
            let continueButton = app.buttons["connection.continue"]
            XCTAssertTrue(continueButton.waitForExistence(timeout: 60),
                          "signed in: \(app.staticTexts["connection.error"].exists ? app.staticTexts["connection.error"].label : "")")
            for _ in 0..<6 where !continueButton.isHittable { app.swipeUp() }
            continueButton.tap()
            app.dismissSavePasswordPromptIfShown()
        }

        try await exerciseLibrary(koboPasses: true)
        try await exerciseSessionsAddressesAndSignOut(gateway, account: account, cwaFormFollows: false,
                                                       behindGateway: true, passwordProfile: true)
    }

    /// oauth2-proxy in front of CWA with Dex as its OpenID Connect provider (plain HTTP on the
    /// LAN, another host): Dex's page, then CWA's own form. `/kobo/` is let through
    /// (`--skip-auth-route=^/kobo/`, the recipe in SUPPORT.md).
    @MainActor
    func testOAuth2ProxyWithDex() async throws {
        guard let account = TestServerAccount.fromEnvironment,
              let gateway = gateway("OIDC_PROXY", fixture: "oidc", marker: "Log in") else {
            throw XCTSkip("Run through scripts/test-gateways.sh with the oidc fixture up.")
        }
        // CWA's OAuth login is on in this fixture, so CWA only keeps sessions over HTTPS: the address
        // without the gateway is CWA through Caddy (https://cwa.gw.localhost), not plain HTTP.
        try await runLifeCycle(gateway, account: account, cwaFormFollows: true, koboPasses: true, product: "oauth2-proxy",
                               directURL: environment["COLOPHON_UITEST_GW_OIDC_CWA_URL"])
    }

    /// CWA's own "OpenID Connect" login (generic OIDC, Dex): no gateway in front, so Test Address
    /// sees CWA and Web Page is chosen by hand; the page's OpenID Connect button leads to Dex.
    @MainActor
    func testCWAOwnOpenIDConnectLogin() async throws {
        guard let account = TestServerAccount.fromEnvironment,
              let gateway = gateway("OIDC_CWA", fixture: "oidc", marker: "Log in") else {
            throw XCTSkip("Run through scripts/test-gateways.sh with the oidc fixture up.")
        }
        // No second address: the only other one is behind oauth2-proxy, and plain HTTP cannot hold
        // CWA's Secure session cookie (unit-tested: aSecureSessionCookieOverPlainHTTPIsExplained).
        try await runLifeCycle(gateway, account: account, cwaFormFollows: false, koboPasses: true, product: nil,
                               behindGateway: false, skipSecondAddress: true)
    }

    // MARK: - The life cycle

    /// - Parameter behindGateway: false for CWA's own OIDC login: Web Page is chosen by hand,
    ///   each sign-in starts with CWA's "OpenID Connect" button, and there is no gateway session.
    @MainActor
    private func runLifeCycle(_ gateway: Gateway, account: TestServerAccount, cwaFormFollows: Bool,
                              koboPasses: Bool, product: String?, behindGateway: Bool = true,
                              directURL: String? = nil, skipSecondAddress: Bool = false) async throws {
        app = XCUIApplication()
        app.launchEnvironment["COLOPHON_UITEST_RESET"] = "1"
        app.launchEnvironment["COLOPHON_UITEST_UPLOAD"] = "1"
        app.launch()
        // The first-run introduction can appear a moment after the connection form (and a fresh
        // simulator is slow to start): wait for it explicitly.
        let skip = app.buttons["intro.skip"]
        if skip.waitForExistence(timeout: 20) { skip.tap() }

        XCTContext.runActivity(named: "Test Address: certificate, then the gateway is detected") { _ in
            type(gateway.url, into: app.textFields["connection.serverURL"], "server address")
            app.buttons["connection.test"].tap()
            let trust = app.buttons["address.trustCertificate"]
            let suggestion = app.element("address.suggestion")
            XCTAssertTrue(trust.waitForExistence(timeout: 30) || suggestion.exists, "a certificate question or a suggestion")
            if trust.exists {
                closeKeyboard()
                for _ in 0..<4 where !trust.isHittable { app.swipeUp() }
                trust.tap()
            }
            if behindGateway {
                XCTAssertTrue(suggestion.waitForExistence(timeout: 30), "a sign-in method is suggested")
                XCTAssertTrue(suggestion.label.contains("Web Page"), suggestion.label)
                if let product { XCTAssertTrue(suggestion.label.contains(product), "names the gateway: \(suggestion.label)") }
                XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Sent to a sign-in page")).firstMatch.exists,
                              "the report line")
                closeKeyboard()
                let use = app.buttons["connection.useSuggestion"]
                for _ in 0..<4 where !use.isHittable { app.swipeUp() }
                use.tap()
            } else {
                // CWA answers: no gateway to detect. The OIDC button is on CWA's own page.
                let reached = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "4.0.8")).firstMatch
                XCTAssertTrue(reached.waitForExistence(timeout: 30), "CWA answers (its version in the report)")
                closeKeyboard()
                for _ in 0..<4 where !app.segmentedControls["connection.method"].isHittable { app.swipeDown() }
                app.segmentedControls["connection.method"].buttons["Web Page"].tap()
            }
            XCTAssertTrue(app.secureTextFields["connection.password"].waitForNonExistence(timeout: 5), "no password field")
        }

        XCTContext.runActivity(named: "First sign-in in the web page") { _ in
            let connect = app.buttons["connection.connect"]
            for _ in 0..<4 where !connect.isHittable { app.swipeUp() }
            connect.tap()
            if !behindGateway { tapOpenIDConnectButton() }
            signInAtGateway(gateway)
            if cwaFormFollows { signInOnCWAForm(account) }
            let continueButton = app.buttons["connection.continue"]
            _ = app.element("connection.version").waitForExistence(timeout: 60)
            for _ in 0..<6 where !(continueButton.exists && continueButton.isHittable) { app.swipeUp() }
            if !continueButton.waitForExistence(timeout: 5) {
                let status = app.element("browser.status")
                let error = app.staticTexts["connection.error"]
                XCTFail("Web sign-in did not finish: \(status.exists ? status.label : "") \(error.exists ? error.label : "")")
            }
            continueButton.tap()
            app.dismissSavePasswordPromptIfShown()
        }

        try await exerciseLibrary(koboPasses: koboPasses)
        try await exerciseSessionsAddressesAndSignOut(gateway, account: account, cwaFormFollows: cwaFormFollows,
                                                       behindGateway: behindGateway, directURL: directURL,
                                                       skipSecondAddress: skipSecondAddress)
    }

    /// First sync, a download, an edit (CSRF), Kobo requests and an upload, through the address.
    @MainActor
    private func exerciseLibrary(koboPasses: Bool) async throws {
        XCTContext.runActivity(named: "The first sync through the gateway") { _ in
            XCTAssertTrue(app.element("library.resultCount").waitForExistence(timeout: 120), "library through the gateway")
            app.dismissEarlierJobReport()
            waitForSyncUpdated()
        }

        XCTContext.runActivity(named: "Reading downloads the book through the gateway; an edit passes CSRF") { _ in
            openBook("Emma")
            let remove = app.buttons["detail.removeDownload"]
            if remove.waitForExistence(timeout: 3) { remove.tap() }
            let read = app.buttons["detail.read"]
            XCTAssertTrue(read.waitForExistence(timeout: 20), "Read button")
            read.tap()
            XCTAssertTrue(app.element("reader.content").waitForExistence(timeout: 90), "the book downloaded and opened")
            let offer = app.buttons["reader.banner.action"]
            if offer.waitForExistence(timeout: 4), offer.label == "Go There" { offer.tap() }
            app.buttons["reader.close"].tap()
            XCTAssertTrue(remove.waitForExistence(timeout: 15), "back on the book, downloaded")
            remove.tap()

            let toggle = app.buttons["detail.toggleRead"]
            XCTAssertTrue(toggle.waitForExistence(timeout: 10))
            waitUntil(toggle, "enabled == true", timeout: 30)
            let before = toggle.label
            let after = before == "Mark Read" ? "Mark Unread" : "Mark Read"
            toggle.tap()
            waitUntil(toggle, "label == %@", after, timeout: 30)
            waitUntil(toggle, "enabled == true", timeout: 30)
            toggle.tap()
            waitUntil(toggle, "label == %@", before, timeout: 30)
        }

        XCTContext.runActivity(named: "Kobo position requests") { _ in
            app.openSettingsRoot()
            let status = app.element("settings.reading.koboStatus")
            for _ in 0..<8 where !(status.exists && status.isHittable) { app.swipeUp() }
            XCTAssertTrue(status.waitForExistence(timeout: 10), "Kobo status in Settings")
            if koboPasses {
                XCTAssertTrue(status.label.contains("Linked"), "Kobo requests pass the gateway: \(status.label)")
            } else {
                XCTAssertTrue(status.label.contains("stops Kobo requests"), "the app names the gateway: \(status.label)")
            }
        }

        var uploaded = ""
        XCTContext.runActivity(named: "Upload through the background session") { _ in
            app.openLibraryRoot()
            // The search for the book read above keeps the toolbar hidden: end it first.
            let addBooks = app.buttons["library.addBooks"]
            if !addBooks.waitForExistence(timeout: 5) { app.searchLibrary("") }
            XCTAssertTrue(addBooks.waitForExistence(timeout: 10), "Add Books in the library's toolbar")
            addBooks.tap()
            let testBook = app.buttons["upload.testBook"]
            XCTAssertTrue(testBook.waitForExistence(timeout: 10), "Add Books")
            testBook.tap()
            let row = app.elements("upload.row").firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10), "upload row")
            waitUntil(row, "label CONTAINS %@", "In your library as", timeout: 180)
            if let start = row.label.range(of: "In your library as “"),
               let end = row.label.range(of: "”", range: start.upperBound..<row.label.endIndex) {
                uploaded = String(row.label[start.upperBound..<end.lowerBound])
            }
            app.buttons["upload.done"].tap()
        }
        if !uploaded.isEmpty {
            // Through the fixtures' control endpoint (calibredb in the CWA container): an admin
            // session over plain HTTP is impossible once CWA's OAuth login is on (Secure cookies).
            control("/cwa/delete-uploads")
        }
    }

    /// The gateway's and CWA's sessions ending, a second address without the gateway, sign-out.
    @MainActor
    private func exerciseSessionsAddressesAndSignOut(_ gateway: Gateway, account: TestServerAccount,
                                                     cwaFormFollows: Bool, behindGateway: Bool,
                                                     passwordProfile: Bool = false, directURL: String? = nil,
                                                     skipSecondAddress: Bool = false) async throws {
        if behindGateway && !passwordProfile { XCTContext.runActivity(named: "The gateway's session ends: only the gateway step again") { _ in
            control("/expire/\(gateway.fixture)")
            syncNowFromSettings()
            XCTAssertTrue(app.navigationBars["Sign In Again"].waitForExistence(timeout: 60), "asked to sign in again")
            signInAtGateway(gateway)
            XCTAssertTrue(app.navigationBars["Sign In Again"].waitForNonExistence(timeout: 60), "the sheet closes")
            app.openLibraryRoot()
            waitForSyncUpdated()
        } }

        XCTContext.runActivity(named: "CWA's session ends while the gateway's lasts") { _ in
            control("/cwa/end-sessions/\(account.username)")
            syncNowFromSettings()
            if passwordProfile {
                XCTAssertFalse(app.navigationBars["Sign In Again"].waitForExistence(timeout: 10),
                               "a password profile signs in again by itself")
            } else if !behindGateway {
                XCTAssertTrue(app.navigationBars["Sign In Again"].waitForExistence(timeout: 60), "asked to sign in again")
                tapOpenIDConnectButton()
                signInAtGateway(gateway)
                XCTAssertTrue(app.navigationBars["Sign In Again"].waitForNonExistence(timeout: 60), "the sheet closes")
            } else if cwaFormFollows {
                XCTAssertTrue(app.navigationBars["Sign In Again"].waitForExistence(timeout: 60), "asked to sign in again")
                signInOnCWAForm(account)
                XCTAssertTrue(app.navigationBars["Sign In Again"].waitForNonExistence(timeout: 60), "the sheet closes")
            }
            // With single sign-on the gateway's header signs CWA in again by itself.
            app.openLibraryRoot()
            waitForSyncUpdated()
        }

        if !skipSecondAddress { let directURL = directURL ?? account.url
        XCTContext.runActivity(named: "A second address without the gateway takes over") { _ in
            // The CWA behind the gateway without it (as a home address would be).
            addSecondAddress(directURL, label: "Direct")
            // Started again even when a step below fails, so the next run finds the gateway up.
            if let base = environment["COLOPHON_UITEST_GW_CONTROL"],
               let url = URL(string: base + "/proxy/\(gateway.fixture)/start") {
                addTeardownBlock {
                    var request = URLRequest(url: url)
                    request.httpMethod = "POST"
                    request.timeoutInterval = 180
                    _ = try? await URLSession.shared.data(for: request)
                }
            }
            control("/proxy/\(gateway.fixture)/stop")
            syncNowFromSettings()
            // The web session's cookies belong to the gateway's host, so the direct address needs
            // its own CWA sign-in (never a password post by the app: the sheet shows CWA's form).
            if app.navigationBars["Sign In Again"].waitForExistence(timeout: 60) {
                signInOnCWAForm(account)
                XCTAssertTrue(app.navigationBars["Sign In Again"].waitForNonExistence(timeout: 60), "the sheet closes")
                syncNowFromSettings()
            }
            let status = app.element("settings.syncStatus")
            XCTAssertTrue(waitForLabel(status, containing: "Up to date", timeout: 90), "sync through the direct address: \(status.label)")
            openAddresses()
            XCTAssertTrue(waitForLabel(app.element("address.row.1"), containing: "In use"), "the direct address is in use")

            control("/proxy/\(gateway.fixture)/start")
            app.element("address.row.1").swipeLeft()
            app.buttons["Delete"].tap()
            XCTAssertTrue(app.element("address.row.1").waitForNonExistence(timeout: 5))
            app.navigationBars.buttons.element(boundBy: 0).tap()
        } }

        XCTContext.runActivity(named: "Sign out") { _ in
            app.openSettingsRoot()
            let signOut = app.buttons["settings.signOut"]
            for _ in 0..<10 where !signOut.isHittable { app.swipeUp() }
            signOut.tap()
            let confirm = app.buttons.matching(NSPredicate(format: "label == %@", "Sign Out"))
                .matching(NSPredicate(format: "identifier != %@", "settings.signOut")).firstMatch
            if confirm.waitForExistence(timeout: 5) { confirm.tap() }
            XCTAssertTrue(app.textFields["connection.serverURL"].waitForExistence(timeout: 30), "back on the connection screen")
        }
    }

    // MARK: - Steps

    /// CWA's sign-in page with OAuth on: its "OpenID Connect" button leads to the provider.
    @MainActor
    private func tapOpenIDConnectButton() {
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.waitForExistence(timeout: 30), "sign-in page")
        let trust = app.buttons["browser.trustCertificate"]
        let button = web.links.matching(NSPredicate(format: "label CONTAINS[c] %@", "OpenID Connect")).firstMatch
        let deadline = Date().addingTimeInterval(45)
        while Date() < deadline, !button.exists {
            if trust.exists, trust.isHittable { trust.tap() }
            usleep(500_000)
        }
        XCTAssertTrue(button.exists, "CWA's OpenID Connect button")
        button.tap()
        // CWA's own form is still on screen until the provider's page loads: wait for it.
        let status = app.element("browser.status")
        let onProvider = Date().addingTimeInterval(45)
        while Date() < onProvider, !(status.exists && status.label.contains("first (a gateway")) {
            if trust.exists, trust.isHittable { trust.tap() }
            usleep(500_000)
        }
        XCTAssertTrue(status.label.contains("first (a gateway"), "on the identity provider's page: \(status.label)")
    }

    /// Signs in on a gateway's page in the sign-in sheet, trusting its sign-in host's certificate
    /// first when the sheet asks (a private CA).
    @MainActor
    private func signInAtGateway(_ gateway: Gateway) {
        let trust = app.buttons["browser.trustCertificate"]
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.waitForExistence(timeout: 30), "sign-in page")
        let field = web.textFields.firstMatch
        let deadline = Date().addingTimeInterval(45)
        while Date() < deadline, !field.exists {
            if trust.exists, trust.isHittable { trust.tap() }
            usleep(500_000)
        }
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the gateway's sign-in form: \(app.element("browser.status").label)")
        type(gateway.user, into: field, "gateway user field")
        typeInNextField(gateway.password, fallback: web.secureTextFields.firstMatch, "gateway password field")
        let button = web.buttons.matching(NSPredicate(format: "label MATCHES[c] %@", "(sign in|log in|login|continue)")).firstMatch
        submitWebForm(button)
        // Wait for the gateway's page to go (back on the server's host, or the sheet closed)
        // before anything else is typed.
        let status = app.element("browser.status")
        // An identity provider may ask for consent after the password (Dex with oauth2-proxy's
        // default approval_prompt=force shows "Grant Access"): a user taps it, so does the test.
        let consent = web.buttons.matching(NSPredicate(format: "label MATCHES[c] %@", "(grant access|allow|accept|approve)")).firstMatch
        let deadline2 = Date().addingTimeInterval(45)
        var left2 = false
        var consented = false // once: a second tap re-posts a consumed approval (Dex: "not found")
        while Date() < deadline2 {
            if !status.exists || !status.label.contains("first (a gateway") { left2 = true; break }
            if !consented, consent.exists, consent.isHittable { consent.tap(); consented = true }
            usleep(500_000)
        }
        XCTAssertTrue(left2, "the gateway's page goes away: \(status.exists ? status.label : "")")
    }

    @MainActor
    private func signInOnCWAForm(_ account: TestServerAccount) {
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.buttons["Login"].waitForExistence(timeout: 45), "CWA's sign-in form: \(app.element("browser.status").label)")
        type(account.username, into: web.textFields.firstMatch, "CWA username field")
        typeInNextField(account.password, fallback: web.secureTextFields.firstMatch, "CWA password field")
        submitWebForm(web.buttons["Login"])
    }

    @MainActor
    private func openBook(_ title: String) {
        app.openLibraryRoot()
        app.searchLibrary(title)
        waitUntil(app.element("library.resultCount"), "label == %@", "1 book", timeout: 20)
        app.elements("library.book").firstMatch.tap()
        waitUntil(app.element("detail.title"), "label == %@", title, timeout: 20)
    }

    @MainActor
    private func syncNowFromSettings() {
        app.openSettingsRoot()
        let syncNow = app.buttons["Sync Now"]
        for _ in 0..<8 where !(syncNow.exists && syncNow.isHittable) { app.swipeUp() }
        syncNow.tap()
    }

    @MainActor
    private func waitForSyncUpdated() {
        waitUntil(app.element("sync.status"), "label == %@", "Updated just now", timeout: 180)
    }

    @MainActor
    private func openAddresses() {
        app.openSettingsRoot()
        let row = app.element("settings.addresses")
        for _ in 0..<6 where !(row.exists && row.isHittable) { app.swipeDown() }
        XCTAssertTrue(row.waitForExistence(timeout: 10), "address row in Settings")
        row.tap()
        XCTAssertTrue(app.navigationBars["Server Addresses"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func addSecondAddress(_ url: String, label: String) {
        openAddresses()
        app.buttons["addresses.add"].tap()
        let field = app.textFields["address.url"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(url)
        let labelField = app.textFields["address.label"]
        labelField.tap()
        labelField.typeText(label)
        if url.hasPrefix("https://") {
            // Its own certificate (the fixtures' private CA): trusted after looking at it, as in
            // Test Address on the connection screen.
            app.buttons["address.test"].tap()
            let trust = app.buttons["address.trustCertificate"]
            if trust.waitForExistence(timeout: 30) {
                for _ in 0..<4 where !trust.isHittable { app.swipeUp() }
                trust.tap()
            }
        }
        app.buttons["address.done"].tap()
        XCTAssertTrue(app.element("address.row.1").waitForExistence(timeout: 5), "the second address is listed")
        app.navigationBars.buttons.element(boundBy: 0).tap()
    }

    @MainActor
    private func waitForLabel(_ element: XCUIElement, containing text: String, timeout: TimeInterval = 30) -> Bool {
        XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", text), object: element)],
                         timeout: timeout) == .completed
    }

    /// Asks the fixtures' control endpoint (test-server/gateways/control.py) for an action.
    private func control(_ path: String) {
        guard let base = environment["COLOPHON_UITEST_GW_CONTROL"], let url = URL(string: base + path) else {
            XCTFail("no control endpoint")
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        let done = expectation(description: path)
        URLSession.shared.dataTask(with: request) { data, response, _ in
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204, String(decoding: data ?? Data(), as: UTF8.self))
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 200)
    }

    // MARK: - Typing into web pages (as SignInMethodTests)

    @MainActor
    private func closeKeyboard() {
        let returnKey = app.keyboards.buttons["Return"]
        if returnKey.exists { returnKey.tap() }
        _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 5)
    }

    @MainActor
    private func type(_ text: String, into field: XCUIElement, _ name: String) {
        XCTAssertTrue(field.waitForExistence(timeout: 30), name)
        for _ in 0..<3 {
            field.tap()
            if XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: field)],
                                timeout: 2) == .completed { break }
        }
        field.typeText(text)
    }

    @MainActor
    private func typeInNextField(_ text: String, fallback field: XCUIElement, _ name: String) {
        let next = app.buttons["Next"]
        if next.exists, next.isEnabled {
            next.tap()
            app.typeText(text)
        } else {
            type(text, into: field, name)
        }
    }

    @MainActor
    private func submitWebForm(_ button: XCUIElement) {
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            let done = app.buttons["Done"].firstMatch
            if done.exists, done.isHittable { done.tap() }
            if !keyboard.waitForNonExistence(timeout: 5) {
                app.typeText("\n")
                return
            }
        }
        if button.waitForExistence(timeout: 10) {
            button.tap()
        } else {
            // No button found by its words: submit with Return in the password field.
            app.webViews.firstMatch.secureTextFields.firstMatch.tap()
            app.typeText("\n")
        }
    }
}
