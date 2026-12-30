import CWAClient
import Foundation

/// What Colophon supports, in the words every screen uses (release plan item 1.2). The policy is
/// `ServerVersion.compatibility` and `WriteAccessPolicy`; this only says it.
///
/// - Calibre-Web-Automated 4.x and 5.x, Calibre-Web-NextGen 4.x and Calibre-Web 0.6.28 or later connect.
/// - The tested versions (`ServerVersion.testedVersions`) can be edited at once.
/// - Other versions of these connect read-only until editing is turned on in Settings → Server &
///   Editing. So does a Calibre-Web that hides its version from the account (it shows it to
///   administrators only).
/// - Other major versions are not supported yet.
enum ServerSupport {
    /// "CWA 4.0.6, 4.0.7 and 4.0.8, NextGen 4.1.121, and Calibre-Web 0.6.28": every version editing is on by default for.
    static var testedVersions: String {
        let names = ServerProduct.allCases.compactMap { product in
            let versions = ServerVersion.testedVersionsText(of: product)
            return versions.isEmpty ? nil : "\(product.shortName) \(versions)"
        }
        guard names.count > 1, let last = names.last else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + ", and " + last
    }

    private static let products = "Calibre-Web-Automated (CWA) 4.x or 5.x, Calibre-Web-NextGen 4.x or Calibre-Web 0.6.28 and later"

    /// The whole policy, shown before anything fails (the connection screen, the introduction).
    static var summary: String {
        "Colophon works with \(products). It is tested with \(testedVersions); other versions of these connect read-only until you turn editing on in Settings → Server & Editing."
    }

    /// For a server that answers but is none of the supported ones.
    static var notCWA: String {
        "This server doesn’t look like one Colophon supports. Colophon needs \(products)."
    }

    /// Test Address's line for an address that answers, but not as a supported server.
    static var notCWAAtAddress: String {
        "This address answers, but it doesn’t look like a server Colophon supports. Colophon needs \(products). If your server runs below a path, include it (for example https://books.example.com/calibre)."
    }

    /// For a server whose version Colophon cannot read.
    static var unreadableVersion: String {
        "This server’s version can’t be read, so Colophon can’t tell whether it is supported. Colophon needs \(products)."
    }

    /// For a version of another major series.
    static func unsupported(_ version: ServerVersion) -> String {
        "This server runs \(version.product.name) \(version.description). Colophon supports \(version.product.shortName) \(version.product.supportedSeries) only for now, so it can’t connect to this version yet."
    }

    /// For a supported version other than the tested ones.
    static func untested(_ version: ServerVersion) -> String {
        guard version.isNumberKnown else {
            return "This Calibre-Web shows its version to administrators only, so Colophon can’t tell whether it was tested (tested: \(testedVersions)). It connects read-only; you can turn editing on in Settings → Server & Editing after a quick check."
        }
        return "Colophon hasn’t been tested with \(version.displayName) yet (tested: \(testedVersions)). It connects read-only; you can turn editing on in Settings → Server & Editing after a quick check."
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
