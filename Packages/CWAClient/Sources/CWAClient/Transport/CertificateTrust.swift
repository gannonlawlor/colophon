import CryptoKit
import Foundation
import Security

/// A server certificate as the user sees it when deciding whether to trust it.
public struct CertificateInfo: Sendable, Equatable, Hashable, Codable {
    public var host: String
    public var port: Int
    /// SHA-256 of the leaf certificate (DER), upper-case hex in pairs separated by colons, as
    /// browsers and `openssl x509 -fingerprint -sha256` show it.
    public var sha256: String
    /// The certificate's subject summary (usually its common name).
    public var subject: String

    public init(host: String, port: Int, sha256: String, subject: String) {
        self.host = host
        self.port = port
        self.sha256 = sha256
        self.subject = subject
    }

    /// `host:port`, the key a pin is stored under (one per address).
    public var key: String { CertificateTrustStore.key(host: host, port: port) }

    public static func fingerprint(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02X", $0) }.joined(separator: ":")
    }
}

/// A certificate the user chose to trust for one address (trust on first use).
public struct CertificatePin: Sendable, Equatable, Codable {
    public var certificate: CertificateInfo
    public var trustedAt: Date

    public init(certificate: CertificateInfo, trustedAt: Date) {
        self.certificate = certificate
        self.trustedAt = trustedAt
    }
}

/// Trust on first use for servers whose certificate the system does not trust (self-signed, a
/// private CA), per address (`host:port`).
///
/// - A certificate the system trusts is accepted as usual (a public certificate is renewed every
///   few months; pinning it would block every renewal). A pin is not consulted for it.
/// - An untrusted certificate is accepted only when its SHA-256 matches the pin for that address.
/// - Without a pin the connection is refused and the certificate is remembered as
///   `.unknown`, so the app can show its fingerprint and ask.
/// - With a different pin the connection is refused as `.changed`: the app blocks and warns, and
///   only an explicit choice replaces the pin.
public final class CertificateTrustStore: @unchecked Sendable {
    public enum Decision: Sendable, Equatable {
        case systemTrusted
        case pinned
        case unknown(CertificateInfo)
        case changed(pinned: CertificateInfo, presented: CertificateInfo)

        public var accepts: Bool {
            switch self {
            case .systemTrusted, .pinned: true
            case .unknown, .changed: false
            }
        }
    }

    private let lock = NSLock()
    private var pins: [String: CertificatePin]
    private var refusals: [String: Decision] = [:]
    private let persist: @Sendable ([CertificatePin]) -> Void
    private let now: @Sendable () -> Date

    public init(pins: [CertificatePin] = [], now: @escaping @Sendable () -> Date = Date.init,
                persist: @escaping @Sendable ([CertificatePin]) -> Void = { _ in }) {
        self.pins = Dictionary(pins.map { ($0.certificate.key, $0) }, uniquingKeysWith: { _, last in last })
        self.persist = persist
        self.now = now
    }

    /// A store kept as JSON in user defaults (the App Group's, so the share extension and the
    /// background upload session use the same pins).
    public static func persisted(in defaults: UserDefaults, key: String = "tls.pins") -> CertificateTrustStore {
        let pins = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([CertificatePin].self, from: $0) } ?? []
        nonisolated(unsafe) let defaults = defaults
        return CertificateTrustStore(pins: pins, persist: { pins in
            defaults.set(try? JSONEncoder().encode(pins), forKey: key)
        })
    }

    public static func key(host: String, port: Int) -> String { "\(host.lowercased()):\(port)" }

    public func pin(host: String, port: Int) -> CertificatePin? {
        lock.withLock { pins[Self.key(host: host, port: port)] }
    }

    public var allPins: [CertificatePin] {
        lock.withLock { pins.values.sorted { $0.certificate.key < $1.certificate.key } }
    }

    /// Trusts `certificate` for its address (replacing a previous pin: the caller has asked).
    public func trust(_ certificate: CertificateInfo) {
        let all: [CertificatePin] = lock.withLock {
            pins[certificate.key] = CertificatePin(certificate: certificate, trustedAt: now())
            refusals[certificate.key] = nil
            return Array(pins.values)
        }
        persist(all)
    }

    public func forget(host: String, port: Int) {
        let all: [CertificatePin] = lock.withLock {
            pins[Self.key(host: host, port: port)] = nil
            refusals[Self.key(host: host, port: port)] = nil
            return Array(pins.values)
        }
        persist(all)
    }

    /// Forgets the pins (and remembered refusals) of these addresses, in one write. Ports
    /// default to the scheme's (443 for https, 80 for http), as `error(for:)` does. Used at
    /// sign-out for every address of the profile being signed out: the next connection to that
    /// address then shows its certificate and asks again (trust on first use is kept), and no
    /// host name stays on the device.
    public func forget(addresses: [URL]) {
        let keys = Set(addresses.compactMap(Self.key(for:)))
        guard !keys.isEmpty else { return }
        let all: [CertificatePin] = lock.withLock {
            for key in keys {
                pins[key] = nil
                refusals[key] = nil
            }
            return Array(pins.values)
        }
        persist(all)
    }

    /// Forgets every pin and remembered refusal except those of `addresses`, in one write (none
    /// when nothing changes). Used when a profile is stored (pins trusted for addresses tried and
    /// given up during sign-in go) and at launch without a profile (`addresses` empty: a sign-in
    /// that was abandoned leaves nothing behind). Kept pins are untouched, so a changed
    /// certificate is still refused for them.
    public func forgetAll(except addresses: [URL] = []) {
        let keep = Set(addresses.compactMap(Self.key(for:)))
        let all: [CertificatePin]? = lock.withLock {
            let before = pins.count
            pins = pins.filter { keep.contains($0.key) }
            refusals = refusals.filter { keep.contains($0.key) }
            return pins.count == before ? nil : Array(pins.values)
        }
        if let all { persist(all) }
    }

    /// The `host:port` key for an address, `nil` without a host.
    public static func key(for url: URL) -> String? {
        guard let host = url.host(), !host.isEmpty else { return nil }
        let port = url.port ?? (url.scheme?.lowercased() == "http" ? 80 : 443)
        return key(host: host, port: port)
    }

    /// Why the last connection to the address was refused, if it was refused for its certificate.
    public func lastRefusal(host: String, port: Int) -> Decision? {
        lock.withLock { refusals[Self.key(host: host, port: port)] }
    }

    /// Decides a server-trust challenge (and remembers a refusal for `lastRefusal`).
    public func decide(_ trust: SecTrust, host: String, port: Int) -> Decision {
        let key = Self.key(host: host, port: port)
        if SecTrustEvaluateWithError(trust, nil) {
            lock.withLock { refusals[key] = nil }
            return .systemTrusted
        }
        guard let presented = Self.info(of: trust, host: host, port: port) else {
            return .unknown(CertificateInfo(host: host, port: port, sha256: "", subject: ""))
        }
        let decision: Decision
        if let pin = self.pin(host: host, port: port) {
            decision = pin.certificate.sha256 == presented.sha256 ? .pinned : .changed(pinned: pin.certificate, presented: presented)
        } else {
            decision = .unknown(presented)
        }
        lock.withLock { refusals[key] = decision.accepts ? nil : decision }
        return decision
    }

    /// Handles a `URLSession` (or `WKWebView`) authentication challenge: server trust per the
    /// rules above; anything else gets the default handling.
    public func handle(_ challenge: URLAuthenticationChallenge) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust
        else { return (.performDefaultHandling, nil) }
        switch decide(trust, host: challenge.protectionSpace.host, port: challenge.protectionSpace.port) {
        case .systemTrusted: return (.performDefaultHandling, nil)
        case .pinned: return (.useCredential, URLCredential(trust: trust))
        // The system's own evaluation then fails the request with a certificate error, which the
        // transport turns into `error(for:)` (a cancelled challenge would look like cancellation).
        case .unknown, .changed: return (.performDefaultHandling, nil)
        }
    }

    static func info(of trust: SecTrust, host: String, port: Int) -> CertificateInfo? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else { return nil }
        let data = SecCertificateCopyData(leaf) as Data
        let subject = (SecCertificateCopySubjectSummary(leaf) as String?) ?? ""
        return CertificateInfo(host: host, port: port, sha256: CertificateInfo.fingerprint(of: data), subject: subject)
    }

    /// The error a refused certificate surfaces as (after a certificate error for `url`).
    public func error(for url: URL?) -> CWAError? {
        guard let url, let host = url.host() else { return nil }
        let port = url.port ?? (url.scheme == "https" ? 443 : 80)
        switch lastRefusal(host: host, port: port) {
        case .unknown(let info)?: return .untrustedCertificate(info)
        case .changed(let pinned, let presented)?: return .certificateChanged(pinned: pinned, presented: presented)
        default: return nil
        }
    }
}
