import Foundation
import Testing
@testable import CWAClient

/// `LogSafe` produces the only text the app logs as public for errors and request paths: it must
/// never carry the server's words, a host name, a token or a book's details.
@Suite("log-safe summaries")
struct LogSafeTests {
    private let secret = "Pride and Prejudice"
    private let host = "books.example.com"

    @Test func cwaErrorsKeepCaseAndNumbersOnly() {
        let certificate = CertificateInfo(host: host, port: 443, sha256: "AB:CD", subject: secret)
        let cases: [(CWAError, String)] = [
            (.rejected("“\(secret)” is already on the shelf"), "CWAError.rejected"),
            (.server(status: 500, message: secret), "CWAError.server(500)"),
            (.network(.init(code: -1001, description: "Could not reach \(host)")), "CWAError.network(-1001)"),
            (.decoding(secret), "CWAError.decoding"),
            (.unsupportedServer(host), "CWAError.unsupportedServer"),
            (.unauthorized(.sessionExpired), "CWAError.unauthorized(sessionExpired)"),
            (.untrustedCertificate(certificate), "CWAError.untrustedCertificate"),
            (.certificateChanged(pinned: certificate, presented: certificate), "CWAError.certificateChanged"),
            (.rateLimited(retryAfter: Date()), "CWAError.rateLimited(retryAfter)"),
            (.forbidden, "CWAError.forbidden"),
        ]
        for (error, expected) in cases {
            let text = LogSafe.error(error)
            #expect(text == expected)
            #expect(!text.contains(secret) && !text.contains(host))
            // The description does carry the text: that is why it is logged private.
            _ = error.localizedDescription
        }
    }

    @Test func foundationErrorsKeepDomainAndCode() {
        let url = URL(string: "https://\(host)/book/1")!
        let urlError = URLError(.timedOut, userInfo: [NSURLErrorFailingURLErrorKey: url])
        #expect(LogSafe.error(urlError) == "NSURLErrorDomain -1001")
        let cocoa = CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: "/Books/\(secret).epub"])
        #expect(LogSafe.error(cocoa) == "NSCocoaErrorDomain 4")
        let ns = NSError(domain: "SomeDomain", code: 7, userInfo: [NSLocalizedDescriptionKey: secret])
        #expect(LogSafe.error(ns) == "SomeDomain 7")
        #expect(LogSafe.error(CancellationError()) == "CancellationError")
    }

    private enum PlainError: Error { case gone, named(String), wrapped(any Error) }
    private enum TalkativeError: Error, CustomStringConvertible {
        case one
        var description: String { "something about \("Pride and Prejudice")" }
    }
    private struct StructError: Error { var title: String }

    @Test func otherSwiftErrorsKeepTypeAndCaseNames() {
        #expect(LogSafe.error(PlainError.gone) == "PlainError.gone")
        #expect(LogSafe.error(PlainError.named(secret)) == "PlainError.named")
        #expect(LogSafe.error(PlainError.wrapped(CWAError.rejected(secret))) == "PlainError.wrapped(CWAError.rejected)")
        let talkative = LogSafe.error(TalkativeError.one)
        #expect(talkative.hasPrefix("TalkativeError ") && !talkative.contains(secret))
        let structured = LogSafe.error(StructError(title: secret))
        #expect(structured.hasPrefix("StructError ") && !structured.contains(secret))
    }

    @Test func routesDropIdsTokensAndQueries() {
        #expect(LogSafe.route("/ajax/editbooks/title") == "/ajax/editbooks/title")
        #expect(LogSafe.route("/ajax/listbooks?search=\(secret)") == "/ajax/listbooks")
        #expect(LogSafe.route("/download/12/epub") == "/download/…")
        #expect(LogSafe.route("/book/12") == "/book/…")
        #expect(LogSafe.route("/ajax/book/0c9a7c2e-62b6-4f53-b7b4-0a5d0a1b3c4d") == "/ajax/book/…")
        #expect(LogSafe.route("/kobo/abcdefabcdef/v1/library/x/state") == "/kobo/…")
        #expect(LogSafe.route("/metadata/provider/Google") == "/metadata/provider/…")
        #expect(LogSafe.route("/duplicates/merge/9f3b") == "/duplicates/merge/…")
        #expect(LogSafe.route("/shelf/Pride and Prejudice") == "/shelf/…")
        #expect(LogSafe.route("/health") == "/health")
        #expect(LogSafe.route("/") == "/")
        #expect(LogSafe.route("/a/b/c/d") == "/a/b/c/…")
    }
}
