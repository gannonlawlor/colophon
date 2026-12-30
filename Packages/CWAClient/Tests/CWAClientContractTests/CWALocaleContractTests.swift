import Foundation
import Testing
@testable import CWAClient

/// Runs only in the second pass of `scripts/test-contract.sh`, with the editor's interface
/// language switched (`CWA_CONTRACT_LOCALE`, test-server/account_locale.py): the answers the
/// client reads by structure must come out the same as in English. Read-only, plus one
/// refused send that sends nothing (no SMTP on the test server).
@Suite(
    "CWA locale contract (live local test server, non-English account)",
    .serialized,
    .enabled(if: ContractEnvironment.isAvailable && ProcessInfo.processInfo.environment["CWA_CONTRACT_LOCALE"] != nil,
             "set CWA_CONTRACT_LOCALE (scripts/test-contract.sh switches the editor's language for this pass)")
)
struct CWALocaleContractTests {
    let locale = ProcessInfo.processInfo.environment["CWA_CONTRACT_LOCALE"] ?? "en"

    func client() async throws -> CWAClient { try await ContractContext.shared.client() }

    @Test func theAccountLocaleIsReadFromThePage() async throws {
        let client = try await client()
        #expect(try await client.accountLocale() == locale)
        await ContractContext.shared.saveCookies()
    }

    @Test func shelfNamesAndThePublicFlagDoNotDependOnTheLanguage() async throws {
        let shelves = try await client().shelves()
        let detective = try #require(shelves.first { $0.kind == .regular && $0.name == "Detective Fiction" },
                                     "names without translated suffixes: \(shelves.map(\.name))")
        #expect(detective.isPublic)
        #expect(shelves.contains { $0.kind == .regular && $0.name == "Editor Picks" && !$0.isPublic })
        // CWA 5 names its built-in magic shelves in the account's language.
        #expect(shelves.contains { $0.kind == .magic && ($0.name == "Recently Added" || ContractEnvironment.usesJSONAPI) } == (ContractEnvironment.expectedVersion.product != .calibreWeb))
    }

    @Test func languageNamesAreTheAccountsAndTheListOfAcceptedNamesAgrees() async throws {
        let client = try await client()
        let name = try await CWAWriteContractTests.serverLanguageName(code: "en", client: client)
        #expect(name.lowercased() != "english" || locale.hasPrefix("en"))
        let page = try await client.listBooks(offset: 0, limit: 100)
        let listed = Set(page.books.flatMap(\.languages).map { $0.lowercased() })
        #expect(listed.contains(name.lowercased()), "the listing uses the same names: \(listed.sorted())")
        #expect(try await client.languageNames(matching: "English").allSatisfy { $0.lowercased() != "english" } || locale.hasPrefix("en"),
                "English names are not accepted in another locale")
    }

    @Test func aRefusedSendIsClassifiedWithoutReadingTheMessage() async throws {
        let client = try await client()
        _ = try await client.serverVersion() // as the app does on connecting
        let page = try await client.listBooks(offset: 0, limit: 10)
        let book = try #require(page.books.first)
        guard case .refused(let message) = try await client.sendToEReader(bookID: book.id, format: "epub", convert: 0) else {
            Issue.record("the test server has no SMTP, so the send must be refused"); return
        }
        #expect(!message.contains("SMTP settings"), "the message is translated: \(message)")
        #expect(await client.classifySendRefusal(bookID: book.id, message: message) == .mailNotConfigured)
    }
}
