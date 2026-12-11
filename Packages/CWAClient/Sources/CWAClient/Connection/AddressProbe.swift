import Foundation

/// What a quick, unauthenticated look at one address found (`GET /health`, no cookies).
public struct AddressProbeResult: Sendable, Equatable {
    /// Why an address cannot be used as it is.
    public enum Problem: Sendable, Equatable {
        /// The name did not resolve (DNS, or a Tailscale name while Tailscale is off).
        case nameNotFound
        /// Nothing answered: no route, refused, or timed out.
        case noAnswer(String)
        /// The device has no network.
        case offline
        /// The TLS handshake failed (untrusted, expired or mismatched certificate).
        case tls(String)
        /// A certificate the system does not trust and the user has not trusted for this address
        /// (trust on first use asks).
        case untrustedCertificate(CertificateInfo)
        /// The certificate differs from the one trusted for this address.
        case certificateChanged(pinned: CertificateInfo, presented: CertificateInfo)
        /// Plain HTTP the user has not accepted for this address (the app refuses it before sending
        /// anything), or, should the system ever refuse it, App Transport Security.
        case plainHTTPNotAllowed
        /// Something in front of the server redirected to another host (a sign-in gateway).
        case redirectedElsewhere(host: String)
        /// A gateway or proxy wants credentials first (401/403 before CWA).
        case gatewayRefused(status: Int)
        /// The address answers, but not with Calibre-Web-Automated at this path.
        case notCWA(String)
    }

    /// The address answered at all (any HTTP status): the network path works.
    public var answered: Bool
    /// The CWA version, when `/health` was CWA's.
    public var version: ServerVersion?
    public var problem: Problem?
    /// Time to the answer.
    public var latency: TimeInterval

    public init(answered: Bool, version: ServerVersion?, problem: Problem?, latency: TimeInterval) {
        self.answered = answered
        self.version = version
        self.problem = problem
        self.latency = latency
    }

    /// Usable for failover: CWA answered at this address.
    public var isUsable: Bool { version != nil && problem == nil }
}

public enum AddressProbe {
    /// Quick enough to try every address on a network change.
    public static let defaultTimeout: TimeInterval = 4

    /// Probes `configuration` through `transport` (the shared one: its TLS trust applies).
    public static func run(_ configuration: ServerConfiguration, transport: any HTTPTransport,
                           timeout: TimeInterval = defaultTimeout,
                           now: @Sendable () -> Date = Date.init) async -> AddressProbeResult {
        var request = RequestBuilder(configuration: configuration)
            .urlRequest(for: HTTPRequest(path: "/health", auth: .anonymous, expects: .any, timeout: timeout))
        request.timeoutInterval = timeout
        let start = now()
        do {
            let response = try await transport.send(request)
            return classify(response, configuration: configuration, latency: now().timeIntervalSince(start))
        } catch {
            return AddressProbeResult(answered: false, version: nil, problem: problem(for: error),
                                      latency: now().timeIntervalSince(start))
        }
    }

    /// The answer's meaning (pure; unit-tested).
    public static func classify(_ response: HTTPResponse, configuration: ServerConfiguration,
                                latency: TimeInterval) -> AddressProbeResult {
        func result(_ version: ServerVersion?, _ problem: AddressProbeResult.Problem?) -> AddressProbeResult {
            AddressProbeResult(answered: true, version: version, problem: problem, latency: latency)
        }
        if response.isRedirect {
            let location = response.header("location") ?? ""
            if let url = URL(string: location), let host = url.host(), host.lowercased() != configuration.baseURL.host()?.lowercased() {
                return result(nil, .redirectedElsewhere(host: host))
            }
            return result(nil, .notCWA("redirected to \(location)"))
        }
        switch response.statusCode {
        case 200...299, 503:
            // 503 with CWA's status JSON is a "degraded" CWA, still CWA (3.1.4 always says so; see
            // ResponseClassifier). Any other 503 is not.
            if let raw = try? HealthParser().parse(response.body), let version = ServerVersion(raw) {
                return result(version, nil)
            }
            if response.statusCode == 503 { return result(nil, .notCWA("HTTP 503")) }
            return result(nil, .notCWA("no CWA status at \(configuration.pathPrefix.isEmpty ? "/" : configuration.pathPrefix)/health"))
        case 401, 403, 407:
            return result(nil, .gatewayRefused(status: response.statusCode))
        case 404:
            return result(nil, .notCWA("nothing at \(configuration.pathPrefix)/health (wrong path?)"))
        default:
            return result(nil, .notCWA("HTTP \(response.statusCode)"))
        }
    }

    static func problem(for error: any Error) -> AddressProbeResult.Problem {
        switch error {
        case CWAError.untrustedCertificate(let info): return .untrustedCertificate(info)
        case CWAError.certificateChanged(let pinned, let presented): return .certificateChanged(pinned: pinned, presented: presented)
        default: break
        }
        let code: Int
        let description: String
        if let error = error as? URLError {
            code = error.errorCode
            description = error.localizedDescription
        } else if case CWAError.network(let failure) = error {
            code = failure.code
            description = failure.description
        } else {
            return .noAnswer(error.localizedDescription)
        }
        switch URLError.Code(rawValue: code) {
        case .cannotFindHost, .dnsLookupFailed:
            return .nameNotFound
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
            return .offline
        case .appTransportSecurityRequiresSecureConnection:
            return .plainHTTPNotAllowed
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
             .clientCertificateRequired:
            return .tls(description)
        default:
            return .noAnswer(description)
        }
    }
}
