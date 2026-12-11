import Foundation
import ReadiumShared
import UIKit

/// Keeps a book's own content from reaching the network (see docs/ARCHITECTURE.md, "Reader").
///
/// Readium 3.11.1 builds the EPUB navigator's `WKWebViewConfiguration` inside `EPUBSpreadView`
/// and offers no hook for content rule lists or a navigation delegate of the app's own. What it
/// does offer is the publication's container: every HTML page passes through
/// `PublicationOpener.open(onCreatePublication:)` before the navigator serves it. There this
/// policy adds a Content-Security-Policy `<meta>` as the first element of each page's head, which
/// WebKit enforces for the rest of the page:
///
/// - images, stylesheets (and their `@import`), fonts (`@font-face`), media, frames and
///   `fetch`/XHR may come only from the book itself (Readium's `readium:` scheme) or be inline
///   (`data:`/`blob:`); nothing on `http(s)` loads, so no remote host learns of the book;
/// - the book's own scripts do not run at all (inline, packaged or remote, and `on…` handlers).
///   Readium's scripts are `WKUserScript`s and `evaluateJavaScript` calls, which a page's policy
///   does not govern. Without scripts a book cannot navigate its page or "click" a link itself;
/// - forms submit nowhere, and `<base>` cannot point the page elsewhere.
///
/// Readium cancels only *link-activated* navigations, so the two ways a page could still navigate
/// itself without a tap are removed from the HTML: `<meta http-equiv="refresh">` and scripts (above).
/// `<link rel>` hints that open connections outside the policy's reach (`dns-prefetch`,
/// `preconnect`, `prefetch`, `prerender`) are removed too.
///
/// Links the reader taps never navigate inside the book's web view: Readium cancels every
/// link-activated navigation and hands external ones to `presentExternalURL`, where
/// `open(_:)` below opens http(s) links in Safari and mailto links in Mail (outside the reader,
/// after the user's tap) and ignores other schemes. PDF link annotations take the same path.
enum ReaderContentPolicy {
    /// The policy every HTML page of a book gets.
    static let contentSecurityPolicy = [
        "default-src readium: data: blob:",
        "img-src readium: data: blob:",
        "style-src readium: data: 'unsafe-inline'",
        "font-src readium: data:",
        "media-src readium: data: blob:",
        "script-src 'none'",
        "frame-src readium: data:",
        "connect-src readium:",
        "form-action 'none'",
        "base-uri readium:",
    ].joined(separator: "; ")

    static let metaTag = #"<meta http-equiv="Content-Security-Policy" content="\#(contentSecurityPolicy)"/>"#

    #if DEBUG
    /// Debug launch argument `-ColophonReaderAllowsRemoteContent YES`: opens books without the
    /// policy, so UI tests can show what an unprotected reader would load. Debug builds only.
    static var isDisabledForTesting: Bool {
        UserDefaults.standard.storedBool(forKey: "ColophonReaderAllowsRemoteContent") ?? false
    }
    #endif

    /// Wraps the publication's container so every HTML page carries the policy.
    /// For `PublicationOpener.open(onCreatePublication:)`.
    nonisolated static func transform(_ manifest: inout Manifest, _ container: inout Container,
                                      _ services: inout PublicationServicesBuilder) async {
        apply(to: &container)
    }

    nonisolated static func apply(to container: inout Container) {
        #if DEBUG
        if isDisabledForTesting { return }
        #endif
        container = container.map { href, resource in
            guard isHTML(href) else { return resource }
            return resource.mapAsString { html in protect(html) }
        }
    }

    static func isHTML(_ href: AnyURL) -> Bool {
        ["xhtml", "html", "htm", "xht"].contains((href.path as NSString?)?.pathExtension.lowercased() ?? "")
    }

    /// `html` with the policy as the first element of its head (a head is added when missing).
    static func protect(_ html: String) -> String {
        let html = removingSelfNavigation(html)
        if let head = html.range(of: #"<head(\s[^>]*)?>"#, options: [.regularExpression, .caseInsensitive]) {
            return html.replacingCharacters(in: head.upperBound..<head.upperBound, with: metaTag)
        }
        if let root = html.range(of: #"<html(\s[^>]*)?>"#, options: [.regularExpression, .caseInsensitive]) {
            return html.replacingCharacters(in: root.upperBound..<root.upperBound, with: "<head>\(metaTag)</head>")
        }
        return metaTag + html
    }

    /// `html` without `<meta http-equiv="refresh">` and without connection hints.
    static func removingSelfNavigation(_ html: String) -> String {
        let patterns = [
            #"<meta\b[^>]*http-equiv\s*=\s*["']?\s*refresh[^>]*>"#,
            #"<link\b[^>]*rel\s*=\s*["']?[^"'>]*\b(dns-prefetch|preconnect|prefetch|prerender)\b[^>]*>"#,
        ]
        return patterns.reduce(html) { result, pattern in
            result.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
    }

    /// A link the reader tapped in a book: web links open in Safari; nothing else opens.
    @MainActor
    static func open(_ url: URL, using open: (URL) -> Void = { UIApplication.shared.open($0) }) {
        guard let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return }
        open(url)
    }
}

/// Readium's parser and asset retriever take an HTTP client for remote publications; the reader
/// opens downloaded files only, so this one refuses every request.
struct NoNetworkHTTPClient: HTTPClient {
    func stream(request: HTTPRequestConvertible,
                consume: @escaping (_ chunk: Data, _ progress: Double?) -> HTTPResult<Void>) async -> HTTPResult<HTTPResponse> {
        .failure(.offline(nil))
    }
}
