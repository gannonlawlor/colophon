import Foundation

/// A parsed CWA version (`"CWA/v4.0.8"`).
public struct ServerVersion: Sendable, Equatable, Comparable, CustomStringConvertible {
    public var raw: String
    public var major: Int
    public var minor: Int
    public var patch: Int

    /// The versions the whole contract suite passes on (the version matrix, docs/COMPATIBILITY.md):
    /// writes are on by default. Add a version only after `make test-matrix VERSIONS=<tag>` passes.
    public static let testedVersions: [ServerVersion] = [
        ServerVersion(raw: "CWA/v4.0.6", major: 4, minor: 0, patch: 6),
        ServerVersion(raw: "CWA/v4.0.7", major: 4, minor: 0, patch: 7),
        ServerVersion(raw: "CWA/v4.0.8", major: 4, minor: 0, patch: 8),
    ]

    /// The newest tested version, where one version is named (the test server runs it).
    public static let tested = testedVersions.max()!

    /// The tested versions in words: "4.0.6, 4.0.7 and 4.0.8".
    public static var testedVersionsText: String {
        let names = testedVersions.sorted().map(\.description)
        guard names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + names.last!
    }

    /// Exactly a version the contract suite passes on.
    public var isTested: Bool { Self.testedVersions.contains(self) }

    public init(raw: String, major: Int, minor: Int, patch: Int) {
        self.raw = raw
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// Parses `CWA/v4.0.8`, `v4.0.8`, `4.0`. Returns `nil` for non-CWA strings.
    public init?(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespaces)
        if text.lowercased().hasPrefix("cwa/") {
            text = String(text.dropFirst(4))
        } else if text.contains("/") {
            return nil
        }
        if text.lowercased().hasPrefix("v") { text = String(text.dropFirst()) }
        let numbers = text.split(separator: ".").map { part in
            Int(part.prefix { $0.isNumber }) ?? -1
        }
        guard let major = numbers.first, major >= 0 else { return nil }
        self.init(
            raw: raw, major: major,
            minor: numbers.count > 1 ? max(numbers[1], 0) : 0,
            patch: numbers.count > 2 ? max(numbers[2], 0) : 0
        )
    }

    public static func < (lhs: ServerVersion, rhs: ServerVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    /// How well this client is expected to work with the version.
    public var compatibility: Compatibility {
        if isTested { return .tested }
        return major == Self.tested.major ? .untested : .unsupported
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
        (lhs.major, lhs.minor, lhs.patch) == (rhs.major, rhs.minor, rhs.patch)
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
