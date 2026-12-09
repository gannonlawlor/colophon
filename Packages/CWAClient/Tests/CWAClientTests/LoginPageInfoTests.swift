import Foundation
import Testing
@testable import CWAClient

/// The login page (Phase 7): sign-in methods and whether the server can send e-mail. The
/// default page is a recording of the test server (standard login, no SMTP); the variants are
/// the template's other branches (`cps/templates/login.html`, v4.0.8).
@Suite("login page")
struct LoginPageInfoTests {
    @Test func recordedDefaultPage() throws {
        let info = try #require(LoginPageInfo.parse(try Fixtures.text("login/login_default.html")))
        #expect(info.hasPasswordForm)
        #expect(!info.standardLoginDisabled)
        #expect(!info.offersPasswordReset, "the test server has no SMTP settings")
        #expect(info.oauthProviders.isEmpty)
        #expect(!info.offersMagicLink)
        #expect(info.mailServer == .probablyNotConfigured)
    }

    static func page(_ inner: String) -> String {
        """
        <html><body><form method="POST" role="form" class="cwa-login-form">
        <input type="hidden" name="csrf_token" value="t">\(inner)</form></body></html>
        """
    }

    static let fields = #"<input type="text" id="username" name="username"><input type="password" id="password" name="password">"#

    @Test func passwordResetMeansMailIsConfigured() throws {
        let info = try #require(LoginPageInfo.parse(Self.page(Self.fields + #"<button type="submit" name="forgot" value="forgot">Forgot Password?</button>"#)))
        #expect(info.mailServer == .configured)
    }

    @Test func oauthButtonsAndMagicLink() throws {
        let html = Self.page(Self.fields + """
            <div class="cwa-alt-logins">
            <a href="/login/generic" class="cwa-btn cwa-btn-secondary generic"><span></span> Sign in with Authentik</a>
            <a href="/login/github" class="cwa-btn cwa-btn-secondary github">Login with GitHub</a>
            <a href="/login/google" class="cwa-btn cwa-btn-secondary google">Login with Google</a>
            <a href="/remote/login" id="remote_login" class="cwa-btn cwa-btn-secondary">Log in with Magic Link</a></div>
            """)
        let info = try #require(LoginPageInfo.parse(html))
        #expect(info.oauthProviders == [.generic, .github, .google])
        #expect(info.genericLoginLabel == "Sign in with Authentik")
        #expect(info.offersMagicLink)
        #expect(info.mailServer == .unknown, "OAuth hides the reset button whatever the mail settings")
    }

    @Test func standardLoginDisabled() throws {
        let html = Self.page("""
            <a href="/login/generic" class="cwa-btn cwa-btn-secondary generic">Log in with SSO</a>
            <div class="cwa-login-alert cwa-login-alert-info" role="status">Standard login is disabled. Please use one of the alternative login methods.</div>
            """)
        let info = try #require(LoginPageInfo.parse(html))
        #expect(!info.hasPasswordForm)
        #expect(info.standardLoginDisabled)
        #expect(info.mailServer == .unknown)
    }

    @Test func notACWALoginPage() {
        #expect(LoginPageInfo.parse("<html><body><h1>Sign in to the gateway</h1><form action=/auth><input name=user></form></body></html>") == nil)
        #expect(LoginPageInfo.parse("{\"status\": \"ok\"}") == nil)
    }

    @Test func anonymousRequestsCarryNoCookies() {
        let builder = RequestBuilder(configuration: try! ServerConfiguration(serverURL: "https://library.example"))
        let request = builder.urlRequest(for: HTTPRequest(path: "/login", auth: .anonymous, expects: .html))
        #expect(!request.httpShouldHandleCookies)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }
}
