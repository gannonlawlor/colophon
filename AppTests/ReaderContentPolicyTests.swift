import Foundation
@preconcurrency import ReadiumShared
import Testing
@testable import Colophon

/// The reader's content policy on book pages (the measured behaviour in WebKit is in the UI test
/// `ReaderRemoteContentTests`).
@MainActor
struct ReaderContentPolicyTests {
    @Test func thePolicyIsTheFirstElementOfTheHead() {
        let page = #"<?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml"><head lang="en"><title>T</title></head><body/></html>"#
        let result = ReaderContentPolicy.protect(page)
        #expect(result.contains(#"<head lang="en">"# + ReaderContentPolicy.metaTag + "<title>"))
    }

    @Test func aPageWithoutAHeadGetsOne() {
        let result = ReaderContentPolicy.protect(#"<html xmlns="http://www.w3.org/1999/xhtml"><body><p>x</p></body></html>"#)
        #expect(result.contains("<html xmlns=\"http://www.w3.org/1999/xhtml\"><head>" + ReaderContentPolicy.metaTag + "</head><body>"))
    }

    @Test func refreshAndConnectionHintsAreRemoved() {
        let page = """
        <html><head><meta http-equiv="Refresh" content="0; url=https://example.com/"/>
        <link rel="dns-prefetch" href="//example.com"/><link rel='preconnect' href='https://example.com'>
        <link rel="stylesheet" href="style.css"/><meta charset="utf-8"/></head><body/></html>
        """
        let result = ReaderContentPolicy.protect(page)
        #expect(!result.lowercased().contains("refresh"))
        #expect(!result.contains("example.com"))
        #expect(result.contains(#"<link rel="stylesheet" href="style.css"/>"#))
        #expect(result.contains(#"<meta charset="utf-8"/>"#))
    }

    @Test func nothingRemoteIsAllowed() {
        let policy = ReaderContentPolicy.contentSecurityPolicy
        #expect(!policy.contains("http"))
        #expect(!policy.contains("*"))
        #expect(policy.contains("script-src 'none'"))
        #expect(policy.contains("default-src readium: data: blob:"))
        #expect(policy.contains("form-action 'none'"))
    }

    @Test func onlyHTMLPagesAreChanged() {
        #expect(ReaderContentPolicy.isHTML(AnyURL(string: "OEBPS/text.xhtml")!))
        #expect(ReaderContentPolicy.isHTML(AnyURL(string: "a/b.HTML")!))
        #expect(!ReaderContentPolicy.isHTML(AnyURL(string: "OEBPS/style.css")!))
        #expect(!ReaderContentPolicy.isHTML(AnyURL(string: "OEBPS/cover.jpg")!))
    }

    @Test func tappedLinksOpenOnlyForWebAndMail() {
        var opened: [URL] = []
        for text in ["https://example.com/a", "http://example.com/b", "mailto:a@example.com",
                     "javascript:alert(1)", "file:///etc/hosts", "tel:123", "colophon://book/1"] {
            ReaderContentPolicy.open(URL(string: text)!) { opened.append($0) }
        }
        #expect(opened.map(\.absoluteString) == ["https://example.com/a", "http://example.com/b", "mailto:a@example.com"])
    }

    @Test nonisolated func theReaderGetsNoNetwork() async {
        let result = await NoNetworkHTTPClient().stream(request: HTTPRequest(url: HTTPURL(string: "https://example.com/book.epub")!)) { _, _ in .success(()) }
        guard case .failure = result else {
            Issue.record("a request succeeded")
            return
        }
    }
}
