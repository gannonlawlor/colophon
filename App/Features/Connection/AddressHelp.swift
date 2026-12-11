import CWAClient
import SwiftUI

/// A hint under the address field for the common mistakes, shown only when the typed address
/// suggests one (so the form stays short for people who know what to enter).
enum AddressHint {
    /// Pages of CWA that people copy from the browser's address bar along with the server's address.
    static let pages = ["/login", "/opds", "/me", "/book/", "/admin", "/shelf/", "/search", "/read/", "/category/", "/author/", "/series/"]

    static func hint(for typed: String) -> String? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let url = try? ServerConfiguration.normalise(text), let host = url.host(), !host.isEmpty else { return nil }
        let hasScheme = text.contains("://")
        let isIP = isIPAddress(host)
        let isLoopback = !ServerAddress.isPlainHTTPToAnotherMachine("http://\(host)")

        // A home server typed without a scheme becomes https://, which such servers rarely have.
        if !hasScheme, !isLoopback, PlainHTTPExposure(host: host) == .privateNetwork {
            let port = url.port.map { ":\($0)" } ?? ":8083"
            return "Servers on a home network usually need http:// and a port, for example http://\(host)\(port)."
        }
        // An IP address without a port: CWA listens on 8083 unless changed.
        if url.scheme == "http", url.port == nil, isIP, !isLoopback {
            return "Include the port Calibre-Web-Automated listens on (8083 unless it was changed), for example http://\(host):8083."
        }
        // A page of the server copied from the browser.
        let path = url.path.lowercased()
        for page in pages {
            let segment = page.hasSuffix("/") ? String(page.dropLast()) : page
            guard let range = path.range(of: segment) else { continue }
            let rest = path[range.upperBound...]
            guard rest.isEmpty || rest.hasPrefix("/") else { continue }
            var base = URLComponents(url: url, resolvingAgainstBaseURL: false)
            base?.path = String(url.path.prefix(path.distance(from: path.startIndex, to: range.lowerBound)))
            base?.query = nil
            base?.fragment = nil
            guard let example = base?.string else { continue }
            return "Enter the server’s address without the page, for example \(example). Colophon finds its pages itself."
        }
        return nil
    }

    static func isIPAddress(_ host: String) -> Bool {
        let bare = host.hasPrefix("[") ? String(host.dropFirst().dropLast()) : host
        if bare.contains(":") { return true }
        let parts = bare.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil }
    }
}

/// "Which address?": the common setups, with an example of each.
struct AddressHelpSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    setup(symbol: "wifi", title: "On the same Wi-Fi",
                          example: "http://192.168.1.20:8083",
                          text: "The IP address of the computer that runs Calibre-Web-Automated, and its port (8083 unless it was changed). Works only on that network, and needs Use Plain HTTP.")
                    setup(symbol: "lock", title: "A domain name with HTTPS",
                          example: "https://books.example.com",
                          text: "When the server has its own name, usually behind a reverse proxy. Works from anywhere, and is the safest choice.")
                    setup(symbol: "network.badge.shield.half.filled", title: "Through a VPN",
                          example: "http://books.example.ts.net:8083",
                          text: "With Tailscale, WireGuard or a similar VPN, the name or address the VPN gives the server. The VPN has to be on.")
                } footer: {
                    Text("Not sure? Open the server in a web browser and copy the address up to the port, without /login or other pages. If CWA runs below a path, keep it, for example https://books.example.com/calibre. You can add more addresses later, such as one for home and one for away.")
                }
                Section {
                    Text(ServerSupport.summary)
                        .font(.footnote)
                } header: {
                    Text("Supported servers")
                }
            }
            .navigationTitle("Which Address?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("addressHelp.done")
                }
            }
            .accessibilityIdentifier("addressHelp")
        }
    }

    private func setup(symbol: String, title: String, example: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: symbol)
                .font(.headline)
            Text(example)
                .font(.callout.monospaced())
                .foregroundStyle(.tint)
                .textSelection(.enabled)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
