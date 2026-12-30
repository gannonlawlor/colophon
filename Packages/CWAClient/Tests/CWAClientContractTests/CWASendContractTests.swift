import Foundation
import Testing
@testable import CWAClient

/// Send to e-reader against the live test server. Its SMTP settings are deliberately not set up,
/// so the send route refuses at once and nothing is queued (real delivery stays unverified);
/// the account's e-reader address is an `example.invalid` address in any case.
@Suite(
    "CWA send to e-reader (live local test server)",
    .serialized,
    .enabled(if: ContractEnvironment.isAvailable, "set CWA_CONTRACT_* (scripts/test-contract.sh) and start colophon-cwa-test")
)
struct CWASendContractTests {
    func client() async throws -> CWAClient {
        try await ContractContext.shared.client()
    }

    @Test func profileAndBookPage() async throws {
        let client = try await client()
        let settings = try await client.accountSendSettings()
        #expect(!settings.ereaderAddresses.isEmpty, "the seeded editor has an e-reader address")
        #expect(settings.kobo == .selectedShelves, "Kobo sync is on; the editor syncs selected shelves (Phase 7 seed)")
        let books = try await client.listBooks(offset: 0, limit: 1)
        let book = try #require(books.books.first)
        let page = try await client.ereaderSendPage(bookID: book.id)
        let hidesSending = ContractEnvironment.expectedVersion.product == .nextGen
        #expect(page.options.isEmpty == hidesSending, "CWA lists the formats even without SMTP; NextGen then offers no sending")
        #expect(page.options.allSatisfy { $0.format == $0.format.lowercased() && !$0.label.isEmpty })
        await ContractContext.shared.saveCookies()
    }

    @Test func sendFailureShapeWithoutSMTP() async throws {
        let client = try await client()
        let books = try await client.listBooks(offset: 0, limit: 1)
        let book = try #require(books.books.first)
        let page = try await client.ereaderSendPage(bookID: book.id)
        let option = ContractEnvironment.expectedVersion.product == .nextGen
            ? EReaderSendOption(format: "epub", convert: 0, label: "") : try #require(page.options.first)
        let tasksBefore = try await client.serverTasks().filter(\.isEmail).count
        let answer = try await client.sendToEReader(bookID: book.id, format: option.format, convert: option.convert)
        guard case .refused(let message) = answer else {
            Issue.record("expected a refusal without SMTP, got \(answer)")
            return
        }
        #expect(message.localizedCaseInsensitiveContains("SMTP"), "\(message)")
        let tasksAfter = try await client.serverTasks().filter(\.isEmail).count
        #expect(tasksAfter == tasksBefore, "a refused send queues nothing")
        await ContractContext.shared.saveCookies()
    }
}
