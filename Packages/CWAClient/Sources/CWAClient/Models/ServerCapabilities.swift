import Foundation

/// What one server actually offers, learned by read-only probes after sign-in
/// (`CWAClient.probeCapabilities`) and stored with the profile. Feature gating reads this rather
/// than the version number; the version is kept for display and for the tested/untested decision.
///
/// Every capability is optional: `nil` means "not known" (not probed, or the probe could not
/// tell), and callers then keep the behaviour verified on CWA 4.0.8, which is to assume it is
/// there. Only an observed absence (`false`) changes behaviour.
public struct ServerCapabilities: Codable, Sendable, Equatable {
    /// The `/health` version string the probes ran against (`"CWA/v4.0.8"`). A different version
    /// means the capabilities are out of date and are probed again.
    public var serverVersion: String
    public var probedAt: Date
    /// Every probe got a definite answer. An incomplete set (a probe hit a network error) is
    /// probed again at the next opportunity.
    public var isComplete: Bool

    /// `POST /ajax/editbooks/<field>` exists (the metadata editor's main write path).
    public var singleFieldEdits: Bool?
    /// `POST /ajax/toggleread/<id>` and `/ajax/togglearchived/<id>` exist. Without them, read and
    /// archived states are set through `/ajax/editbooks/read_status` and `is_archived`.
    public var toggleRoutes: Bool?
    /// `GET /ajax/book/<uuid>` (HTTP Basic) answers with JSON details. Without it, book details
    /// come from the HTML book page.
    public var bookDetailsRoute: Bool?
    /// The OPDS catalogue (HTTP Basic) answers. Without it, the sync skips the formats pass and
    /// shelves come from HTML pages.
    public var opdsFeeds: Bool?
    /// `/opds/magicshelfindex` exists (CWA's Magic Shelves).
    public var magicShelves: Bool?
    /// The server's Kobo sync is on (the profile page links to the Kobo token page).
    public var koboSync: Bool?
    /// CWA's admin routes (`/duplicates/status` and friends) exist. Probed for admin accounts only.
    public var cwaAdminRoutes: Bool?
    /// `/metadata/provider` exists and at least one provider can be searched.
    public var metadataProviders: Bool?
    /// The account may upload (the layout's upload control).
    public var uploads: Bool?
    /// A file can be added to an existing book as another format. CWA 5 has no route for it.
    public var formatUploads: Bool?

    public init(serverVersion: String, probedAt: Date = Date(), isComplete: Bool = true,
                singleFieldEdits: Bool? = nil, toggleRoutes: Bool? = nil, bookDetailsRoute: Bool? = nil,
                opdsFeeds: Bool? = nil, magicShelves: Bool? = nil, koboSync: Bool? = nil,
                cwaAdminRoutes: Bool? = nil, metadataProviders: Bool? = nil, uploads: Bool? = nil,
                formatUploads: Bool? = nil) {
        self.serverVersion = serverVersion
        self.probedAt = probedAt
        self.isComplete = isComplete
        self.singleFieldEdits = singleFieldEdits
        self.toggleRoutes = toggleRoutes
        self.bookDetailsRoute = bookDetailsRoute
        self.opdsFeeds = opdsFeeds
        self.magicShelves = magicShelves
        self.koboSync = koboSync
        self.cwaAdminRoutes = cwaAdminRoutes
        self.metadataProviders = metadataProviders
        self.uploads = uploads
        self.formatUploads = formatUploads
    }

    /// Nothing probed yet: every feature keeps its 4.0.8 behaviour.
    public static let unknown = ServerCapabilities(serverVersion: "", probedAt: .distantPast, isComplete: false)

    /// The parsed version the probes ran against.
    public var version: ServerVersion? { ServerVersion(serverVersion) }

    /// Whether these capabilities should be probed again for a server now reporting `version`.
    public func needsProbe(for version: ServerVersion) -> Bool {
        !isComplete || self.version != version
    }
}

/// The capabilities a session currently goes by, shared by every copy of the client and read
/// synchronously by the routes that depend on them. The app sets them from the profile at
/// launch and after each probe.
public final class ServerCapabilityBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: ServerCapabilities = .unknown
    private var _product: ServerProduct?
    private var _version: ServerVersion?

    public init() {}

    public var value: ServerCapabilities {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }

    /// The server's product: as last read from it, else as stored with the capabilities.
    public var product: ServerProduct {
        get { lock.withLock { _product ?? _value.version?.product ?? .cwa } }
        set {
            lock.withLock {
                _product = newValue
                if _version?.product != newValue { _version = nil }
            }
        }
    }

    /// The server's version: as last read from it, else as stored with the capabilities.
    public var version: ServerVersion? {
        get { lock.withLock { _version ?? _value.version } }
        set {
            lock.withLock {
                _version = newValue
                if let newValue { _product = newValue.product }
            }
        }
    }

    /// CWA 5 dropped the pages and `/ajax` routes; everything goes through `/api/v1` there
    /// (`CWAClient+API…`, docs/API_NOTES.md §18).
    public var usesJSONAPI: Bool {
        guard product == .cwa, let version else { return false }
        return version.usesJSONAPI
    }
}

/// The user's permission to write to a server version Colophon has not been tested with, given
/// after the write self-check passed. Stored per profile. It covers exactly one version of CWA, and
/// one minor series (4.1.x) of NextGen, which ships several patch releases a day: asking after each
/// would teach people to skip the check. Every write is read back either way.
public struct WriteAccessGrant: Codable, Sendable, Equatable {
    /// The version (`ServerVersion.storageKey`, e.g. "4.1.0") editing was turned on for.
    public var version: String
    public var grantedAt: Date
    /// The book the self-check used, for the record.
    public var checkedBookID: Int?

    public init(version: String, grantedAt: Date = Date(), checkedBookID: Int? = nil) {
        self.version = version
        self.grantedAt = grantedAt
        self.checkedBookID = checkedBookID
    }

    public func covers(_ version: ServerVersion) -> Bool {
        guard let granted = ServerVersion(self.version), granted.product == version.product else { return false }
        switch version.product {
        case .cwa, .calibreWeb: return granted == version
        case .nextGen: return (granted.major, granted.minor) == (version.major, version.minor)
        }
    }
}

/// Whether writes are allowed on a server, by version: the tested version always; an untested
/// version of the same major only after the user turned editing on for exactly that version;
/// other majors never (sign-in already refuses them; a server upgraded under an existing profile
/// keeps reading but stops writing).
public enum WriteAccessPolicy {
    public enum Decision: Sendable, Equatable {
        case allowed
        /// The version is not known yet (nothing read since the app started, nothing stored).
        case versionUnknown
        /// An untested version; `previousGrant` is the version editing was turned on for before,
        /// when the server has changed since.
        case needsGrant(version: ServerVersion, previousGrant: String?)
        case unsupported(ServerVersion)
    }

    /// - Parameter compatibility: overrides the version's own compatibility (the app's debug
    ///   switch that treats the tested version as untested, for UI tests); `nil` uses the version's.
    public static func decide(version: ServerVersion?, grant: WriteAccessGrant?,
                              compatibility: ServerVersion.Compatibility? = nil) -> Decision {
        guard let version else { return .versionUnknown }
        switch compatibility ?? version.compatibility {
        case .tested:
            return .allowed
        case .untested:
            if let grant, grant.covers(version) { return .allowed }
            return .needsGrant(version: version, previousGrant: grant?.version)
        case .unsupported:
            return .unsupported(version)
        }
    }

    /// The plain-language reason write controls show, or `nil` when writes are allowed.
    public static func blockReason(version: ServerVersion?, grant: WriteAccessGrant?,
                                   compatibility: ServerVersion.Compatibility? = nil) -> String? {
        reason(for: decide(version: version, grant: grant, compatibility: compatibility))
    }

    public static func reason(for decision: Decision) -> String? {
        switch decision {
        case .allowed:
            return nil
        case .versionUnknown:
            return "Colophon hasn’t read the server’s version yet. Changes stay off until it has."
        case .needsGrant(let version, let previous?):
            return "The server was updated to \(version.displayName) (editing was on for \(ServerVersion(previous).map { $0.product == version.product ? $0.description : $0.displayName } ?? previous)). Colophon hasn’t been tested with this version, so changes are off until you turn editing on again in Settings."
        case .needsGrant(let version, nil):
            return "Colophon hasn’t been tested with \(version.displayName), so changes are off. You can turn editing on in Settings after a quick check."
        case .unsupported(let version):
            return "Colophon doesn’t support \(version.displayName). You can still browse, but changes are off."
        }
    }
}
