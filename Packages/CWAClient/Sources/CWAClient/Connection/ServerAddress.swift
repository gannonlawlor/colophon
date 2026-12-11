import Foundation

/// One way to reach a server: a URL with its own headers (a gateway in front of one address but
/// not another) and a label for the user ("Tailscale", "Home Wi-Fi").
///
/// A profile keeps an ordered list. The first address that answers is used, so the list reads
/// as a preference: put the address that works best first.
public struct ServerAddress: Sendable, Hashable, Codable, Identifiable {
    public var id: UUID
    public var url: String
    public var label: String
    public var headers: [CustomHeader]
    /// The user accepted that this address uses plain HTTP (password, session and books travel
    /// unencrypted). Required for `http://` to anything but this device (Phase 7, B4); addresses
    /// stored before the rule count as accepted (the user chose them).
    public var plainHTTPAcknowledged: Bool
    /// Origins (`https://auth.example.com:8443`) of a sign-in gateway's pages on another host whose
    /// certificate the user trusted while signing in through this address (a private CA in front
    /// of Authelia, for example). Their pins belong to this address: they are kept while the address
    /// is in the profile and go with it, like the address's own.
    public var signInHosts: [String]

    public init(id: UUID = UUID(), url: String, label: String = "", headers: [CustomHeader] = [],
                plainHTTPAcknowledged: Bool = true, signInHosts: [String] = []) {
        self.id = id
        self.url = url
        self.label = label
        self.headers = headers
        self.plainHTTPAcknowledged = plainHTTPAcknowledged
        self.signInHosts = signInHosts
    }

    private enum CodingKeys: String, CodingKey {
        case id, url, label, headers, plainHTTPAcknowledged, signInHosts
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        url = try container.decode(String.self, forKey: .url)
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
        headers = try container.decodeIfPresent([CustomHeader].self, forKey: .headers) ?? []
        plainHTTPAcknowledged = try container.decodeIfPresent(Bool.self, forKey: .plainHTTPAcknowledged) ?? true
        signInHosts = try container.decodeIfPresent([String].self, forKey: .signInHosts) ?? []
    }

    /// Every URL whose certificate pin belongs to this address: the address and its gateway's
    /// sign-in hosts.
    public var certificateURLs: [URL] {
        ([url] + signInHosts).compactMap { URL(string: $0) }
    }

    /// Adds sign-in hosts (as origins) not already the address's own host or listed.
    public mutating func rememberSignInHosts(_ urls: [URL]) {
        let own = URL(string: url).flatMap(CertificateTrustStore.key(for:))
        for url in urls {
            guard let key = CertificateTrustStore.key(for: url), key != own,
                  let scheme = url.scheme?.lowercased(), let host = url.host() else { continue }
            let origin = url.port.map { "\(scheme)://\(host):\($0)" } ?? "\(scheme)://\(host)"
            if !signInHosts.contains(where: { URL(string: $0).flatMap(CertificateTrustStore.key(for:)) == key }) {
                signInHosts.append(origin)
            }
        }
    }

    /// `http://` to another machine: needs `plainHTTPAcknowledged`. Loopback never leaves the device.
    public var isPlainHTTPToAnotherMachine: Bool {
        Self.isPlainHTTPToAnotherMachine(url)
    }

    public static func isPlainHTTPToAnotherMachine(_ url: String) -> Bool {
        guard let normalised = try? ServerConfiguration.normalise(url), normalised.scheme == "http" else { return false }
        let host = (normalised.host() ?? "").lowercased()
        return !(host == "localhost" || host == "::1" || host == "[::1]" || host.hasPrefix("127."))
    }

    /// Usable as configured: not plain HTTP to another machine without the user's acceptance.
    public var isAllowed: Bool { !isPlainHTTPToAnotherMachine || plainHTTPAcknowledged }

    /// The label, or the host when there is none.
    public var displayName: String {
        let trimmed = label.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { return trimmed }
        return (try? ServerConfiguration.normalise(url))?.host() ?? url
    }

    /// The request configuration for this address (normalised URL, its headers, the fixed User-Agent).
    public func configuration(userAgent: String = ServerConfiguration.defaultUserAgent) throws -> ServerConfiguration {
        try ServerConfiguration(serverURL: url, customHeaders: headers, userAgent: userAgent)
    }
}

/// Which address a session uses now. Shared between the session (any thread) and whoever chooses
/// the address (the app's connection coordinator); every request reads it once.
public final class ServerEndpoint: @unchecked Sendable {
    private let lock = NSLock()
    private var current: ServerConfiguration
    private var addressID: UUID?
    private var count = 0

    public init(_ configuration: ServerConfiguration, addressID: UUID? = nil) {
        current = configuration
        self.addressID = addressID
    }

    /// The configuration of the active address.
    public var configuration: ServerConfiguration { lock.withLock { current } }
    /// The active address, when the endpoint was made from a profile's list.
    public var activeAddressID: UUID? { lock.withLock { addressID } }
    /// Changes on every switch (the session drops its CSRF token, which belongs to the old host).
    public var generation: Int { lock.withLock { count } }

    /// Sends the following requests to `configuration`. Returns false when it already was the active one.
    @discardableResult
    public func activate(_ configuration: ServerConfiguration, addressID: UUID?) -> Bool {
        lock.withLock {
            guard configuration != current || addressID != self.addressID else { return false }
            current = configuration
            self.addressID = addressID
            count += 1
            return true
        }
    }
}
