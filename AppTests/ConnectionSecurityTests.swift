import CWAClient
import Foundation
import Testing
@testable import Colophon

/// Phase 7 B4: plain HTTP only with the user's acceptance, and certificates trusted on first use.
@MainActor
@Suite("connection security")
struct ConnectionSecurityTests {
    let defaults = UserDefaults(suiteName: "colophon.tests.\(UUID().uuidString)")!

    @Test func plainHTTPToAnotherMachineNeedsTheUsersAcceptance() throws {
        #expect(ServerAddress.isPlainHTTPToAnotherMachine("http://192.168.1.20:8083"))
        #expect(ServerAddress.isPlainHTTPToAnotherMachine("http://books.tail1234.ts.net"))
        #expect(!ServerAddress.isPlainHTTPToAnotherMachine("books.tail1234.ts.net"), "no scheme means https")
        #expect(!ServerAddress.isPlainHTTPToAnotherMachine("https://books.example.test"))
        #expect(!ServerAddress.isPlainHTTPToAnotherMachine("http://127.0.0.1:18083"), "this device")
        #expect(!ServerAddress.isPlainHTTPToAnotherMachine("http://localhost:18083"))

        let typed = ServerAddress(url: "http://nas.local:8083", plainHTTPAcknowledged: false)
        #expect(!typed.isAllowed)
        #expect(ServerAddress(url: "http://nas.local:8083", plainHTTPAcknowledged: true).isAllowed)

        // Stored by an earlier build: the user chose it then.
        let legacy = Data(#"{"id":"6F1C4A3E-55B2-4D8C-9B71-2A0C9E1D4F10","url":"http://nas.local:8083","label":"","headers":[]}"#.utf8)
        #expect(try JSONDecoder().decode(ServerAddress.self, from: legacy).isAllowed)
        let again = try JSONDecoder().decode(ServerAddress.self, from: try JSONEncoder().encode(typed))
        #expect(again == typed)
    }

    @Test func theConnectionScreenWaitsForTheAcceptance() {
        let model = ConnectionViewModel()
        model.serverURL = "http://192.168.1.20:8083"
        model.username = "editor"
        model.password = "secret"
        #expect(!model.canSubmit)
        model.plainHTTPAccepted = true
        #expect(model.canSubmit)
        #expect(model.primaryAddress.plainHTTPAcknowledged)
        model.serverURL = "http://127.0.0.1:18083"
        model.plainHTTPAccepted = false
        #expect(model.canSubmit, "loopback never leaves the device")
    }

    @Test func anAddressWithoutTheAcceptanceIsNeverUsed() async throws {
        let transport = MultiHostTransport()
        let coordinator = ConnectionCoordinator(
            transport: transport, rateLimiter: LoginRateLimiter(limits: .init(perMinute: 10, perDay: 10)),
            credentials: StaticCredentialProvider(Credentials(username: "editor", password: "secret")),
            sharedDefaults: defaults, probeTimeout: 1
        )
        coordinator.expectedVersion = { .tested }
        coordinator.knownBooks = { [1: "u1", 2: "u2", 3: "u3"] }
        let primary = ServerAddress(url: "https://primary.test")
        let plain = ServerAddress(url: "http://lan.test", plainHTTPAcknowledged: false)
        transport.down = ["primary.test"]
        _ = try coordinator.makeEndpoint(for: StoredAccount(addresses: [primary, plain], username: "editor", password: "secret",
                                                            verifiedAddressIDs: [primary.id, plain.id]))
        await coordinator.evaluate()
        #expect(coordinator.activeAddress != plain)
        #expect(coordinator.statuses[plain.id] == .unusable(.plainHTTPNotAllowed))
        #expect(!transport.requestHosts.contains("lan.test"), "not even a sign-in was sent there")
    }

    @Test func certificateDecisionsAreOfferedFromTheTest() {
        let info = CertificateInfo(host: "nas.local", port: 8443, sha256: "AB:CD", subject: "nas")
        let first = AddressDiagnosis.report(
            address: "https://nas.local:8443",
            probe: AddressProbeResult(answered: false, version: nil, problem: .untrustedCertificate(info), latency: 0),
            rootProbe: nil, signIn: nil)
        #expect(first.lines.map(\.title) == ["Certificate not trusted yet"])
        #expect(first.lines.first?.detail?.contains("AB:CD") == true, "the fingerprint is shown before trusting")
        #expect(first.certificate == .firstUse(info))

        let presented = CertificateInfo(host: "nas.local", port: 8443, sha256: "EF:01", subject: "nas")
        let changed = AddressDiagnosis.report(
            address: "https://nas.local:8443",
            probe: AddressProbeResult(answered: false, version: nil, problem: .certificateChanged(pinned: info, presented: presented), latency: 0),
            rootProbe: nil, signIn: nil)
        #expect(changed.lines.first?.title == "Certificate changed")
        #expect(changed.lines.first?.detail?.contains("AB:CD") == true && changed.lines.first?.detail?.contains("EF:01") == true)
        #expect(changed.certificate?.presented == presented)
        #expect(!changed.isUsable)
        #expect(AddressEditorSheetNotes.note(.certificateChanged(pinned: info, presented: presented)) == "Certificate changed: not used until you decide")
    }
}

/// The address list's status notes.
enum AddressEditorSheetNotes {
    static func note(_ problem: AddressProbeResult.Problem) -> String? {
        AddressRow.note(for: .unusable(problem))
    }
}
