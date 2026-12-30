import Foundation
import Testing
@testable import CWAClient

/// The capability probes (`probeCapabilities`, API_NOTES §14) against the live local test server
/// (CWA 4.0.8), as the editor and the admin: what 4.0.8 offers, and that the probes only read,
/// on the cached sessions, without signing in.
@Suite(
    "CWA capability probes (live local test server)",
    .serialized,
    .enabled(if: ContractEnvironment.isAvailable, "set CWA_CONTRACT_* (scripts/test-contract.sh) and start colophon-cwa-test")
)
struct CWACapabilityContractTests {
    /// Signs in only when the cached session is gone (the usual contract-suite rule), then probes
    /// and returns what was found and the requests the probes sent.
    func probe(_ context: ContractContext) async throws -> (ServerCapabilities, [String]) {
        let client = try await context.client()
        let info = try await client.serverInfo()
        let sample = try await client.listBooks(offset: 0, limit: 1).books.first?.uuid
        let before = context.log.all.count
        let found = try await client.probeCapabilities(version: info.version, permissions: info.permissions, sampleBookUUID: sample)
        let sent = Array(context.log.all.dropFirst(before))
        await context.saveCookies()
        #expect(found.version?.agrees(with: ContractEnvironment.expectedVersion) == true)
        #expect(found.isComplete, "every probe got a definite answer: \(found)")
        #expect(!sent.contains { $0.hasPrefix("POST") }, "the probes send no POST: \(sent)")
        #expect(!sent.contains { $0.hasSuffix("/login") }, "the probes do not sign in: \(sent)")
        #expect(Set(sent.map { String($0.split(separator: " ")[0]) }).isSubset(of: ["GET", "OPTIONS"]), "\(sent)")
        return (found, sent)
    }

    @Test func editorSeesWhatCWA408Offers() async throws {
        let (found, sent) = try await probe(ContractContext.shared)
        #expect(found.singleFieldEdits == true)
        #expect(found.toggleRoutes == !ContractEnvironment.usesJSONAPI, "CWA 5 sets the two states instead")
        #expect(found.formatUploads == (ContractEnvironment.usesJSONAPI ? false : nil))
        #expect(found.opdsFeeds == true)
        #expect(found.magicShelves == (ContractEnvironment.expectedVersion.product != .calibreWeb), "Calibre-Web has no magic shelves")
        #expect(found.bookDetailsRoute == !ContractEnvironment.usesJSONAPI, "details are read by id through the API")
        #expect(found.koboSync == true, "Kobo sync is on server-wide on the test server")
        #expect(found.metadataProviders == true, "IBDb and Kobo are searchable on the test server")
        #expect(found.uploads == true, "the editor has the upload role")
        #expect(found.cwaAdminRoutes == nil, "admin routes are probed for admins only")
        #expect(!sent.contains { $0.contains("/duplicates/") }, "\(sent)")
        if ContractEnvironment.usesJSONAPI {
            #expect(!sent.contains { $0.contains("/ajax/") }, "\(sent)")
            return
        }
        #expect(sent.contains("OPTIONS /ajax/editbooks/title") && sent.contains("OPTIONS /ajax/toggleread/0"), "\(sent)")
    }

    @Test(.enabled(if: ContractEnvironment.hasAdmin, "set CWA_CONTRACT_ADMIN_* (scripts/test-contract.sh)"))
    func adminSeesWhatCWA408Offers() async throws {
        let (found, _) = try await probe(ContractContext.admin)
        #expect(found.singleFieldEdits == true && found.toggleRoutes == !ContractEnvironment.usesJSONAPI)
        #expect(found.opdsFeeds == true && found.bookDetailsRoute == !ContractEnvironment.usesJSONAPI)
        #expect(found.koboSync == true && found.metadataProviders == true && found.uploads == true)
        #expect(found.magicShelves == (ContractEnvironment.expectedVersion.product != .calibreWeb) && found.cwaAdminRoutes == (ContractEnvironment.expectedVersion.product != .calibreWeb))
    }

    /// The facts the probes rest on, observed directly: a GET cannot tell a POST-only route from
    /// a missing one (the catch-all route answers both with the library page); OPTIONS can, and
    /// a missing two-segment read route redirects to the same path with a trailing slash.
    @Test(.enabled(if: !ContractEnvironment.usesJSONAPI, "CWA 5 has no such routes and is not probed for them"))
    func theServerAnswersAsTheProbesAssume() async throws {
        let context = ContractContext.shared
        let client = try await context.client()
        let session = client.session

        if ContractEnvironment.expectedVersion.product == .calibreWeb {
            // Calibre-Web has no catch-all route: a GET says plainly what exists.
            #expect(try await client.probeRead(HTTPRequest(path: "/ajax/editbooks/title", expects: .html)) == .present, "405")
            #expect(try await client.probeRead(HTTPRequest(path: "/ajax/colophonmissing/0", expects: .html)) == .absent, "404")
        } else {
            let getPostOnly = try await session.send(HTTPRequest(path: "/ajax/editbooks/title", expects: .html))
            let getMissing = try await session.send(HTTPRequest(path: "/ajax/colophonmissing/0", expects: .html))
            #expect(getPostOnly.statusCode == 200 && getMissing.statusCode == 200, "a GET is answered by the catch-all route")
        }

        for path in ["/ajax/editbooks/title", "/ajax/editbooks/series_index", "/ajax/toggleread/0", "/ajax/togglearchived/0"] {
            let answer = try await session.send(HTTPRequest(method: .options, path: path, expects: .any, replaysAfterRelogin: true))
            #expect(CWAClient.outcome(ofOptions: answer) == .present, "\(path): Allow \(answer.header("allow") ?? "none")")
        }
        #expect(try await client.probePostRoute("/ajax/colophonmissing/0") == .absent)

        for path in ["/opds/colophonmissing", "/duplicates/colophonmissing", "/metadata/colophonmissing"] {
            // A redirect to the trailing-slash path, or a 404 (NextGen's `/opds`).
            let expecting: HTTPRequest.Expectation = path.hasPrefix("/opds") ? .xml : .json
            #expect(try await client.probeRead(HTTPRequest(path: path, expects: expecting)) == .absent, "\(path)")
        }
        // The suite's own sign-in, when this test is the first to use a fresh server (a matrix run), is not a probe.
        #expect(!context.log.all.contains { $0.hasPrefix("POST") && !$0.hasSuffix("/login") })
        await context.saveCookies()
    }
}
