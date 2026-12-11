import CWAClient
import Foundation
import LibraryStore
import LibrarySync
import os
import Testing
import UploadKit
@testable import Colophon

@Suite("diagnostics redactor")
struct DiagnosticsRedactorTests {
    @Test func hostsBecomeStablePlaceholdersInRegistrationOrder() {
        var redactor = DiagnosticsRedactor(hosts: ["books.example.org", "10.0.0.5"])
        #expect(redactor.placeholder(forHost: "BOOKS.example.org").text == "host-1")
        #expect(redactor.placeholder(forHost: "10.0.0.5").text == "host-2")
        let text = redactor.redact("GET https://books.example.org:8443/calibre/ajax/listbooks?search=x failed; also tried 10.0.0.5 and other.example.net").text
        #expect(text == "GET https://host-1:8443/‹path› failed; also tried host-2 and host-3")
        #expect(redactor.redact("again other.example.net").text == "again host-3")
    }

    @Test func ipAddressesButNotVersionsOrTimes() {
        var redactor = DiagnosticsRedactor()
        let text = redactor.redact("connect 192.168.1.20 then [fe80::1] at 12:30:45 on CWA 4.0.8 and 2001:db8:0:0:0:0:2:1").text
        #expect(!text.contains("192.168"))
        #expect(!text.contains("fe80"))
        #expect(!text.contains("2001:db8"))
        #expect(text.contains("12:30:45"))
        #expect(text.contains("4.0.8"))
    }

    @Test func secretsEmailsTokensAndQuotes() {
        var redactor = DiagnosticsRedactor(secrets: ["hunter2-pass", "ab"], userText: ["Moby Dick"])
        let text = redactor.redact("""
            login hunter2-pass for reader@mail.example; token=abc.def cookie: xyz; \
            got “The Secret History” and "Other Book" and 'Third' from moby dick; \
            id 0f8fad5b-d9cb-469f-a165-70867728950e key 9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08 \
            saved /Users/someone/Library/Developer/x.sqlite; didn't fail; CWAClient.CWAError.network; book.epub; ab ab
            """).text
        #expect(!text.contains("hunter2"))
        #expect(!text.contains("reader@"))
        #expect(!text.contains("abc.def"))
        #expect(!text.contains("xyz"))
        #expect(!text.contains("Secret History"))
        #expect(!text.contains("Other Book"))
        #expect(!text.contains("Third"))
        #expect(!text.lowercased().contains("moby"))
        #expect(!text.contains("0f8fad5b"))
        #expect(!text.contains("9f86d081"))
        #expect(!text.contains("someone"))
        #expect(text.contains("didn't fail"), "an apostrophe is not a quote")
        #expect(text.contains("CWAClient.CWAError.network"), "type names are not hosts")
        #expect(text.contains("book.epub"), "file names are not hosts")
        #expect(text.contains("ab ab"), "secrets shorter than the minimum are not searched for")
    }

    @Test func libraryPhrasesMatchWholeWordsOnly() {
        var redactor = DiagnosticsRedactor(userText: ["Emma", "Jane Austen", "Pride and Prejudice", "…It…"])
        let text = redactor.redact("Emma by JANE AUSTEN; Emmanuel; pride and prejudice! It stays").text
        #expect(text == "‹text› by ‹text›; Emmanuel; ‹text›! It stays")
    }

    @Test func manyLibraryPhrasesStayFast() {
        let titles = (0..<5_000).map { "Synthetic Title Number \($0)" } + (0..<2_000).map { "Author \($0) Name" }
        var redactor = DiagnosticsRedactor(userText: titles)
        let clock = ContinuousClock()
        let start = clock.now
        for index in 0..<400 {
            _ = redactor.redact("Line \(index): Synthetic Title Number \(index) by Author \(index) Name failed with status 500")
        }
        #expect(clock.now - start < .seconds(2))
        #expect(redactor.redact("Synthetic Title Number 4999 by Author 7 Name").text == "‹text› by ‹text›")
    }

    @Test func appIdentifiersAreKept() {
        var redactor = DiagnosticsRedactor()
        #expect(redactor.redact("com.jackabee.colophon.covers").text == "com.jackabee.colophon.covers")
    }
}

@Suite("diagnostics log rendering")
struct DiagnosticsLogTests {
    let date = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func formatPlaceholdersAreSubstitutedInOrder() {
        var values = ["1", "two", "3.5"].makeIterator()
        let text = DiagnosticsLogRenderer.substitute(format: "a %ld b %{public}s c %.1f d %% e") { values.next() ?? "?" }
        #expect(text == "a 1 b two c 3.5 d % e")
    }

    @Test func contentCategoriesDropTextOthersRedactIt() {
        var redactor = DiagnosticsRedactor(hosts: ["cwa.example"])
        let search = DiagnosticsLogRecord(date: date, category: "MetadataFetch", level: "notice",
                                          format: "Book %{public}ld: searching for “%{public}s”. Asking %{public}s",
                                          arguments: [.number("12"), .publicText("Dune Messiah"), .publicText("google")])
        let sync = DiagnosticsLogRecord(date: date, category: "AppModel", level: "error",
                                        format: "Sync failed: %{public}s",
                                        arguments: [.publicText("Could not connect to cwa.example")])
        let hidden = DiagnosticsLogRecord(date: date, category: "Upload", level: "error", format: "Could not stage %{private}s: %{public}s",
                                          arguments: [.privateValue, .publicText("Dune.epub is broken")])
        let lines = DiagnosticsLogRenderer.render([search, sync, hidden], redactor: &redactor).lines.map(\.text)
        #expect(lines.count == 3)
        #expect(lines.allSatisfy { !$0.contains("Dune") })
        #expect(lines.contains { $0.contains("[MetadataFetch] Book 12: searching for") })
        #expect(lines.contains { $0.hasSuffix("Sync failed: Could not connect to host-1") })
        #expect(lines.contains { $0.contains("Could not stage ‹private›: ‹text›") })
    }

    @Test func capsKeepTheNewestLines() {
        var redactor = DiagnosticsRedactor()
        let records = (0..<50).map { index in
            DiagnosticsLogRecord(date: date.addingTimeInterval(Double(index)), category: "AppModel", level: "info",
                                 format: "line %ld", arguments: [.number(String(index))])
        }
        let output = DiagnosticsLogRenderer.render(records, redactor: &redactor, maximumLines: 10, maximumBytes: 100_000)
        #expect(output.lines.count == 10)
        #expect(output.omitted == 40)
        #expect(output.lines.last?.text.hasSuffix("line 49") == true)
        #expect(output.lines.first?.text.hasSuffix("line 40") == true)
        let small = DiagnosticsLogRenderer.render(records, redactor: &redactor, maximumLines: 100, maximumBytes: 200)
        #expect(small.lines.count < 10)
        #expect(small.lines.reduce(0) { $0 + $1.text.utf8.count + 1 } <= 200)
    }

    /// The real `OSLogStore` path: a public title logged in a content category does not reach
    /// the rendered lines, and the format text does.
    @Test func liveLogStoreIsReadAndRedacted() async throws {
        let marker = UUID().uuidString.prefix(8)
        let logger = Logger(subsystem: DiagnosticsLogCollector.subsystem, category: "MetadataFetch")
        logger.notice("Diagnostics probe \(String(marker), privacy: .public): searching for “\("Zorblax Chronicles", privacy: .public)” in \(7, privacy: .public) providers")
        var records: [DiagnosticsLogRecord] = []
        for _ in 0..<20 {
            records = DiagnosticsLogCollector.collect(window: 300).filter { $0.format.contains("Diagnostics probe") }
            if !records.isEmpty { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        try #require(!records.isEmpty, "OSLogStore returned this process's entry")
        var redactor = DiagnosticsRedactor()
        let lines = DiagnosticsLogRenderer.render(records, redactor: &redactor).lines.map(\.text)
        #expect(lines.allSatisfy { !$0.contains("Zorblax") })
        #expect(lines.contains { $0.contains("[MetadataFetch] Diagnostics probe ‹text›: searching for") && $0.contains("in 7 providers") })
    }
}

@Suite("crash report store")
struct CrashReportStoreTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("crash-\(UUID().uuidString)")

    func payload(_ marker: Int, padding: Int = 0, message: String = "") -> Data {
        let object: [String: Any] = [
            "timeStampBegin": "2026-12-09 00:00:00", "timeStampEnd": "2026-12-10 00:00:00",
            "crashDiagnostics": [[
                "version": "1.0.0",
                "diagnosticMetaData": ["appBuildVersion": "\(marker)", "osVersion": "iPhone OS 26.1", "deviceType": "iPhone17,1",
                                       "exceptionType": 1, "signal": 11, "pad": String(repeating: "x", count: padding),
                                       "objectiveCexceptionReason": ["composedMessage": message, "formatString": "key %@ missing",
                                                                     "arguments": [message], "exceptionName": "NSInvalidArgumentException"]],
                "callStackTree": ["callStackPerThread": true, "callStacks": []],
            ]],
            "hangDiagnostics": [["diagnosticMetaData": ["hangDuration": "3 sec"]], ["diagnosticMetaData": ["hangDuration": "5 sec"]]],
        ]
        return try! JSONSerialization.data(withJSONObject: object)
    }

    @Test func savesSanitisesAndCountsKinds() throws {
        let store = CrashReportStore(directory: directory)
        defer { store.deleteAll() }
        guard case .saved(let url) = store.save(payload: payload(1, message: "The Zorblax Chronicles")) else {
            Issue.record("not saved")
            return
        }
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(!text.contains("Zorblax"))
        #expect(text.contains("key %@ missing"))
        #expect(text.contains("NSInvalidArgumentException"))
        let reports = store.reports()
        #expect(reports.count == 1)
        #expect(reports.first?.kinds == ["crash": 1, "hang": 2])
        #expect(store.save(payload: payload(1, message: "The Zorblax Chronicles")) == .duplicate)
        #expect(store.save(payload: Data("not json".utf8)) == .rejected)
        store.deleteAll()
        #expect(store.count == 0)
    }

    @Test func keepsTheNewestWithinCountAndSize() throws {
        let store = CrashReportStore(directory: directory, maximumCount: 3, maximumBytes: 10_000)
        defer { store.deleteAll() }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        for index in 0..<5 {
            store.save(payload: payload(index), receivedAt: start.addingTimeInterval(Double(index) * 60))
        }
        var reports = store.reports()
        #expect(reports.count == 3)
        #expect(reports.map(\.receivedAt) == [4, 3, 2].map { start.addingTimeInterval(Double($0) * 60) })

        // Two large ones: the budget keeps only the newest that fit.
        store.save(payload: payload(10, padding: 4_700), receivedAt: start.addingTimeInterval(600))
        store.save(payload: payload(11, padding: 4_700), receivedAt: start.addingTimeInterval(660))
        reports = store.reports()
        #expect(reports.reduce(0) { $0 + $1.byteCount } <= 10_000)
        #expect(reports.first?.receivedAt == start.addingTimeInterval(660))
        #expect(reports.count < 3, "the oldest no longer fit")

        // Larger than the whole budget on its own: not stored.
        #expect(store.save(payload: payload(12, padding: 20_000), receivedAt: start.addingTimeInterval(700)) == .rejected)
    }

    @Test @MainActor func reportsModelCountsAndDeletes() {
        let store = CrashReportStore(directory: directory)
        store.save(payload: payload(1))
        let model = DiagnosticReports(store: store)
        #expect(model.count == 1)
        #expect(!model.isSubscribed)
        model.deleteAll()
        #expect(model.count == 0)
    }
}

@MainActor
@Suite("diagnostics export")
struct DiagnosticsExportTests {
    // Recognisable values that must never appear in an export.
    static let username = "zelda.quillon"
    static let password = "Pa55-word-Qx7Zk"
    static let koboToken = "kobotok9f3e2d1c0b9a8f7e6d5c4b3a2f1e0d9c"
    static let headerValue = "gw-Hdr-Value-31337"
    static let primaryHost = "cwa-private-host.test"
    static let secondHost = "books.quillon-family.example"
    static let secondIP = "198.51.100.23"
    static let title = "The Zorblax Chronicles"
    static let author = "Quillon Vantablack"
    static let query = "Zorblax search words"
    static let shelf = "Quillon Bedside Pile"
    static let fileName = "Zorblax-Draft.epub"
    static let email = "zelda.kindle@mail.example"

    static var forbidden: [String] {
        [username, password, koboToken, headerValue, primaryHost, secondHost, secondIP, "Zorblax", "Quillon",
         "Vantablack", "zelda", "kindle@", "31337"]
    }

    @Test func exportContainsNoSecretsOrNames() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("diag-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = FakeServerTransport()
        transport.password = Self.password
        let accounts = InMemoryAccountStore()
        var account = StoredAccount(
            addresses: [
                ServerAddress(url: "http://\(Self.primaryHost)", label: "Home \(Self.username)",
                              headers: [CustomHeader(name: "X-Gateway-Key", value: Self.headerValue)]),
                ServerAddress(url: "https://\(Self.secondHost):8443/calibre"),
                ServerAddress(url: "http://\(Self.secondIP):8083", plainHTTPAcknowledged: true),
            ],
            username: Self.username, password: Self.password
        )
        account.koboToken = Self.koboToken
        try accounts.save(account)

        let inbox = UploadInbox(root: root.appendingPathComponent("uploads"))
        try inbox.save(UploadItem(fileName: Self.fileName, byteCount: 10, target: .newBook, origin: .app,
                                  state: .failed("The server refused “\(Self.title)” by \(Self.author) (\(Self.fileName))")))
        try inbox.save(UploadItem(fileName: "other.epub", byteCount: 10, target: .newBook, origin: .shareExtension,
                                  state: .inLibrary(bookID: 9, title: Self.title)))
        let journalDirectory = root.appendingPathComponent("bulk")
        var job = BulkJobRecord(action: .addToShelf(serverID: 4, name: Self.shelf), bookIDs: [1, 2, 3],
                                titles: [1: Self.title, 2: "Emma", 3: "Dracula"])
        job.outcomes = [1: .failed("Could not add \(Self.title) to \(Self.shelf) at https://\(Self.secondHost)/shelf/4"),
                        2: .succeeded, 3: .refused("\(Self.author) is not allowed")]
        job.state = .finished
        try BulkJobJournal(directory: journalDirectory).save(job)

        let reportsDirectory = root.appendingPathComponent("reports")
        let crash = CrashReportStore(directory: reportsDirectory)
        let payload: [String: Any] = ["crashDiagnostics": [["diagnosticMetaData": [
            "exceptionType": 1,
            "objectiveCexceptionReason": ["composedMessage": "missing key \(Self.title)", "arguments": [Self.title],
                                          "formatString": "missing key %@"],
            "terminationReason": "Namespace SIGNAL, connecting to \(Self.secondHost) as \(Self.username)",
        ]]]]
        crash.save(payload: try JSONSerialization.data(withJSONObject: payload))

        var dependencies = AppDependencies(
            accountStore: accounts,
            libraryStore: try LibraryStore.inMemory(),
            rateLimiter: LoginRateLimiter(limits: .init(perMinute: 10, perDay: 10)),
            transport: transport
        )
        dependencies.bulkJournalDirectory = journalDirectory
        dependencies.uploadInbox = inbox
        dependencies.diagnosticReportsDirectory = reportsDirectory
        dependencies.trust = CertificateTrustStore()
        dependencies.trust?.trust(CertificateInfo(host: Self.secondHost, port: 8443, sha256: "ab", subject: "CN=\(Self.secondHost)"))
        try dependencies.libraryStore.setSyncDate(Date(), for: SyncStateKey.lastFullSync)

        let app = AppModel(dependencies: dependencies)
        await app.start(resetFirst: false)
        #expect(app.route == .main)
        await waitUntil({ !app.isSyncing }, timeout: .seconds(10))
        app.uploads.reload()
        // A book of the library whose author a server message names without quotes (added after
        // the launch sync, which would remove a book the fake server does not list).
        _ = try app.store.upsertBooks([BookInput(
            id: 9, uuid: "u9", title: Self.title, titleSort: Self.title, authors: [Self.author], authorSort: Self.author,
            series: "Zorblax Saga", dateAdded: Date(timeIntervalSince1970: 1_700_000_000))])

        var snapshot = await DiagnosticsExporter.snapshot(of: app)
        // What the app logs, including a category that marks the search text public.
        snapshot.logRecords += [
            DiagnosticsLogRecord(date: Date(), category: "MetadataFetch", level: "notice",
                                 format: "Book %{public}ld: searching for “%{public}s”",
                                 arguments: [.number("1"), .publicText(Self.query)]),
            DiagnosticsLogRecord(date: Date(), category: "AppModel", level: "error", format: "Sync failed: %{public}s",
                                 arguments: [.publicText("\(Self.username)@\(Self.secondHost) refused: token=\(Self.koboToken)")]),
            DiagnosticsLogRecord(date: Date(), category: "CWASession", level: "info", format: "Session lost on %{public}s",
                                 arguments: [.publicText("/kobo/\(Self.koboToken)/v1/library")]),
        ]
        snapshot.eReaderAddresses = [Self.email]
        snapshot.syncActivity = .failed("Could not reach \(Self.secondIP) for \(Self.email)")
        snapshot.addressStatuses[account.addresses[1].id] = .unusable(.redirectedElsewhere(host: "sso.quillon-family.example"))
        snapshot.addressStatuses[account.addresses[2].id] = .unusable(.noAnswer("\(Self.secondIP):8083 refused"))

        let report = DiagnosticsReportBuilder.build(snapshot)
        let text = String(decoding: try report.encoded(), as: UTF8.self)

        for value in Self.forbidden {
            #expect(!text.lowercased().contains(value.lowercased()), "\(value) appears in the export")
        }
        // What it does say.
        #expect(report.addresses.map(\.host.text) == ["host-1", "host-2", "host-3"])
        #expect(report.addresses.map(\.scheme) == ["http", "https", "http"])
        #expect(report.addresses[0].isPlainHTTPToAnotherMachine)
        #expect(report.addresses[0].customHeaderCount == 1)
        #expect(report.addresses[1].certificatePinned)
        #expect(report.addresses[1].hasPathPrefix)
        #expect(report.server.version == "4.0.8")
        #expect(report.server.compatibility == "tested")
        #expect(report.server.signInMethod == "password")
        #expect(report.features.koboTokenStored)
        #expect(!report.features.providerCoverPreviews, "cover previews from providers are off by default")
        #expect(text.contains("\"providerCoverPreviews\":false") || text.contains("\"providerCoverPreviews\" : false"))
        snapshot.providerCoverPreviews = true
        #expect(DiagnosticsReportBuilder.build(snapshot).features.providerCoverPreviews)
        #expect(report.library.books == 4)
        #expect(report.uploads.failed == 1 && report.uploads.finished == 1)
        #expect(report.bulkJobs.first?.action == "addToShelf")
        #expect(report.bulkJobs.first?.failed == 1)
        #expect(report.crashReports.count == 1)
        #expect(text.contains("missing key %@"))
        #expect(report.log.lines.contains { $0.text.contains("[MetadataFetch] Book 1: searching for") })
        #expect(text.contains(DiagnosticsReport.format))
    }

    @Test func exportStatesCapabilitiesAndWriteAccessWithoutUserData() throws {
        var account = StoredAccount(addresses: [ServerAddress(url: "http://\(Self.primaryHost)")],
                                    username: Self.username, password: Self.password)
        account.capabilities = ServerCapabilities(serverVersion: "CWA/v4.1.2", probedAt: Date(timeIntervalSince1970: 1_800_000_000),
                                                  isComplete: false, singleFieldEdits: true, toggleRoutes: false,
                                                  bookDetailsRoute: nil, opdsFeeds: true, cwaAdminRoutes: nil, uploads: true)
        account.writeAccess = WriteAccessGrant(version: "4.1.2", grantedAt: Date(timeIntervalSince1970: 1_800_000_100),
                                               checkedBookID: 31337)
        var snapshot = DiagnosticsSnapshot()
        snapshot.account = account
        snapshot.serverVersion = ServerVersion("CWA/v4.1.2")

        let report = DiagnosticsReportBuilder.build(snapshot)
        let capabilities = try #require(report.capabilities)
        #expect(capabilities.probedVersion == "4.1.2" && !capabilities.complete)
        #expect(capabilities.singleFieldEdits == true && capabilities.toggleRoutes == false && capabilities.bookDetailsRoute == nil)
        #expect(capabilities.opdsFeeds == true && capabilities.uploads == true)
        #expect(report.writeAccess.decision == "allowed" && report.writeAccess.granted)
        #expect(report.writeAccess.grantedForVersion == "4.1.2")
        #expect(report.server.compatibility == "untested")

        let text = String(decoding: try report.encoded(), as: UTF8.self)
        #expect(text.contains("\"writeAccess\"") && text.contains("\"toggleRoutes\" : false"))
        #expect(!text.contains("31337") && !text.contains("checkedBook"), "the book the check used is left out")
        #expect(!text.contains(Self.username) && !text.contains(Self.primaryHost))

        // A server update since the grant: asks again, and says for which version editing was on.
        snapshot.serverVersion = ServerVersion("CWA/v4.2.0")
        let updated = DiagnosticsReportBuilder.build(snapshot)
        #expect(updated.writeAccess.decision == "needsGrant" && updated.writeAccess.grantedForVersion == "4.1.2")
        // Nothing probed, no grant, version not read.
        let empty = DiagnosticsReportBuilder.build(DiagnosticsSnapshot())
        #expect(empty.capabilities == nil && empty.writeAccess.decision == "versionUnknown" && !empty.writeAccess.granted)
    }
}
