import Foundation
import SwiftSoup

/// Recognises Calibre-Web itself, which has no `/health` route. Its pages load Bootstrap 5 with the
/// stylesheet of one of its two themes; CWA's and NextGen's pages load Bootstrap 3. Older
/// Calibre-Web versions do too, and are not recognised: their pages were not tested.
public enum CalibreWebDetection {
    /// Whether `html` is a page of a supported Calibre-Web, signed in or not, in either theme.
    public static func isPage(_ html: String) -> Bool {
        html.contains("css/libs/bootstrap5.min.css")
            && (html.contains("css/standard.css") || html.contains("css/caliBlur.css"))
            && html.contains("navbar-brand")
    }

    /// The version on the "About" page (`/stats`), which shows it to administrators only:
    /// a row "Calibre Web | 0.6.28 - <commit> - <date>".
    static func version(inAboutPage html: String) -> ServerVersion? {
        guard let rows = try? SwiftSoup.parse(html).select("table#libs tr") else { return nil }
        for row in rows {
            guard (try? row.select("th").first()?.text()) == "Calibre Web",
                  let text = try? row.select("td").first()?.text(),
                  let number = text.split(separator: " ").first, number.first?.isNumber == true else { continue }
            return ServerVersion("\(ServerProduct.calibreWeb.token)/\(number)")
        }
        return nil
    }
}

extension CWAClient {
    /// Asks for the login page as a signed-out visitor. A server that signs visitors in by itself
    /// (a gateway's header) redirects away from it, so the account page is tried next.
    func looksLikeCalibreWeb() async -> Bool {
        for path in ["/login", "/me"] {
            guard let page = try? await session.send(HTTPRequest(path: path, auth: .anonymous, expects: .any)) else { continue }
            if CalibreWebDetection.isPage(page.bodyText) { return true }
        }
        return false
    }
}
