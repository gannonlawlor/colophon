import Foundation
import Testing
@testable import CWAClient

/// The Kobo reading-state API against the live local test server (Phase R2). Uses Emma (seed
/// book 3, already on the editor's Kobo shelf and given a state in Phase R0) and puts its
/// previous position back afterwards. Never calls `/v1/library/sync`.
@Suite(
    "CWA Kobo reading state contract (live local test server)",
    .serialized,
    .enabled(if: ContractEnvironment.isAvailable, "set CWA_CONTRACT_* (scripts/test-contract.sh) and start colophon-cwa-test")
)
struct CWAKoboContractTests {
    @Test func tokenIsStableAndStateRoundTrips() async throws {
        let client = try await ContractContext.shared.client()
        defer { Task { await ContractContext.shared.saveCookies() } }

        // Before 4.0.7 the token page converts the whole library (docs/COMPATIBILITY.md): the
        // client refuses to open it, and there is no token to test the state routes with.
        guard KoboToken.tokenPageIsReadOnly(on: ContractEnvironment.expectedVersion) else {
            do {
                _ = try await client.koboAuthToken()
                Issue.record("the token page was opened")
            } catch KoboSyncError.tokenPageChangesLibrary(let version) {
                #expect(version.agrees(with: ContractEnvironment.expectedVersion))
            }
            return
        }
        let token = try await client.koboAuthToken()
        #expect(token.count == 32)
        #expect(try await client.koboAuthToken() == token, "Create/View returns the existing token, never a new one")

        let books = try await client.listBooks(offset: 0, limit: 500).books
        let emma = try #require(books.first { $0.title == "Emma" })
        let before = try #require(try await client.koboReadingState(token: token, bookUUID: emma.uuid))

        let update = KoboStateUpdate(
            bookUUID: emma.uuid, progressPercent: 12.5, contentSourceProgressPercent: 40,
            location: KoboLocation(value: "kobo.9.4", source: "OEBPS/colophon-contract.xhtml"), status: .reading
        )
        try await client.updateKoboReadingState(token: token, update: update)
        let after = try #require(try await client.koboReadingState(token: token, bookUUID: emma.uuid))
        #expect(after.bookmark.location == update.location)
        #expect(after.bookmark.progressPercent == 12.5)
        #expect(after.bookmark.contentSourceProgressPercent == 40)
        #expect(after.status == .reading)
        if let old = before.priorityTimestamp, let new = after.priorityTimestamp {
            #expect(new >= old, "the server stamps the change so the Kobo picks it up")
        }

        // Put the previous position back.
        if before.hasPosition {
            try await client.updateKoboReadingState(token: token, update: KoboStateUpdate(
                bookUUID: emma.uuid,
                progressPercent: before.bookmark.progressPercent ?? 0,
                contentSourceProgressPercent: before.bookmark.contentSourceProgressPercent ?? 0,
                location: before.bookmark.location,
                status: before.status == .readyToRead ? .reading : before.status
            ))
        }
    }

    @Test func unknownTokenIsRefused() async throws {
        let client = try await ContractContext.shared.client()
        let books = try await client.listBooks(offset: 0, limit: 1).books
        let book = try #require(books.first)
        let unknown = String(repeating: "0", count: 32)
        // CWA allows 3 failed Kobo token checks a minute per address and resets the count only on
        // a successful one. Below 4.0.7 the suite has no token (the page is not opened), so the
        // English and the German run's refusals can meet in one minute and the server answers 429.
        // That is the server refusing too: wait out its window once and ask again.
        do {
            _ = try await client.koboReadingState(token: unknown, bookUUID: book.uuid)
            Issue.record("an unknown token was accepted")
        } catch CWAError.rateLimited(let retryAfter) {
            let wait = min(70, max(1, (retryAfter ?? Date().addingTimeInterval(61)).timeIntervalSinceNow))
            try await Task.sleep(for: .seconds(wait))
            await #expect(throws: KoboSyncError.invalidToken) {
                _ = try await client.koboReadingState(token: unknown, bookUUID: book.uuid)
            }
        } catch {
            #expect(error as? KoboSyncError == .invalidToken)
        }
        await ContractContext.shared.saveCookies()
    }
}
