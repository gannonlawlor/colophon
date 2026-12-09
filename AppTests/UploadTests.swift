import CWAClient
import Foundation
import LibraryStore
import Testing
import UploadKit
@testable import Colophon

@Suite("uploads")
@MainActor
struct UploadCenterTests {
    func inbox() -> UploadInbox {
        UploadInbox(root: FileManager.default.temporaryDirectory.appendingPathComponent("uploads-\(UUID().uuidString)"))
    }

    @Test func acceptedUploadsAreMatchedToNewBooksInOrder() throws {
        let store = try LibraryStore.inMemory()
        _ = try store.upsertBooks([AttentionAppTests.book(1, cover: true, added: 100), AttentionAppTests.book(2, cover: true, added: 200)])
        let inbox = inbox()
        defer { inbox.removeAll() }
        let first = UploadItem(createdAt: Date(timeIntervalSince1970: 1), fileName: "a.epub", state: .accepted, knownMaxBookID: 2)
        let second = UploadItem(createdAt: Date(timeIntervalSince1970: 2), fileName: "b.epub", state: .accepted, knownMaxBookID: 2)
        let format = UploadItem(createdAt: Date(timeIntervalSince1970: 3), fileName: "c.pdf", target: .addFormat(bookID: 1), state: .accepted)
        for item in [first, second, format] { try inbox.save(item) }
        let center = UploadCenter(inbox: inbox)
        center.store = store

        center.matchIngested()
        #expect(center.items.allSatisfy { $0.state == .accepted }, "nothing new in the library yet")

        _ = try store.upsertBooks([AttentionAppTests.book(5, cover: true, added: 500)])
        center.matchIngested()
        #expect(inbox.item(first.id)?.state == .inLibrary(bookID: 5, title: "Book 5"))
        #expect(inbox.item(second.id)?.state == .accepted)

        _ = try store.upsertBooks([AttentionAppTests.book(6, cover: true, added: 600)])
        center.matchIngested()
        #expect(inbox.item(second.id)?.state == .inLibrary(bookID: 6, title: "Book 6"))
        #expect(inbox.item(format.id)?.state == .accepted, "a format upload is not a new book")
    }

    @Test func finishedItemsAreClearedAndSeen() throws {
        let inbox = inbox()
        defer { inbox.removeAll() }
        try inbox.save(UploadItem(fileName: "done.epub", state: .inLibrary(bookID: 3, title: "Done")))
        try inbox.save(UploadItem(fileName: "failed.exe", state: .failed("not allowed")))
        try inbox.save(UploadItem(fileName: "running.epub", state: .uploading))
        let center = UploadCenter(inbox: inbox)
        #expect(center.unseenCount == 2)
        #expect(center.hasUnfinished)
        center.markSeen()
        #expect(center.unseenCount == 0)
        #expect(!center.canRetry(center.items.first { $0.fileName == "failed.exe" }!), "no staged copy to send again")
        center.clearFinished()
        #expect(center.items.map(\.fileName) == ["running.epub"])
    }
}

private extension UploadItem {
    init(createdAt: Date = .now, fileName: String, target: UploadTarget = .newBook, state: State, knownMaxBookID: Int? = nil) {
        self.init(fileName: fileName, byteCount: 10, target: target, origin: .app, createdAt: createdAt, state: state,
                  knownMaxBookID: knownMaxBookID)
    }
}

@Suite("session renewal")
@MainActor
struct SessionRenewalAppTests {
    @Test func anUploadTheEndedSessionTurnedAwayCanBeRetried() throws {
        let inbox = UploadInbox(root: FileManager.default.temporaryDirectory.appendingPathComponent("uploads-\(UUID().uuidString)"))
        defer { inbox.removeAll() }
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("renew-\(UUID().uuidString).epub")
        try Data("book".utf8).write(to: source)
        var item = try inbox.stage(source, target: .newBook, origin: .shareExtension)
        item = try #require(inbox.update(item.id) { $0.state = .failed(UploadAnswer.sessionEnded) })
        inbox.removeBody(item.id)
        let center = UploadCenter(inbox: inbox)
        #expect(center.canRetry(item))
    }

    @Test func diagnosticsExplainCalmlyAndPointToBasicOnlyWhenFrequent() {
        var budget = LoginBudget(limits: .default, remainingThisMinute: 2, remainingToday: 29, nextAllowed: nil,
                                 usedToday: 1, silentToday: 1, lastSilent: .now)
        #expect(SessionDiagnosticsText.remaining(budget) == "2 this minute · 29 today")
        #expect(SessionDiagnosticsText.renewals(budget) == "1 in the last 24 hours")
        #expect(!SessionDiagnosticsText.explanation(budget).contains("Session protection"))
        budget.silentToday = 3
        let frequent = SessionDiagnosticsText.explanation(budget)
        #expect(frequent.contains("Session protection"))
        #expect(frequent.contains("3 times today"))
        #expect(!SessionDiagnosticsText.explanation(nil).contains("Session protection"))
    }
}
