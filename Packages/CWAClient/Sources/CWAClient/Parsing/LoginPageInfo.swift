import Foundation
import SwiftSoup

/// What CWA's login page (`GET /login`, fetched without cookies) says about the server, read
/// from `cps/templates/login.html` (v4.0.8) and verified against the test server.
///
/// - The username/password fields are left out when "Disable standard login" is on, and an
///   info box (`.cwa-login-alert-info` inside the form) says so in the visitor's language; the
///   client reads the structure, never the words.
/// - OAuth buttons appear only while OAuth is the active login type (`config_login_type == 2`):
///   `a.generic` (`/login/generic`, labelled with the server's button text or "Log in with
///   SSO"), `a.github`, `a.google`. "Magic link" is `a#remote_login`.
/// - The "Forgot Password?" button (`button[name=forgot]`) appears only with the standard login
///   type **and** a configured mail server, so it is how a client can tell whether the server can
///   send e-mail without being an admin.
public struct LoginPageInfo: Sendable, Equatable {
    public enum OAuthProvider: String, Sendable, Equatable, CaseIterable {
        case generic, github, google
    }

    /// Whether the server can send e-mail (Send to e-reader needs it).
    public enum MailServer: Sendable, Equatable {
        /// The password-reset button is shown: mail is configured.
        case configured
        /// Standard form login and no password-reset button. Inferred: with LDAP login (which
        /// looks the same) the button is hidden even when mail works, so treat it as advice.
        case probablyNotConfigured
        /// OAuth is active or standard login is off: the page does not say.
        case unknown
    }

    /// The page has username and password fields.
    public var hasPasswordForm: Bool
    /// Standard login is switched off: the login form has no password fields, or carries the
    /// info box CWA shows only then.
    public var standardLoginDisabled: Bool
    /// The "Forgot Password?" button is shown.
    public var offersPasswordReset: Bool
    public var oauthProviders: [OAuthProvider]
    /// The generic (OIDC) button's label ("Log in with SSO" unless the admin changed it).
    public var genericLoginLabel: String?
    public var offersMagicLink: Bool

    public init(hasPasswordForm: Bool, standardLoginDisabled: Bool = false, offersPasswordReset: Bool = false,
                oauthProviders: [OAuthProvider] = [], genericLoginLabel: String? = nil, offersMagicLink: Bool = false) {
        self.hasPasswordForm = hasPasswordForm
        self.standardLoginDisabled = standardLoginDisabled
        self.offersPasswordReset = offersPasswordReset
        self.oauthProviders = oauthProviders
        self.genericLoginLabel = genericLoginLabel
        self.offersMagicLink = offersMagicLink
    }

    public var mailServer: MailServer {
        if offersPasswordReset { return .configured }
        if hasPasswordForm, !standardLoginDisabled, oauthProviders.isEmpty { return .probablyNotConfigured }
        return .unknown
    }

    /// Parses the login page, or returns `nil` when the HTML is not a CWA login page (an SSO
    /// gateway's page, a different app at that address).
    public static func parse(_ html: String) -> LoginPageInfo? {
        guard let document = try? SwiftSoup.parse(html) else { return nil }
        let forms = (try? document.select("form").array()) ?? []
        guard let form = forms.first(where: { (try? $0.select("input[name=password]").isEmpty()) == false })
            ?? forms.first(where: { $0.hasClass("cwa-login-form") })
        else { return nil }
        func has(_ query: String) -> Bool { (try? document.select(query).isEmpty()) == false }
        let hasUser = (try? form.select("input[name=username]").isEmpty()) == false
        let hasPassword = (try? form.select("input[name=password]").isEmpty()) == false
        // The page is localized (logged out it follows Accept-Language), so the notice is found by
        // its element, not its text. A CWA login form without the password fields is the same case.
        let disabledText = (try? form.select(".cwa-login-alert-info").isEmpty()) == false
            || (form.hasClass("cwa-login-form") && !hasUser && !hasPassword)
        var providers: [OAuthProvider] = []
        var genericLabel: String?
        if let generic = try? document.select("a.generic, a[href$=/login/generic]").first() {
            providers.append(.generic)
            genericLabel = (try? generic.text()).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        if has("a.github, a[href$=/login/github]") { providers.append(.github) }
        if has("a.google, a[href$=/login/google]") { providers.append(.google) }
        // Not a CWA login page at all: no csrf token, no password form, no alternative sign-in.
        guard hasUser && hasPassword || disabledText || !providers.isEmpty || has("a#remote_login") else { return nil }
        return LoginPageInfo(
            hasPasswordForm: hasUser && hasPassword,
            standardLoginDisabled: disabledText,
            offersPasswordReset: has("button[name=forgot]"),
            oauthProviders: providers,
            genericLoginLabel: genericLabel,
            offersMagicLink: has("a#remote_login")
        )
    }
}
