import Foundation
import Security
import Synchronization
import Testing
@testable import CWAClient

@Suite("certificate trust on first use")
struct CertificateTrustTests {
    /// A self-signed certificate made for this test only (CN colophon-unit-test; no key kept).
    static let der = Data(base64Encoded: "MIIBjTCCATOgAwIBAgIUbr9ChWUVs8/epSr70ocdTMGHKsAwCgYIKoZIzj0EAwIwHTEbMBkGA1UEAwwSY29sb3Bob24tdW5pdC10ZXN0MB4XDTI2MTIwOTE1MTQ1NFoXDTM2MTIwNjE1MTQ1NFowHTEbMBkGA1UEAwwSY29sb3Bob24tdW5pdC10ZXN0MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEuJ3lzFTxnrCGb0Jvf+UCYzJE/dHwgPvval+0d1NHH4p0f0ze6e+bjOlHrn0w33wDyT9MK+qY66M3UOCh6REx9KNRME8wHQYDVR0OBBYEFLZ1jA2G0XV9t1yCLwHqmgGrqDpVMA8GA1UdEwEB/wQFMAMBAf8wHQYDVR0RBBYwFIISYm9va3MuZXhhbXBsZS50ZXN0MAoGCCqGSM49BAMCA0gAMEUCIQCJco5eihg1k9J8cdWCqo6ynrdGca9ytveEQqx4DM4huAIgKTsaEocgM2Wd1pMcEHirbSZufNhqSEtnQQhAw2wdY1c=")!
    static let fingerprint = "DF:7E:0E:93:3F:38:79:82:DA:C1:55:D1:04:B6:29:D9:F3:81:E3:BE:13:8E:DB:D1:1C:9D:DC:BA:6E:33:AB:79"

    func trust() throws -> SecTrust {
        let certificate = try #require(SecCertificateCreateWithData(nil, Self.der as CFData))
        var trust: SecTrust?
        #expect(SecTrustCreateWithCertificates(certificate, SecPolicyCreateSSL(true, "books.example.test" as CFString), &trust) == errSecSuccess)
        return try #require(trust)
    }

    @Test func anUntrustedCertificateIsShownThenPinnedPerAddress() throws {
        let saved = Saved()
        let store = CertificateTrustStore(persist: { saved.pins = $0 })
        let first = store.decide(try trust(), host: "books.example.test", port: 8443)
        guard case .unknown(let info) = first else {
            Issue.record("expected unknown, got \(first)")
            return
        }
        #expect(info.sha256 == Self.fingerprint, "the same form openssl prints")
        #expect(info.subject == "colophon-unit-test")
        #expect(store.error(for: URL(string: "https://books.example.test:8443/health")) == .untrustedCertificate(info))

        store.trust(info)
        #expect(saved.pins.map(\.certificate) == [info])
        #expect(store.decide(try trust(), host: "books.example.test", port: 8443) == .pinned)
        #expect(store.lastRefusal(host: "books.example.test", port: 8443) == nil)
        // Another address of the same host is asked about separately.
        guard case .unknown = store.decide(try trust(), host: "books.example.test", port: 443) else {
            Issue.record("a pin applies to one address")
            return
        }
    }

    @Test func aChangedCertificateIsRefusedWithBothFingerprints() throws {
        let old = CertificateInfo(host: "books.example.test", port: 443, sha256: "AA:BB", subject: "old")
        let store = CertificateTrustStore(pins: [CertificatePin(certificate: old, trustedAt: .now)])
        let decision = store.decide(try trust(), host: "books.example.test", port: 443)
        guard case .changed(let pinned, let presented) = decision else {
            Issue.record("expected changed, got \(decision)")
            return
        }
        #expect(pinned == old)
        #expect(presented.sha256 == Self.fingerprint)
        #expect(!decision.accepts)
        #expect(store.error(for: URL(string: "https://books.example.test/x")) == .certificateChanged(pinned: old, presented: presented))
        store.forget(host: "books.example.test", port: 443)
        #expect(store.pin(host: "books.example.test", port: 443) == nil)
    }

    @Test func pinsSurviveInUserDefaults() throws {
        let defaults = try #require(UserDefaults(suiteName: "colophon.tests.\(UUID().uuidString)"))
        let info = CertificateInfo(host: "nas.local", port: 8083, sha256: Self.fingerprint, subject: "nas")
        CertificateTrustStore.persisted(in: defaults).trust(info)
        #expect(CertificateTrustStore.persisted(in: defaults).pin(host: "NAS.local", port: 8083)?.certificate == info)
    }

    @Test func theAddressProbeNamesCertificateAndPlainHTTPRefusals() {
        let info = CertificateInfo(host: "nas.local", port: 443, sha256: "AB", subject: "nas")
        #expect(AddressProbe.problem(for: CWAError.untrustedCertificate(info)) == .untrustedCertificate(info))
        #expect(AddressProbe.problem(for: CWAError.certificateChanged(pinned: info, presented: info))
                == .certificateChanged(pinned: info, presented: info))
        #expect(AddressProbe.problem(for: URLError(.appTransportSecurityRequiresSecureConnection)) == .plainHTTPNotAllowed)
        #expect(AddressProbe.problem(for: URLError(.serverCertificateUntrusted)) == .tls(URLError(.serverCertificateUntrusted).localizedDescription))
    }

    @Test func forgettingAProfilesAddressesAsksAgainAndKeepsOtherPins() throws {
        let defaults = try #require(UserDefaults(suiteName: "colophon.tests.\(UUID().uuidString)"))
        let store = CertificateTrustStore.persisted(in: defaults)
        let presented = try #require(CertificateTrustStore.info(of: try trust(), host: "books.example.test", port: 443))
        store.trust(presented)
        store.trust(CertificateInfo(host: "nas.local", port: 8083, sha256: "AB", subject: "nas"))
        store.trust(CertificateInfo(host: "other.example.test", port: 443, sha256: "CD", subject: "other"))
        #expect(store.decide(try trust(), host: "books.example.test", port: 443) == .pinned)

        store.forget(addresses: [URL(string: "https://BOOKS.example.test/cwa")!, URL(string: "https://nas.local:8083")!,
                                 URL(string: "/relative")!])
        // Signing in again to the same self-signed server shows the certificate and asks.
        #expect(store.decide(try trust(), host: "books.example.test", port: 443) == .unknown(presented))
        #expect(store.pin(host: "nas.local", port: 8083) == nil)
        // Pins of addresses that were not signed out stay, and a changed certificate is still refused.
        #expect(store.pin(host: "other.example.test", port: 443) != nil)
        guard case .changed = store.decide(try trust(), host: "other.example.test", port: 443) else {
            Issue.record("a changed certificate must still be refused")
            return
        }
        // Gone from the shared defaults too (the share extension and background uploads read them).
        let reloaded = CertificateTrustStore.persisted(in: defaults)
        #expect(reloaded.allPins.map(\.certificate.key) == ["other.example.test:443"])
    }

    @Test func forgettingAllButTheProfilesAddressesKeepsTheirTrust() throws {
        let defaults = try #require(UserDefaults(suiteName: "colophon.tests.\(UUID().uuidString)"))
        let store = CertificateTrustStore.persisted(in: defaults)
        store.trust(CertificateInfo(host: "books.example.test", port: 443, sha256: "AA", subject: "books"))
        store.trust(CertificateInfo(host: "given-up.example.test", port: 443, sha256: "BB", subject: "given up"))
        store.forgetAll(except: [URL(string: "https://Books.example.test/cwa")!])
        #expect(CertificateTrustStore.persisted(in: defaults).allPins.map(\.certificate.key) == ["books.example.test:443"])
        guard case .changed = store.decide(try trust(), host: "books.example.test", port: 443) else {
            Issue.record("a changed certificate must still be refused for a kept address")
            return
        }
        store.forgetAll()
        #expect(CertificateTrustStore.persisted(in: defaults).allPins.isEmpty)
    }

    @Test func forgettingNothingWritesNothing() {
        let writes = Mutex(0)
        let store = CertificateTrustStore(pins: [CertificatePin(certificate: CertificateInfo(host: "a.test", port: 443, sha256: "AA", subject: "a"),
                                                                trustedAt: Date())],
                                          persist: { _ in writes.withLock { $0 += 1 } })
        store.forgetAll(except: [URL(string: "https://a.test")!])
        #expect(writes.withLock { $0 } == 0)
        #expect(store.allPins.count == 1)
    }

    @Test func addressKeysUseTheSchemesPort() {
        #expect(CertificateTrustStore.key(for: URL(string: "https://Books.example.test/x")!) == "books.example.test:443")
        #expect(CertificateTrustStore.key(for: URL(string: "http://nas.local/cwa")!) == "nas.local:80")
        #expect(CertificateTrustStore.key(for: URL(string: "https://nas.local:8443")!) == "nas.local:8443")
        #expect(CertificateTrustStore.key(for: URL(string: "/relative")!) == nil)
    }

    final class Saved: @unchecked Sendable {
        var pins: [CertificatePin] = []
    }
}
