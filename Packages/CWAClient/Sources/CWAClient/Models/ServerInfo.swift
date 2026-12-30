import Foundation

/// Which server of the Calibre-Web family answers. Each has its own version numbers, so versions of
/// different products are never compared by number, and each has its own tested versions.
public enum ServerProduct: String, Sendable, Equatable, CaseIterable {
    /// Calibre-Web-Automated (`crocodilestick/Calibre-Web-Automated`): `/health` says `CWA/v4.0.8`.
    case cwa
    /// Calibre-Web-NextGen (`new-usemame/Calibre-Web-NextGen`), a CWA fork that kept CWA 4.x's
    /// routes: `/health` says `Calibre-Web-NextGen/v4.1.121`.
    case nextGen
    /// Calibre-Web itself (`janeczku/calibre-web`). It has no `/health`: the client recognises its
    /// pages (`CalibreWebDetection`), and only administrators can read its version.
    case calibreWeb

    /// The product token in `/health`'s version string (Calibre-Web's is the client's own).
    var token: String {
        switch self {
        case .cwa: "CWA"
        case .nextGen: "Calibre-Web-NextGen"
        case .calibreWeb: "Calibre-Web"
        }
    }

    /// The full name, for sentences.
    public var name: String {
        switch self {
        case .cwa: "Calibre-Web-Automated"
        case .nextGen: "Calibre-Web-NextGen"
        case .calibreWeb: "Calibre-Web"
        }
    }

    /// The name next to a version number ("CWA 4.0.8", "NextGen 4.1.121").
    public var shortName: String {
        switch self {
        case .cwa: "CWA"
        case .nextGen: "NextGen"
        case .calibreWeb: "Calibre-Web"
        }
    }

    /// The major versions whose routes this client speaks (CWA 5 through its JSON API).
    var supportedMajors: [Int] {
        switch self {
        case .cwa: [4, 5]
        case .nextGen: [4]
        case .calibreWeb: [0]
        }
    }

    /// "4.x and 5.x".
    public var supportedSeries: String {
        self == .calibreWeb ? "0.6.x" : supportedMajors.map { "\($0).x" }.joined(separator: " and ")
    }
}

/// A parsed server version (`"CWA/v4.0.8"`, `"Calibre-Web-NextGen/v4.1.121"`).
public struct ServerVersion: Sendable, Equatable, Comparable, CustomStringConvertible {
    public var raw: String
    public var product: ServerProduct
    public var major: Int
    public var minor: Int
    public var patch: Int

    /// The versions the whole contract suite passes on (the version matrix, docs/COMPATIBILITY.md):
    /// writes are on by default. Add a version only after `make test-matrix VERSIONS=<tag>` passes.
    public static let testedVersions: [ServerVersion] = [
        ServerVersion(raw: "CWA/v4.0.6", major: 4, minor: 0, patch: 6),
        ServerVersion(raw: "CWA/v4.0.7", major: 4, minor: 0, patch: 7),
        ServerVersion(raw: "CWA/v4.0.8", major: 4, minor: 0, patch: 8),
        ServerVersion(raw: "CWA/v5.0.0", major: 5, minor: 0, patch: 0),
        ServerVersion(raw: "Calibre-Web-NextGen/v4.1.121", product: .nextGen, major: 4, minor: 1, patch: 121),
        ServerVersion(raw: "Calibre-Web/0.6.28", product: .calibreWeb, major: 0, minor: 6, patch: 28),
    ]

    /// A Calibre-Web whose version this account cannot see. It counts as untested.
    public static let calibreWebWithoutNumber = ServerVersion(raw: "Calibre-Web", product: .calibreWeb, major: 0, minor: 6, patch: 0)

    /// False for a Calibre-Web that does not tell this account its version.
    public var isNumberKnown: Bool { self != Self.calibreWebWithoutNumber }

    /// Whether two readings can come from one server that was not updated in between: equal, or a
    /// Calibre-Web that told only one of them its version (another account, or before sign-in).
    public func agrees(with other: ServerVersion) -> Bool {
        self == other || (product == .calibreWeb && other.product == .calibreWeb && !(isNumberKnown && other.isNumberKnown))
    }

    /// The tested versions of one product, oldest first.
    public static func testedVersions(of product: ServerProduct) -> [ServerVersion] {
        testedVersions.filter { $0.product == product }.sorted()
    }

    /// The version the everyday test server runs, where one version is named.
    public static let tested = ServerVersion(raw: "CWA/v4.0.8", major: 4, minor: 0, patch: 8)

    /// The tested versions of a product in words: "4.0.6, 4.0.7 and 4.0.8".
    public static func testedVersionsText(of product: ServerProduct) -> String {
        let names = testedVersions(of: product).map(\.description)
        guard names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + names.last!
    }

    /// Exactly a version the contract suite passes on.
    public var isTested: Bool { Self.testedVersions.contains(self) }

    public init(raw: String, product: ServerProduct = .cwa, major: Int, minor: Int, patch: Int) {
        self.raw = raw
        self.product = product
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// Parses `CWA/v4.0.8`, `Calibre-Web-NextGen/v4.1.121`, `v4.0.8`, `4.0` (no product: CWA).
    /// Returns `nil` for other products' strings.
    public init?(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespaces)
        if text.lowercased() == ServerProduct.calibreWeb.token.lowercased() {
            self = .calibreWebWithoutNumber
            return
        }
        var product = ServerProduct.cwa
        if let slash = text.firstIndex(of: "/") {
            let token = text[..<slash].lowercased()
            guard let match = ServerProduct.allCases.first(where: { $0.token.lowercased() == token }) else { return nil }
            product = match
            text = String(text[text.index(after: slash)...])
        }
        if text.lowercased().hasPrefix("v") { text = String(text.dropFirst()) }
        let numbers = text.split(separator: ".").map { part in
            Int(part.prefix { $0.isNumber }) ?? -1
        }
        guard let major = numbers.first, major >= 0 else { return nil }
        self.init(
            raw: raw, product: product, major: major,
            minor: numbers.count > 1 ? max(numbers[1], 0) : 0,
            patch: numbers.count > 2 ? max(numbers[2], 0) : 0
        )
    }

    /// CWA 5 and later has no web pages for a client to read, only `/api/v1`.
    public var usesJSONAPI: Bool { product == .cwa && major >= 5 }

    /// By number within a product; products keep a fixed order (a comparison across products says
    /// nothing about age, so check `product` before comparing).
    public static func < (lhs: ServerVersion, rhs: ServerVersion) -> Bool {
        guard lhs.product == rhs.product else { return lhs.product.rawValue < rhs.product.rawValue }
        return (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }

    /// The number alone ("4.0.8").
    public var description: String { "\(major).\(minor).\(patch)" }

    /// The product and the number, as the app shows it ("CWA 4.0.8", "NextGen 4.1.121").
    public var displayName: String { isNumberKnown ? "\(product.shortName) \(description)" : product.shortName }

    /// The form stored with a profile; parses back to an equal version. CWA's is the bare number
    /// (as stored before other products were known).
    public var storageKey: String {
        guard isNumberKnown else { return product.token }
        return product == .cwa ? description : "\(product.token)/\(description)"
    }

    /// How well this client is expected to work with the version.
    public var compatibility: Compatibility {
        if isTested { return .tested }
        return product.supportedMajors.contains(major) ? .untested : .unsupported
    }

    public enum Compatibility: String, Sendable {
        /// Exactly one of the versions the client was verified against (`testedVersions`).
        case tested
        /// Same major version; expected to work, warn the user.
        case untested
        /// Different major version; the client refuses to connect.
        case unsupported
    }

    public static func == (lhs: ServerVersion, rhs: ServerVersion) -> Bool {
        (lhs.product, lhs.major, lhs.minor, lhs.patch) == (rhs.product, rhs.major, rhs.minor, rhs.patch)
    }
}

/// What the signed-in account may do, inferred from page markers (API_NOTES §11).
/// `nil` means "could not tell" (the marker lives on a page that was not loaded).
public struct AccountPermissions: Sendable, Equatable, Codable {
    public var isAdmin: Bool
    public var canUpload: Bool
    public var canEdit: Bool
    /// Seen on a book page only.
    public var canDelete: Bool?
    /// Seen on a book page only.
    public var canDownload: Bool?

    public init(isAdmin: Bool, canUpload: Bool, canEdit: Bool, canDelete: Bool?, canDownload: Bool?) {
        self.isAdmin = isAdmin
        self.canUpload = canUpload
        self.canEdit = canEdit
        self.canDelete = canDelete
        self.canDownload = canDownload
    }

    /// Human-readable role names for display ("admin", "edit", …).
    public var roleNames: [String] {
        var names: [String] = []
        if isAdmin { names.append("admin") }
        if canEdit { names.append("edit") }
        if canUpload { names.append("upload") }
        if canDelete == true { names.append("delete") }
        if canDownload == true { names.append("download") }
        return names
    }
}

/// Server version plus the account's permissions; shown on the connection screen and used to
/// hide actions the account cannot perform.
public struct ServerInfo: Sendable, Equatable {
    public var version: ServerVersion
    public var permissions: AccountPermissions
    /// The account's e-reader addresses from its profile.
    public var eReaderAddresses: [String]

    public init(version: ServerVersion, permissions: AccountPermissions, eReaderAddresses: [String]) {
        self.version = version
        self.permissions = permissions
        self.eReaderAddresses = eReaderAddresses
    }
}
