import CWAClient
import Foundation
import LibraryStore
import LibrarySync
import Testing
@testable import Colophon

/// Send To with stubbed server calls: the test server cannot send e-mail or sync to Kobo, so the
/// queued → sent/failed path and the Kobo modes are covered here.
@Suite("send to")
@MainActor
struct SendCenterTests {
    actor Server {
        var settings = AccountSendSettings(ereaderAddresses: ["me@kindle.example"], kobo: .unavailable)
        var options = [EReaderSendOption(format: "epub", convert: 0, label: "Send Epub")]
        var answer = EReaderSendResponse.queued("Success! Book queued for sending to me@kindle.example")
        var tasks: [ServerTask] = []
        var sends: [Int] = []
        var koboShelves: Set<Int> = []

        func set(settings: AccountSendSettings) { self.settings = settings }
        func set(answer: EReaderSendResponse) { self.answer = answer }
        func set(tasks: [ServerTask]) { self.tasks = tasks }
        func set(koboShelves: Set<Int>) { self.koboShelves = koboShelves }
        func recordSend(_ id: Int) -> EReaderSendResponse {
            sends.append(id)
            return answer
        }
    }

    func center(_ server: Server, store: LibraryStore? = nil) -> SendCenter {
        let center = SendCenter(historyURL: FileManager.default.temporaryDirectory.appendingPathComponent("sends-\(UUID().uuidString).json"))
        center.pollInterval = .milliseconds(20)
        center.reset(service: SendService(
            accountSettings: { await server.settings },
            sendPage: { _ in EReaderSendPage(options: await server.options, addresses: []) },
            send: { id, _ in await server.recordSend(id) },
            tasks: { await server.tasks },
            shelfSyncsToKobo: { await server.koboShelves.contains($0) }
        ), user: "editor", store: store)
        return center
    }

    func task(_ id: String, book: Int, _ state: ServerTask.State, error: String? = nil) -> ServerTask {
        ServerTask(id: id, user: "editor", message: "E-mail: Book send to eReader", bookID: book, state: state, error: error, startTime: nil)
    }

    @Test func queuedSendIsFollowedUntilItFails() async {
        let server = Server()
        await server.set(tasks: [task("old", book: 2, .failed, error: "earlier")])
        let center = center(server)
        await center.loadSettings()
        #expect(center.eReaderUnavailable(canDownload: true) == nil)
        let record = await center.sendToEReader(bookID: 2, title: "Pride and Prejudice")
        #expect(record.state == .queued)
        #expect(record.format == "EPUB")
        await server.set(tasks: [task("old", book: 2, .failed, error: "earlier"), task("new", book: 2, .running)])
        #expect(await center.pollOnce(), "still running")
        await server.set(tasks: [task("old", book: 2, .failed, error: "earlier"),
                                 task("new", book: 2, .failed, error: "Socket Error sending e-mail: Connection refused")])
        center.follow()
        await waitUntil { center.history.first?.state != .queued }
        #expect(center.history.first?.state == .failed("Socket Error sending e-mail: Connection refused"))
        #expect(center.history.first?.taskID == "new", "the earlier task is never matched")
    }

    @Test func smtpRefusalDisablesTheEReaderUntilCheckedAgain() async {
        let server = Server()
        await server.set(answer: .refused("Please configure the SMTP mail settings first..."))
        let center = center(server)
        await center.loadSettings()
        let record = await center.sendToEReader(bookID: 2, title: "Pride and Prejudice")
        #expect(record.state == .refused("Please configure the SMTP mail settings first..."))
        #expect(center.eReaderUnavailable(canDownload: true) == .smtpNotConfigured)
        await center.recheckSMTP()
        #expect(center.eReaderUnavailable(canDownload: true) == nil)
        #expect(center.eReaderUnavailable(canDownload: false) == .noDownloadPermission)
    }

    @Test func missingAddressIsAReason() async {
        let server = Server()
        await server.set(settings: AccountSendSettings(ereaderAddresses: [], kobo: .unavailable))
        let center = center(server)
        await center.loadSettings()
        #expect(center.eReaderUnavailable(canDownload: true) == .noEReaderAddress)
        #expect(center.kobo == nil, "Kobo is hidden when the server has no Kobo sync")
    }

    @Test func koboModes() async throws {
        let store = try LibraryStore.inMemory()
        try store.replaceShelves([
            ShelfInput(serverID: 4, kind: .regular, name: "Kobo", isPublic: false, bookIDs: []),
            ShelfInput(serverID: 5, kind: .regular, name: "Other", isPublic: false, bookIDs: []),
        ])
        let server = Server()
        await server.set(settings: AccountSendSettings(ereaderAddresses: [], kobo: .wholeLibrary))
        let center = center(server, store: store)
        await center.loadSettings()
        #expect(center.kobo == .failure(SendCenter.KoboUnavailable(reason: .koboWholeLibrary)))
        await server.set(settings: AccountSendSettings(ereaderAddresses: [], kobo: .selectedShelves))
        await center.loadSettings(force: true)
        #expect(center.kobo == .failure(SendCenter.KoboUnavailable(reason: .noKoboShelf)))
        await server.set(koboShelves: [4])
        await center.loadSettings(force: true)
        let shelves = try center.kobo?.get()
        #expect(shelves?.map(\.name) == ["Kobo"])
    }
}
