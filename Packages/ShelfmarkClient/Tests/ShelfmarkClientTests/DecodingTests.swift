#if SHELFMARK
import Foundation
import Testing
@testable import ShelfmarkClient

/// Every model against the live recordings and the source-derived fixtures.
@Suite struct DecodingTests {
    @Test func health() throws {
        let health = try ShelfmarkJSONReading.object(ShelfmarkHealth.self, from: Fixtures.live("health/health"))
        #expect(health.isOK)
        #expect(health.coordinator == "running")
    }

    @Test func authCheckStates() throws {
        let anonymous = try ShelfmarkJSONReading.object(ShelfmarkAuthCheck.self, from: Fixtures.live("auth/check_anonymous"))
        #expect(!anonymous.authenticated && anonymous.authRequired && anonymous.authMode == .builtin)
        let reader = try ShelfmarkJSONReading.object(ShelfmarkAuthCheck.self, from: Fixtures.live("auth/check_signed_in"))
        #expect(reader.authenticated && !reader.isAdmin && reader.username == "reader" && reader.displayName == "Reader")
        let admin = try ShelfmarkJSONReading.object(ShelfmarkAuthCheck.self, from: Fixtures.live("auth/check_admin"))
        #expect(admin.isAdmin)
        // The key is ignored by /api/auth/check.
        let key = try ShelfmarkJSONReading.object(ShelfmarkAuthCheck.self, from: Fixtures.live("apikey/auth_check_with_key"))
        #expect(!key.authenticated)
    }

    @Test func unknownAuthModeIsKeptAndNotPasswordCapable() throws {
        let check = try ShelfmarkJSONReading.object(ShelfmarkAuthCheck.self, from: Data(#"{"authenticated":false,"auth_mode":"passkeys","extra":1}"#.utf8))
        #expect(check.authMode.rawValue == "passkeys")
        #expect(!check.authMode.isKnown)
        #expect(!check.authMode.supportsPasswordLogin)
    }

    @Test func currentUserFromEditContext() throws {
        let user = try ShelfmarkJSONReading.object(ShelfmarkUser.self, from: Fixtures.live("apikey/users_me_with_key"))
        #expect(user.username == "smadmin" && user.isAdmin && user.id == 1)
        let reader = try ShelfmarkJSONReading.object(ShelfmarkUser.self, from: Fixtures.live("auth/users_me_edit_context"))
        #expect(reader.username == "reader" && !reader.isAdmin)
    }

    @Test func serverConfig() throws {
        let config = try ShelfmarkJSONReading.object(ShelfmarkServerConfig.self, from: Fixtures.live("config/config_reader"))
        #expect(config.releaseVersion == "v1.8.0")
        #expect(config.isUniversalSearch)
        #expect(config.supportedFormats.contains("epub"))
        #expect(config.bookLanguages.contains { $0.code == "en" && $0.name == "English" })
        #expect(config.releaseSearchTimeout == 300)
    }

    @Test func providersAndMetadataConfig() throws {
        let providers = try ShelfmarkJSONReading.object(ShelfmarkMetadataProviders.self, from: Fixtures.live("config/metadata_providers"))
        #expect(providers.configuredProvider == "openlibrary")
        #expect(providers.providers.contains { $0.name == "openlibrary" && $0.enabled })
        let config = try ShelfmarkJSONReading.object(ShelfmarkMetadataConfig.self, from: Fixtures.live("config/metadata_config"))
        #expect(config.provider == "openlibrary")
        #expect(config.searchFields.map(\.key) == ["author", "title"])
        #expect(config.capabilities.isEmpty && config.seriesCapability == nil)
        #expect(config.sortOptions.map(\.value).contains("newest"))
        let hardcover = try ShelfmarkJSONReading.object(ShelfmarkMetadataConfig.self, from: Data(
            #"{"provider":"hardcover","capabilities":[{"key":"view_series","field_key":"series","sort":"series_order"},{"key":"future"}]}"#.utf8))
        #expect(hardcover.seriesCapability?.fieldKey == "series")
        #expect(hardcover.seriesCapability?.sort == "series_order")
    }

    @Test func releaseSources() throws {
        let sources = try ShelfmarkJSONReading.list(ShelfmarkReleaseSource.self, from: Fixtures.live("config/release_sources"))
        #expect(sources.count >= 8)
        #expect(sources.allSatisfy { !$0.enabled })
        #expect(sources.first { $0.name == "direct_download" }?.browseResultsAreReleases == true)
    }

    @Test func metadataSearchPage() throws {
        let page = try ShelfmarkJSONReading.object(ShelfmarkSearchPage.self, from: Fixtures.live("metadata/search_query"))
        #expect(page.books.count == 10)
        #expect(page.hasMore)
        #expect(page.totalFound == 0) // the server's quirk: page by has_more
        let first = try #require(page.books.first)
        #expect(first.title == "Pride and Prejudice")
        #expect(first.authors == ["Jane Austen"])
        #expect(first.provider == "openlibrary" && !first.providerID.isEmpty)
        #expect(first.coverURL?.hasPrefix("/api/covers/") == true)
        #expect(first.library?.ownsEbook == true)
        // `library: {"ebook": null}` means checked and not held.
        #expect(page.books.contains { $0.library != nil && $0.library?.ownsEbook == false })
        let isbn = try ShelfmarkJSONReading.object(ShelfmarkSearchPage.self, from: Fixtures.live("metadata/search_isbn"))
        #expect(isbn.books.first?.isbn13 == "9781517636562")
        #expect(isbn.books.first?.displayFields.first?.label == "Rating")
        let empty = try ShelfmarkJSONReading.object(ShelfmarkSearchPage.self, from: Fixtures.live("metadata/search_no_results"))
        #expect(empty.books.isEmpty && !empty.hasMore)
    }

    @Test func bookDetail() throws {
        let book = try ShelfmarkJSONReading.object(ShelfmarkBook.self, from: Fixtures.live("metadata/book_detail"))
        #expect(!book.title.isEmpty && !book.authors.isEmpty)
    }

    @Test func releasesEmptyLive() throws {
        let result = try ShelfmarkJSONReading.object(ShelfmarkReleaseResults.self, from: Fixtures.live("releases/releases_no_sources"))
        #expect(result.releases.isEmpty && result.sourcesSearched.isEmpty && result.errors.isEmpty)
        #expect(result.book?.title == "Pride and Prejudice")
    }

    @Test func releasesWithResultsSourceDerived() throws {
        let result = try ShelfmarkJSONReading.object(ShelfmarkReleaseResults.self, from: Fixtures.derived("releases_results"))
        #expect(result.releases.count == 8)
        #expect(result.supportedFilters == ["format", "language"])
        let torrent = try #require(result.releases.first { $0.sourceID == "synthetic-p1" })
        #expect(torrent.protocol == .torrent && torrent.seeders == 12 && torrent.peers == "12/1")
        #expect(torrent.sizeBytes == 524288 && torrent.format == "epub")
        #expect(torrent.extra["grabs"]?.int == 40)
        // Unknown source, unknown protocol, nested unknown extra: all kept.
        let odd = try #require(result.releases.first { $0.source == "someNewSource" })
        #expect(odd.protocol?.isKnown == false && odd.protocol?.rawValue == "carrier-pigeon")
        let nested = try #require(result.releases.first { $0.sourceID == "synthetic-n1" })
        #expect(nested.extra["future_field"]?["nested"]?.bool == true)
        // No format, no size_bytes.
        let bare = try #require(result.releases.first { $0.sourceID == "synthetic-p3" })
        #expect(bare.format == nil && bare.sizeBytes == nil)
        // The raw object round-trips every field for queueing.
        #expect(torrent.raw["info_url"]?.string == "https://example.invalid/info/p1")
        let partial = try ShelfmarkJSONReading.object(ShelfmarkReleaseResults.self, from: Fixtures.derived("releases_partial_errors"))
        #expect(partial.errors == ["Newznab: Connection refused"])
    }

    @Test func queueStatusEveryState() throws {
        let status = try ShelfmarkJSONReading.object(ShelfmarkQueue.self, from: Fixtures.derived("status_every_state"))
        #expect(Set(status.tasks.map(\.state)) == Set(ShelfmarkDownloadState.knownValues))
        let downloading = try #require(status.task(id: "synthetic-d1"))
        #expect(downloading.progress == 42 && downloading.statusMessage == "42% (1.2 MB/s) - 3m left")
        #expect(downloading.sourceDisplayName == "Prowlarr")
        let complete = try #require(status.task(id: "synthetic-c1"))
        #expect(complete.fileName == "Frankenstein - Mary Shelley.epub" && complete.finishedAt != nil)
        let failed = try #require(status.task(id: "synthetic-e1"))
        #expect(failed.retryAvailable && failed.statusMessage == "Download failed: ConnectionError")
        #expect(status.active.count == 4 && status.finished.count == 3)
        // Newest first.
        #expect(status.tasks.first?.id == "synthetic-x1")
    }

    @Test func queueStatusUnknownBucketAndFields() throws {
        let status = try ShelfmarkJSONReading.object(ShelfmarkQueue.self, from: Fixtures.derived("status_unknown_bucket"))
        let task = try #require(status.task(id: "synthetic-f1"))
        #expect(task.state.rawValue == "seeding" && !task.state.isKnown)
        #expect(task.state.isActive) // unknown states are treated as still moving
    }

    @Test func emptyLiveStatusAndActivity() throws {
        let status = try ShelfmarkJSONReading.object(ShelfmarkQueue.self, from: Fixtures.live("queue/status"))
        #expect(status.tasks.isEmpty)
        let snapshot = try ShelfmarkJSONReading.object(ShelfmarkActivity.self, from: Fixtures.live("queue/activity_snapshot"))
        #expect(snapshot.status.tasks.isEmpty && snapshot.requests.isEmpty && snapshot.dismissed.isEmpty)
        let history = try ShelfmarkJSONReading.list(ShelfmarkHistoryEntry.self, from: Fixtures.live("queue/activity_history"))
        #expect(history.isEmpty)
    }

    @Test func activitySnapshotMixed() throws {
        let snapshot = try ShelfmarkJSONReading.object(ShelfmarkActivity.self, from: Fixtures.derived("activity_snapshot_mixed"))
        #expect(snapshot.status.tasks.count == 2)
        // History rows carry no `status`; the bucket supplies it.
        #expect(snapshot.status.task(id: "synthetic-h1")?.state == .complete)
        #expect(snapshot.dismissed == ["download:synthetic-old"])
    }

    @Test func historyWithRequestSnapshot() throws {
        let history = try ShelfmarkJSONReading.list(ShelfmarkHistoryEntry.self, from: Fixtures.live("requests/history_after_dismiss"))
        let entry = try #require(history.first)
        #expect(entry.itemKey == "request:1" && entry.finalStatus == "cancelled")
        #expect(entry.request?.title == "The Time Machine" && entry.request?.status == .cancelled)
    }

    @Test func requestPolicies() throws {
        let reader = try ShelfmarkJSONReading.object(ShelfmarkRequestPolicy.self, from: Fixtures.live("config/request_policy_reader"))
        #expect(reader.requestsEnabled && !reader.isAdmin && reader.defaults[.ebook] == .download)
        let requester = try ShelfmarkJSONReading.object(ShelfmarkRequestPolicy.self, from: Fixtures.live("config/request_policy_requester"))
        #expect(requester.defaults[.ebook] == .requestBook)
        #expect(requester.sourceModes.first { $0.source == "direct_download" }?.modes[.ebook] == .requestRelease)
        #expect(requester.sourceModes.first { $0.source == "prowlarr" }?.modes[.ebook] == .requestBook)
        let key = try ShelfmarkJSONReading.object(ShelfmarkRequestPolicy.self, from: Fixtures.live("config/request_policy_admin_key"))
        #expect(key.isAdmin)
    }

    @Test func unknownPolicyModeRanksAsBlocked() {
        let mode = ShelfmarkPolicyMode(rawValue: "request_with_payment")
        #expect(!mode.isKnown && mode.permissiveness == 0)
        #expect(ShelfmarkPolicyMode.download > ShelfmarkPolicyMode.requestRelease)
        #expect(ShelfmarkPolicyMode.requestRelease > ShelfmarkPolicyMode.requestBook)
        #expect(ShelfmarkPolicyMode.requestBook > ShelfmarkPolicyMode.blocked)
    }

    @Test func requestRecords() throws {
        let created = try ShelfmarkJSONReading.object(ShelfmarkRequest.self, from: Fixtures.live("requests/create_book_request"))
        #expect(created.id == 1 && created.status == .pending && created.level == .book)
        #expect(created.title == "The Time Machine" && created.author == "H. G. Wells" && created.year == "1895")
        #expect(created.release == nil && created.delivery == nil)
        #expect(created.createdAt != nil)
        let rejected = try ShelfmarkJSONReading.object(ShelfmarkRequest.self, from: Fixtures.live("requests/admin_reject"))
        #expect(rejected.status == .rejected && rejected.adminNote == "Colophon spike")
        let list = try ShelfmarkJSONReading.list(ShelfmarkRequest.self, from: Fixtures.live("requests/list_own"))
        #expect(list.count == 1)
        let admin = try ShelfmarkJSONReading.list(ShelfmarkRequest.self, from: Fixtures.live("requests/admin_list_pending"))
        #expect(admin.first?.username == "requester")
        let counts = try ShelfmarkJSONReading.object(ShelfmarkRequestCounts.self, from: Fixtures.live("requests/admin_counts"))
        #expect(counts.pending == 1 && counts.total == 1)
    }

    @Test func requestRecordsSourceDerived() throws {
        let list = try ShelfmarkJSONReading.list(ShelfmarkRequest.self, from: Fixtures.derived("requests_list_mixed"))
        #expect(list.count == 4)
        #expect(list[0].level == .release && list[0].release?.sourceID == "synthetic-d1")
        #expect(list[1].status == .fulfilled && list[1].delivery == .complete && list[1].reviewerUsername == "smadmin")
        #expect(list[2].delivery == .error && list[2].lastFailureReason == "Download failed: ConnectionError")
        // A status and delivery state from the future.
        #expect(list[3].status.rawValue == "escalated" && !list[3].status.isKnown && !list[3].status.isTerminal)
        #expect(list[3].delivery?.rawValue == "teleporting")
    }

    @Test func errorBodies() throws {
        let policy = ShelfmarkServerError.parse(status: 403, body: try Fixtures.live("releases/download_requester_policy"))
        #expect(policy.code == "policy_requires_request" && policy.requiredMode == .requestBook)
        #expect(policy.message == "Download not allowed by policy")
        // `message` wins over `error` when both are present.
        let both = ShelfmarkServerError.parse(status: 503, body: Data(#"{"error":"short","message":"Long explanation"}"#.utf8))
        #expect(both.message == "Long explanation")
        // A non-JSON body (a proxy's HTML page) keeps a snippet.
        let html = ShelfmarkServerError.parse(status: 502, body: Data("<html>Bad gateway</html>".utf8))
        #expect(html.message == "<html>Bad gateway</html>")
    }

    @Test func wrongShapeFailsWithDecodingError() {
        #expect(throws: ShelfmarkError.self) { try ShelfmarkJSONReading.object(ShelfmarkQueue.self, from: Data("[]".utf8)) }
        #expect(throws: ShelfmarkError.self) { try ShelfmarkJSONReading.list(ShelfmarkRequest.self, from: Data("{}".utf8)) }
        #expect(throws: ShelfmarkError.self) { try ShelfmarkJSONReading.object(ShelfmarkAuthCheck.self, from: Data("<html>".utf8)) }
    }

    @Test func lenientNumbersAndStrings() throws {
        let release = try ShelfmarkJSONReading.object(ShelfmarkRelease.self, from: Data(
            #"{"source":"x","source_id":12345,"title":"T","size_bytes":"2048","seeders":"7","format":"EPUB"}"#.utf8))
        #expect(release.sourceID == "12345" && release.sizeBytes == 2048 && release.seeders == 7 && release.format == "epub")
    }
}
#endif
