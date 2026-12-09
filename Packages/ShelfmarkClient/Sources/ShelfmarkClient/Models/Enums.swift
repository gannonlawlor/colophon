#if SHELFMARK
import Foundation

// Every server enum is "open": a struct wrapping the raw string with known values as statics.
// A value a newer server invents decodes fine and reports `isKnown == false`.

public protocol ShelfmarkOpenEnum: RawRepresentable, Hashable, Sendable, CustomStringConvertible where RawValue == String {
    init(rawValue: String)
    static var knownValues: [Self] { get }
}

extension ShelfmarkOpenEnum {
    public var isKnown: Bool { Self.knownValues.contains(self) }
    public var description: String { rawValue }
}

/// A download's state in the queue (`/api/status` bucket and `task.status`).
public struct ShelfmarkDownloadState: ShelfmarkOpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue.lowercased() }

    public static let queued = ShelfmarkDownloadState(rawValue: "queued")
    public static let resolving = ShelfmarkDownloadState(rawValue: "resolving")
    public static let locating = ShelfmarkDownloadState(rawValue: "locating")
    public static let downloading = ShelfmarkDownloadState(rawValue: "downloading")
    public static let complete = ShelfmarkDownloadState(rawValue: "complete")
    public static let error = ShelfmarkDownloadState(rawValue: "error")
    public static let cancelled = ShelfmarkDownloadState(rawValue: "cancelled")
    public static let knownValues: [ShelfmarkDownloadState] = [.queued, .resolving, .locating, .downloading, .complete, .error, .cancelled]

    /// Finished one way or another; polling can stop for this task.
    public var isTerminal: Bool { self == .complete || self == .error || self == .cancelled }
    /// Still moving. Unknown states count as active (a newer server's intermediate step).
    public var isActive: Bool { !isTerminal }
    /// Order of the pipeline, for "can this transition happen" checks; unknown states sit
    /// between locating and downloading.
    public var stage: Int {
        switch self {
        case .queued: return 0
        case .resolving: return 1
        case .locating: return 2
        case .downloading: return 4
        case .complete, .error, .cancelled: return 5
        default: return 3
        }
    }

    public var displayName: String {
        switch self {
        case .queued: return "Queued"
        case .resolving: return "Finding a source"
        case .locating: return "Locating files"
        case .downloading: return "Downloading"
        case .complete: return "Complete"
        case .error: return "Failed"
        case .cancelled: return "Cancelled"
        default: return rawValue.capitalized
        }
    }
}

/// What the request policy lets a user do, most permissive first.
public struct ShelfmarkPolicyMode: ShelfmarkOpenEnum, Comparable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue.lowercased() }

    public static let download = ShelfmarkPolicyMode(rawValue: "download")
    public static let requestRelease = ShelfmarkPolicyMode(rawValue: "request_release")
    public static let requestBook = ShelfmarkPolicyMode(rawValue: "request_book")
    public static let blocked = ShelfmarkPolicyMode(rawValue: "blocked")
    public static let knownValues: [ShelfmarkPolicyMode] = [.download, .requestRelease, .requestBook, .blocked]

    /// 3 = download … 0 = blocked. Unknown modes rank as blocked: never offer an action the
    /// client does not understand.
    public var permissiveness: Int {
        switch self {
        case .download: return 3
        case .requestRelease: return 2
        case .requestBook: return 1
        default: return 0
        }
    }

    public static func < (lhs: ShelfmarkPolicyMode, rhs: ShelfmarkPolicyMode) -> Bool { lhs.permissiveness < rhs.permissiveness }
}

/// `auth_mode` from `/api/auth/check`.
public struct ShelfmarkAuthMode: ShelfmarkOpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue.lowercased() }

    public static let none = ShelfmarkAuthMode(rawValue: "none")
    public static let builtin = ShelfmarkAuthMode(rawValue: "builtin")
    public static let proxy = ShelfmarkAuthMode(rawValue: "proxy")
    public static let oidc = ShelfmarkAuthMode(rawValue: "oidc")
    public static let cwa = ShelfmarkAuthMode(rawValue: "cwa")
    public static let unavailable = ShelfmarkAuthMode(rawValue: "unavailable")
    public static let knownValues: [ShelfmarkAuthMode] = [.none, .builtin, .proxy, .oidc, .cwa, .unavailable]

    /// Modes where `POST /api/auth/login` with a password works.
    public var supportsPasswordLogin: Bool { self == .builtin || self == .cwa }

    public var displayName: String {
        switch self {
        case .none: return "no"
        case .builtin: return "built-in"
        case .proxy: return "reverse-proxy"
        case .oidc: return "OIDC (single sign-on)"
        case .cwa: return "Calibre-Web"
        case .unavailable: return "unavailable"
        default: return rawValue
        }
    }
}

/// A request's review status.
public struct ShelfmarkRequestStatus: ShelfmarkOpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue.lowercased() }

    public static let pending = ShelfmarkRequestStatus(rawValue: "pending")
    public static let fulfilled = ShelfmarkRequestStatus(rawValue: "fulfilled")
    public static let rejected = ShelfmarkRequestStatus(rawValue: "rejected")
    public static let cancelled = ShelfmarkRequestStatus(rawValue: "cancelled")
    public static let knownValues: [ShelfmarkRequestStatus] = [.pending, .fulfilled, .rejected, .cancelled]

    public var isTerminal: Bool { self == .fulfilled || self == .rejected || self == .cancelled }

    public var displayName: String {
        switch self {
        case .pending: return "Waiting for approval"
        case .fulfilled: return "Approved"
        case .rejected: return "Declined"
        case .cancelled: return "Cancelled"
        default: return rawValue.capitalized
        }
    }
}

/// `book` (any release) or `release` (this exact release).
public struct ShelfmarkRequestLevel: ShelfmarkOpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue.lowercased() }

    public static let book = ShelfmarkRequestLevel(rawValue: "book")
    public static let release = ShelfmarkRequestLevel(rawValue: "release")
    public static let knownValues: [ShelfmarkRequestLevel] = [.book, .release]
}

/// `ebook` or `audiobook` (Colophon searches ebooks only).
public struct ShelfmarkContentType: ShelfmarkOpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue.lowercased() }

    public static let ebook = ShelfmarkContentType(rawValue: "ebook")
    public static let audiobook = ShelfmarkContentType(rawValue: "audiobook")
    public static let knownValues: [ShelfmarkContentType] = [.ebook, .audiobook]
}

/// How a release is fetched.
public struct ShelfmarkReleaseProtocol: ShelfmarkOpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue.lowercased() }

    public static let http = ShelfmarkReleaseProtocol(rawValue: "http")
    public static let torrent = ShelfmarkReleaseProtocol(rawValue: "torrent")
    public static let nzb = ShelfmarkReleaseProtocol(rawValue: "nzb")
    public static let dcc = ShelfmarkReleaseProtocol(rawValue: "dcc")
    public static let soulseek = ShelfmarkReleaseProtocol(rawValue: "soulseek")
    public static let knownValues: [ShelfmarkReleaseProtocol] = [.http, .torrent, .nzb, .dcc, .soulseek]

    public var displayName: String {
        switch self {
        case .http: return "Direct"
        case .torrent: return "Torrent"
        case .nzb: return "Usenet"
        case .dcc: return "IRC"
        case .soulseek: return "Soulseek"
        default: return rawValue.capitalized
        }
    }
}
#endif
