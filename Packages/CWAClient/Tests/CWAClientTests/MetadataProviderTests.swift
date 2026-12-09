import Foundation
import Testing
@testable import CWAClient

@Suite("metadata providers")
struct MetadataProviderTests {
    @Test func parsesTheProviderList() throws {
        let data = try providersFixture()
        let providers = try MetadataProviderParser().parse(data)
        #expect(providers.count == 11)
        let amazon = MetadataProvider(id: "amazon", name: "Amazon", isActive: true, isGloballyEnabled: true)
        #expect(providers.first == amazon)
        let allSearchable = providers.allSatisfy { $0.isSearchable }
        #expect(allSearchable)
        let off = try MetadataProviderParser().parse(Data(#"[{"id":"x","name":"X","active":false,"globally_enabled":true},{"id":"y","name":"Y","active":true,"globally_enabled":false},{"name":"no id"}]"#.utf8))
        #expect(off.map(\.isSearchable) == [false, false])
    }

    /// The provider list inside the spike's metadata summary.
    func providersFixture() throws -> Data {
        let object = try JSONSerialization.jsonObject(with: try Fixtures.data("metadata/summary.json")) as? [String: Any]
        let providers = (object?["providers"] as? [String: Any])?["json"]
        return try JSONSerialization.data(withJSONObject: providers ?? [])
    }

    @Test func parsesTheRecordedSearch() throws {
        let records = try ProviderRecordParser().parse(try Fixtures.data("metadata/search_hound.json"))
        #expect(records.count == 42)
        #expect(Set(records.map(\.id)).count == 42, "ids are unique")
        let comic = try #require(records.first)
        #expect(comic.providerID == "comicvine")
        #expect(comic.providerName == "ComicVine Books")
        #expect(comic.identifiers == ["comicvine": "1147857"], "numeric identifier values become text")
        #expect(comic.seriesIndex == 1, "string series index")
        #expect(comic.rating == nil, "0 means unrated")
        #expect(comic.publishedDate == nil)
        let ibdb = try #require(records.first { $0.providerID == "ibdb" })
        #expect(ibdb.authors == ["Sir Arthur Conan Doyle"])
        #expect(ibdb.identifiers["isbn"] == "9781420952827")
        #expect(ibdb.publishedDate == nil, "empty strings are none")
        #expect(ibdb.series == nil)
        #expect(ibdb.coverURL?.hasPrefix("https://images.isbndb.com/") == true)
    }

    @Test func toleratesOddShapes() throws {
        let body = #"""
        [{"title": "  A  ", "source": {"id": "p"}, "authors": ["X", 3, ""], "identifiers": {"isbn": 978, "": "x"}, "series_index": "abc", "rating": "4.5"},
         {"title": "", "source": {"id": "p"}},
         "junk",
         {"title": "B", "id": 5, "source": {"id": "p"}}, {"title": "B2", "id": 5, "source": {"id": "p"}}]
        """#
        let records = try ProviderRecordParser().parse(Data(body.utf8))
        #expect(records.map(\.title) == ["A", "B", "B2"])
        #expect(records[0].authors == ["X"])
        #expect(records[0].identifiers == ["isbn": "978"])
        #expect(records[0].seriesIndex == nil)
        #expect(records[0].rating == 4.5)
        #expect(records[1].id != records[2].id, "duplicate provider ids are made unique")
        let empty = try ProviderRecordParser().parse(Data())
        #expect(empty.isEmpty)
        #expect(throws: CWAError.self) { try ProviderRecordParser().parse(Data("<html>".utf8)) }
    }

    @Test func providerSearchRequestCarriesTheCurrentSwitchAndTimeout() throws {
        let request = try CWAClient.providerSearchRequest(providerID: "google", query: "Dracula Stoker")
        #expect(request.method == .post)
        #expect(request.path == "/metadata/provider/google")
        #expect(request.timeout == CWAClient.providerSearchTimeout)
        guard case .json(let data) = request.body else { Issue.record("JSON body expected"); return }
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["id"] as? String == "google")
        #expect(object["value"] as? Bool == true)
        #expect(object["initial"] as? Bool == true)
        #expect(object["query"] as? String == "Dracula Stoker")
        let builder = RequestBuilder(configuration: try ServerConfiguration(serverURL: "http://cwa.test"))
        #expect(builder.urlRequest(for: request, csrfToken: "t").timeoutInterval == CWAClient.providerSearchTimeout)
        #expect(builder.urlRequest(for: request, csrfToken: "t").value(forHTTPHeaderField: "X-CSRFToken") == "t")
    }

    @Test func searchSendsTheFormAndParses() async throws {
        let transport = StubTransport { request in
            #expect(request.url?.path == "/metadata/search" || request.url?.path == "/me")
            if request.url?.path == "/me" { return .html(#"<input name="csrf_token" value="tok">"#) }
            #expect(String(decoding: request.httpBody ?? Data(), as: UTF8.self) == "query=Emma%20Austen")
            #expect(request.timeoutInterval == CWAClient.metadataSearchTimeout)
            return .json(Data(#"[{"title": "Emma", "source": {"id": "google", "description": "Google"}}]"#.utf8))
        }
        let client = CWAClient(session: CWASession(configuration: try ServerConfiguration(serverURL: "http://cwa.test"),
                                                   transport: transport, credentialProvider: nil))
        let records = try await client.searchMetadata(query: "  Emma Austen ")
        #expect(records.map(\.title) == ["Emma"])
        let none = try await client.searchMetadata(query: "   ")
        #expect(none.isEmpty, "an empty query is not sent")
    }

    @Test func safeDescriptionsKeepCleanHTMLAndEscapeTheRest() {
        #expect(ServerValueRules.safeDescriptionHTML(from: "<p>A <b>bold</b> start.</p>") == "<p>A <b>bold</b> start.</p>")
        #expect(ServerValueRules.safeDescriptionHTML(from: "Line one\n\nLine  two & more") == "<p>Line one</p><p>Line two &amp; more</p>")
        let table = ServerValueRules.safeDescriptionHTML(from: "<table><tr><td>Cell</td></tr></table><p>After <u>under</u></p>")
        #expect(table == "<p>Cell</p><p>After under</p>")
        #expect(ServerValueRules.descriptionHazards(table).isEmpty)
        #expect(ServerValueRules.safeDescriptionHTML(from: "   ") == nil)
        let tricky = ServerValueRules.safeDescriptionHTML(from: "Use a<b tag")
        #expect(tricky.map(ServerValueRules.descriptionHazards)?.isEmpty == true)
    }
}
