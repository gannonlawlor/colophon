import CWAClient
import Foundation

/// What Colophon supports, in the words every screen uses (release plan item 1.2). The policy is
/// `ServerVersion.compatibility` and `WriteAccessPolicy`; this only says it.
///
/// - Calibre-Web-Automated 4.x and Calibre-Web-NextGen 4.x connect.
/// - The tested versions (`ServerVersion.testedVersions`) can be edited at once.
/// - Other 4.x versions connect read-only until editing is turned on in Settings → Server & Editing.
/// - Other major versions, and plain Calibre-Web, are not supported yet.
enum ServerSupport {
    /// "CWA 4.0.6, 4.0.7 and 4.0.8, and NextGen 4.1.121": every version editing is on by default for.
    static var testedVersions: String {
        ServerProduct.allCases.compactMap { product in
            let versions = ServerVersion.testedVersionsText(of: product)
            return versions.isEmpty ? nil : "\(product.shortName) \(versions)"
        }.joined(separator: ", and ")
    }

    private static let products = "Calibre-Web-Automated (CWA) 4.x or Calibre-Web-NextGen 4.x"

    /// The whole policy, shown before anything fails (the connection screen, the introduction).
    static var summary: String {
        "Colophon works with \(products). It is tested with \(testedVersions); other 4.x versions connect read-only until you turn editing on in Settings → Server & Editing. Other versions, and plain Calibre-Web, aren’t supported yet."
    }

    /// For a server that answers but is not CWA (no CWA status page at `/health`).
    static var notCWA: String {
        "This server doesn’t look like Calibre-Web-Automated. Plain Calibre-Web isn’t supported yet; Colophon needs \(products)."
    }

    /// Test Address's line for an address that answers, but not as CWA.
    static var notCWAAtAddress: String {
        "This address answers, but it doesn’t look like Calibre-Web-Automated. Plain Calibre-Web isn’t supported yet; Colophon needs \(products). If CWA runs below a path, include it (for example https://books.example.com/calibre)."
    }

    /// For a CWA server whose version Colophon cannot read.
    static var unreadableVersion: String {
        "This server’s version can’t be read, so Colophon can’t tell whether it is supported. Colophon needs \(products)."
    }

    /// For a version of another major series.
    static func unsupported(_ version: ServerVersion) -> String {
        "This server runs \(version.product.name) \(version.description). Colophon supports \(version.product.shortName) \(version.product.supportedSeries) only for now, so it can’t connect to this version yet."
    }

    /// For a 4.x version other than the tested ones.
    static func untested(_ version: ServerVersion) -> String {
        "Colophon hasn’t been tested with \(version.displayName) yet (tested: \(testedVersions)). It connects read-only; you can turn editing on in Settings → Server & Editing after a quick check."
    }

    /// How long editing stays on once turned on for an untested version.
    static func grantScope(_ version: ServerVersion?) -> String {
        if let version, version.product == .nextGen {
            return "Editing is turned on for NextGen \(version.major).\(version.minor) and its updates: for a later series, Colophon asks again."
        }
        return "Editing is turned on for this version only: after a server update, Colophon asks again."
    }

    /// The line Test Address shows for a version.
    static func versionLine(_ version: ServerVersion) -> AddressTestReport.Line {
        switch version.compatibility {
        case .tested:
            .init(kind: .ok, title: version.displayName, detail: "Tested with Colophon.")
        case .untested:
            .init(kind: .warning, title: version.displayName, detail: untested(version))
        case .unsupported:
            .init(kind: .failure, title: version.displayName, detail: unsupported(version))
        }
    }

    /// The connection screen's message for a version check that failed, or `nil` when the error is
    /// not about what the server is (it is then explained like any other error).
    ///
    /// `CWAClient.serverVersion()` reports these as `unsupportedServer` with a fixed detail of its
    /// own (not server text), which is matched here.
    static func connectionMessage(for error: any Error) -> String? {
        guard case CWAError.unsupportedServer(let detail) = error else { return nil }
        if detail.hasPrefix("no /health route") { return notCWA }
        if detail.hasPrefix("unrecognised version") { return unreadableVersion }
        return nil
    }
}
