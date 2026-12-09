import Foundation

// Every server enum is "open": a struct wrapping the raw string with known values as statics.
// A value a newer server invents decodes fine and reports `isKnown == false`.

public protocol OpenEnum: RawRepresentable, Hashable, Sendable, CustomStringConvertible where RawValue == String {
    init(rawValue: String)
    static var knownValues: [Self] { get }
}

extension OpenEnum {
    public var isKnown: Bool { Self.knownValues.contains(self) }
    public var description: String { rawValue }
}

/// A download's state in the queue (`/api/status` bucket and `task.status`).
public struct DownloadState: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue.lowercased() }

    public static let queued = DownloadState(rawValue: "queued")
    public static let resolving = DownloadState(rawValue: "resolving")
    public static let locating = DownloadState(rawValue: "locating")
    public static let downloading = DownloadState(rawValue: "downloading")
    public static let complete = DownloadState(rawValue: "complete")
    public static let error = DownloadState(rawValue: "error")
    public static let cancelled = DownloadState(rawValue: "cancelled")
    public static let knownValues: [DownloadState] = [.queued, .resolving, .locating, .downloading, .complete, .error, .cancelled]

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
public struct PolicyMode: OpenEnum, Comparable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue.lowercased() }

    public static let download = PolicyMode(rawValue: "download")
    public static let requestRelease = PolicyMode(rawValue: "request_release")
    public static let requestBook = PolicyMode(rawValue: "request_book")
    public static let blocked = PolicyMode(rawValue: "blocked")
    public static let knownValues: [PolicyMode] = [.download, .requestRelease, .requestBook, .blocked]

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

    public static func < (lhs: PolicyMode, rhs: PolicyMode) -> Bool { lhs.permissiveness < rhs.permissiveness }
}

/// `auth_mode` from `/api/auth/check`.
public struct AuthMode: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue.lowercased() }

    public static let none = AuthMode(rawValue: "none")
    public static let builtin = AuthMode(rawValue: "builtin")
    public static let proxy = AuthMode(rawValue: "proxy")
    public static let oidc = AuthMode(rawValue: "oidc")
    public static let cwa = AuthMode(rawValue: "cwa")
    public static let unavailable = AuthMode(rawValue: "unavailable")
    public static let knownValues: [AuthMode] = [.none, .builtin, .proxy, .oidc, .cwa, .unavailable]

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
public struct RequestStatus: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue.lowercased() }

    public static let pending = RequestStatus(rawValue: "pending")
    public static let fulfilled = RequestStatus(rawValue: "fulfilled")
    public static let rejected = RequestStatus(rawValue: "rejected")
    public static let cancelled = RequestStatus(rawValue: "cancelled")
    public static let knownValues: [RequestStatus] = [.pending, .fulfilled, .rejected, .cancelled]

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
public struct RequestLevel: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue.lowercased() }

    public static let book = RequestLevel(rawValue: "book")
    public static let release = RequestLevel(rawValue: "release")
    public static let knownValues: [RequestLevel] = [.book, .release]
}

/// `ebook` or `audiobook` (Colophon searches ebooks only).
public struct ContentType: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue.lowercased() }

    public static let ebook = ContentType(rawValue: "ebook")
    public static let audiobook = ContentType(rawValue: "audiobook")
    public static let knownValues: [ContentType] = [.ebook, .audiobook]
}

/// How a release is fetched.
public struct ReleaseProtocol: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue.lowercased() }

    public static let http = ReleaseProtocol(rawValue: "http")
    public static let torrent = ReleaseProtocol(rawValue: "torrent")
    public static let nzb = ReleaseProtocol(rawValue: "nzb")
    public static let dcc = ReleaseProtocol(rawValue: "dcc")
    public static let soulseek = ReleaseProtocol(rawValue: "soulseek")
    public static let knownValues: [ReleaseProtocol] = [.http, .torrent, .nzb, .dcc, .soulseek]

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
