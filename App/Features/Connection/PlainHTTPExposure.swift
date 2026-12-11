import CWAClient
import Foundation

/// Where plain HTTP to an address would travel, which decides how strongly the app warns.
///
/// iOS no longer stands in the way of plain HTTP to a named host (the app sets
/// `NSAllowsArbitraryLoads`, see docs/DISTRIBUTION.md), so the app's own acceptance ("Use Plain
/// HTTP", per address) is the only gate, and its wording has to carry the risk: inside a home
/// network the exposure is the network itself; to a name on the internet, the password and the
/// library cross the internet unencrypted.
///
/// A guess from the address alone: a public name can point at a home address (split DNS), and a
/// private one can be routed anywhere. It errs towards the stronger warning.
enum PlainHTTPExposure: Equatable, Sendable {
    /// A Tailscale address: WireGuard encrypts the traffic between the tailnet's devices.
    case tailscale
    /// A private or link-local IP address, a single-label name, or a name under a suffix reserved
    /// for private networks (`.local`, `.lan`, `.home.arpa`, `.internal`, …).
    case privateNetwork
    /// Anything else: a public IP address or a name under a public domain.
    case internet

    /// Suffixes for names that never resolve on the public internet: mDNS (`.local`), the
    /// special-use home network domain (`.home.arpa`, RFC 8375), ICANN's private-use `.internal`,
    /// and the names routers commonly hand out.
    static let privateSuffixes = ["local", "lan", "home.arpa", "internal", "home", "localdomain", "intranet", "private", "corp"]

    init(host: String) {
        var host = host.lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host.hasSuffix(".") { host.removeLast() }
        if AddressDiagnosis.looksLikeTailscale(host) {
            self = .tailscale
        } else if host.isEmpty || host == "localhost" || host == "::1" || host.hasPrefix("127.")
                    || LocalNetworkAccess.mayBeLocal(host: host)
                    || Self.privateSuffixes.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            self = .privateNetwork
        } else {
            self = .internet
        }
    }

    /// The exposure of `url` as typed; `nil` when it is not plain HTTP to another machine.
    init?(url: String) {
        guard ServerAddress.isPlainHTTPToAnotherMachine(url),
              let host = (try? ServerConfiguration.normalise(url))?.host()
        else { return nil }
        self.init(host: host)
    }

    /// What accepting plain HTTP means, shown next to the "Use Plain HTTP" switch.
    var acceptanceText: String {
        switch self {
        case .tailscale:
            "Your password, session and books are not encrypted by Colophon. Tailscale encrypts traffic between your devices, so this is fine inside your tailnet."
        case .privateNetwork:
            "Your password, session and books travel unencrypted. Use it only on a network you trust, such as your home network, and prefer https:// when the server has it."
        case .internet:
            "This looks like an address on the internet. Over plain HTTP your password, session and whole library cross the internet unencrypted, where anyone on the way can read or change them. Use https:// instead. Turn this on only if the name leads through a network you control, such as your own VPN."
        }
    }

    /// The warning line in Test Address for an address that works over plain HTTP.
    var reportWarning: String {
        switch self {
        case .tailscale:
            "The password and session are not encrypted by Colophon, but Tailscale encrypts traffic between your devices, so this is fine inside your tailnet."
        case .privateNetwork:
            "The password and session travel unencrypted. Use it only on a network you trust, such as your home network; https:// is safer when the server has it."
        case .internet:
            "The password, session and library travel unencrypted, and this looks like an address on the internet: anyone on the way can read them. Use https:// if the server has it."
        }
    }
}
