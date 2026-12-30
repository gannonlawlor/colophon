import Foundation
import Testing
@testable import CWAClient

/// Trust on first use (Phase 7, B4) against `test-server/tls_fixture.py`: HTTPS with a
/// self-signed certificate in front of the local test server, which can switch to a second
/// certificate. scripts/test-contract.sh starts it and sets `CWA_CONTRACT_TLS_URL`.
@Suite(
    "certificate trust (live TLS fixture)",
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["CWA_CONTRACT_TLS_URL"]?.isEmpty == false,
             "scripts/test-contract.sh starts the TLS fixture")
)
struct CWACertificateTrustContractTests {
    let url = ProcessInfo.processInfo.environment["CWA_CONTRACT_TLS_URL"] ?? ""

    func client(_ trust: CertificateTrustStore?) throws -> CWAClient {
        CWAClient(session: CWASession(configuration: try ServerConfiguration(serverURL: url),
                                      transport: URLSessionTransport(trust: trust), credentialProvider: nil))
    }

    func rotate(_ trust: CertificateTrustStore) async throws {
        var request = URLRequest(url: URL(string: url + "/_tls/rotate")!)
        request.httpMethod = "POST"
        let response = try await URLSessionTransport(trust: trust).send(request)
        #expect(response.statusCode == 204)
    }

    @Test func aSelfSignedServerIsAskedAboutOncePinnedAndBlockedWhenItChanges() async throws {
        let store = CertificateTrustStore()

        // 1. First contact: refused, with the certificate to show the user.
        var presented: CertificateInfo?
        do {
            _ = try await client(store).serverVersion()
            Issue.record("an untrusted certificate was accepted")
        } catch CWAError.untrustedCertificate(let info) {
            presented = info
        }
        let first = try #require(presented)
        #expect(first.host == "127.0.0.1")
        #expect(first.sha256.count == 95, "32 bytes as colon-separated hex")
        #expect(first.subject.contains("colophon-tls-fixture"))

        // Without a trust store it is an ordinary certificate failure.
        await #expect(throws: CWAError.self) { _ = try await client(nil).serverVersion() }

        // 2. Trusted: requests and downloads go through.
        store.trust(first)
        #expect(try await client(store).serverVersion().agrees(with: ContractEnvironment.expectedVersion))
        let (response, file) = try await URLSessionTransport(trust: store)
            .download(URLRequest(url: URL(string: url + "/health")!), progress: { _, _ in })
        defer { try? FileManager.default.removeItem(at: file) }
        #expect([200, 404, 503].contains(response.statusCode), "503: CWA 3.1.4's /health always reports degraded; 404: Calibre-Web has none")

        // 3. The server presents another certificate: blocked, both fingerprints reported.
        try await rotate(store)
        do {
            _ = try await client(store).serverVersion()
            Issue.record("a changed certificate was accepted")
        } catch CWAError.certificateChanged(let pinned, let now) {
            #expect(pinned == first)
            #expect(now.sha256 != first.sha256)
            #expect(now.host == first.host && now.port == first.port)
            // 4. Only an explicit decision replaces the pin.
            store.trust(now)
            #expect(try await client(store).serverVersion().agrees(with: ContractEnvironment.expectedVersion))
        }
        try await rotate(store) // back to the first certificate for the next run
    }
}
