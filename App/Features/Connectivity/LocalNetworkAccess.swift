import Foundation
import Network

/// iOS's Local Network privilege (Settings → Privacy & Security → Local Network): without it,
/// connections to a server on the Wi-Fi or Ethernet network fail.
///
/// URLSession does not report a denied privilege as such: the failure looks like any other
/// connection failure, and Apple documents no URLSession error for it. Apple's documented check
/// (TN3179, "Check for local network access") is a TCP connection with `NWConnection`: without
/// access it enters `.waiting` and its path's `unsatisfiedReason` is `.localNetworkDenied`. So
/// when a request to a server fails without an answer, Colophon makes that check against the
/// same host and port. The simulator does not implement local network privacy (TN3179), so there
/// the check never reports `.denied`.
enum LocalNetworkAccess: Equatable, Sendable {
    /// iOS refuses Colophon's connections to this host: the privilege is off (or the user has
    /// not answered iOS's question yet).
    case denied
    /// The connection was not refused for local network privacy (it worked, or failed for another reason).
    case notDenied
    /// The check did not settle in time, or was not made.
    case unknown

    /// Where to turn the privilege on.
    static let settingsPath = "Settings → Privacy & Security → Local Network"

    /// Whether `host` may be on the local network, where the privilege applies. Local network
    /// addresses are those on a Wi-Fi or Ethernet network (not VPNs such as Tailscale, not this
    /// device); private IPv4 ranges, link-local addresses, `.local` names and single-label names
    /// are the likely ones. A guess: whether such an address is really on this network depends
    /// on where the device is, which only the connection check knows.
    static func mayBeLocal(host: String) -> Bool {
        var host = host.lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host.isEmpty || host == "localhost" || host == "::1" || host.hasPrefix("127.") { return false }
        if host.hasSuffix(".local") || host.hasSuffix(".local.") { return true }
        if host.contains(":") {
            // IPv6: link-local fe80::/10 and unique local fc00::/7.
            return host.hasPrefix("fe8") || host.hasPrefix("fe9") || host.hasPrefix("fea") || host.hasPrefix("feb")
                || host.hasPrefix("fc") || host.hasPrefix("fd")
        }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        let octets = parts.compactMap { UInt8($0) }
        if octets.count == 4, parts.count == 4 {
            switch (octets[0], octets[1]) {
            case (10, _), (192, 168), (169, 254): return true
            case (172, let second): return (16...31).contains(second)
            default: return false
            }
        }
        // "nas", "books": resolved through the network's own DNS, so usually a machine on it.
        return !host.contains(".")
    }

    /// Makes Apple's documented check against `url`'s host and port: a TCP connection that waits
    /// with `.localNetworkDenied` when the privilege is off. Returns `.unknown` for hosts that
    /// cannot be on the local network and when nothing is decided within `timeout`.
    static func check(_ url: URL, timeout: TimeInterval = 3) async -> LocalNetworkAccess {
        guard let host = url.host(), mayBeLocal(host: host) else { return .unknown }
        let defaultPort: UInt16 = url.scheme == "https" ? 443 : 80
        guard let port = NWEndpoint.Port(rawValue: url.port.flatMap { UInt16(exactly: $0) } ?? defaultPort) else { return .unknown }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        let outcome = CheckOutcome()
        return await withCheckedContinuation { continuation in
            outcome.continuation = continuation
            connection.stateUpdateHandler = { state in
                switch state {
                case .waiting:
                    outcome.finish(connection.currentPath?.unsatisfiedReason == .localNetworkDenied ? .denied : .notDenied)
                case .ready, .failed:
                    outcome.finish(.notDenied)
                case .cancelled, .setup, .preparing:
                    break
                @unknown default:
                    break
                }
            }
            let queue = DispatchQueue(label: "com.jackabee.colophon.local-network-check")
            outcome.connection = connection
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { outcome.finish(.unknown) }
        }
    }

    /// Resumes the check once and cancels its connection.
    private final class CheckOutcome: @unchecked Sendable {
        private let lock = NSLock()
        var continuation: CheckedContinuation<LocalNetworkAccess, Never>?
        var connection: NWConnection?

        func finish(_ value: LocalNetworkAccess) {
            let (continuation, connection) = lock.withLock {
                let pair = (self.continuation, self.connection)
                self.continuation = nil
                self.connection = nil
                return pair
            }
            connection?.cancel()
            continuation?.resume(returning: value)
        }
    }
}
