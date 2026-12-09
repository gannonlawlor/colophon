import Foundation

/// One recorded login attempt.
public struct LoginAttempt: Sendable, Codable, Equatable {
    /// Why the client signed in.
    public enum Kind: String, Sendable, Codable {
        /// The user signed in (connection screen, sign-in sheet).
        case explicit
        /// The session had ended and the client signed in again by itself with the stored password.
        case silent
    }

    /// Lower-cased username (CWA counts attempts per username).
    public var username: String
    public var date: Date
    public var kind: Kind

    public init(username: String, date: Date, kind: Kind = .explicit) {
        self.username = username.lowercased()
        self.date = date
        self.kind = kind
    }

    private enum CodingKeys: String, CodingKey { case username, date, kind }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        username = try container.decode(String.self, forKey: .username)
        date = try container.decode(Date.self, forKey: .date)
        // Attempts saved before the kind existed were explicit sign-ins or unknown; count them as explicit.
        kind = try container.decodeIfPresent(Kind.self, forKey: .kind) ?? .explicit
    }
}

/// What is left of the login budget for one username (Settings diagnostics).
public struct LoginBudget: Sendable, Equatable {
    public var limits: LoginRateLimiter.Limits
    /// Logins the guard still allows in the current minute and the current 24 hours.
    public var remainingThisMinute: Int
    public var remainingToday: Int
    /// When the next login is allowed, if none is allowed now.
    public var nextAllowed: Date?
    /// Logins in the last 24 hours, and how many of them were silent re-logins.
    public var usedToday: Int
    public var silentToday: Int
    /// The most recent silent re-login.
    public var lastSilent: Date?

    public init(limits: LoginRateLimiter.Limits, remainingThisMinute: Int, remainingToday: Int, nextAllowed: Date?,
                usedToday: Int, silentToday: Int, lastSilent: Date?) {
        self.limits = limits
        self.remainingThisMinute = remainingThisMinute
        self.remainingToday = remainingToday
        self.nextAllowed = nextAllowed
        self.usedToday = usedToday
        self.silentToday = silentToday
        self.lastSilent = lastSilent
    }

    /// Silent re-logins in 24 hours from which the app suggests "Session protection: basic".
    public static let frequentSilentThreshold = 3

    /// Whether the session keeps ending often enough that the server setting is worth a look.
    public var silentReloginsAreFrequent: Bool { silentToday >= Self.frequentSilentThreshold }
}

/// Persistence for the login guard, so the budget survives app relaunches.
public protocol LoginAttemptStore: Sendable {
    func loadAttempts() -> [LoginAttempt]
    func saveAttempts(_ attempts: [LoginAttempt])
}

/// Keeps attempts in memory only (tests, previews).
public final class InMemoryLoginAttemptStore: LoginAttemptStore, @unchecked Sendable {
    private let lock = NSLock()
    private var attempts: [LoginAttempt]

    public init(_ attempts: [LoginAttempt] = []) {
        self.attempts = attempts
    }

    public func loadAttempts() -> [LoginAttempt] {
        lock.withLock { attempts }
    }

    public func saveAttempts(_ attempts: [LoginAttempt]) {
        lock.withLock { self.attempts = attempts }
    }
}

/// Keeps attempts in `UserDefaults` (the app uses its App Group suite so an extension shares the budget).
public struct UserDefaultsLoginAttemptStore: LoginAttemptStore {
    private let suiteName: String?
    private let key: String

    public init(suiteName: String? = nil, key: String = "CWAClient.loginAttempts") {
        self.suiteName = suiteName
        self.key = key
    }

    private var defaults: UserDefaults {
        suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    public func loadAttempts() -> [LoginAttempt] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([LoginAttempt].self, from: data)) ?? []
    }

    public func saveAttempts(_ attempts: [LoginAttempt]) {
        guard let data = try? JSONEncoder().encode(attempts) else { return }
        defaults.set(data, forKey: key)
    }
}

/// Keeps attempts in a JSON file (used by the contract tests, which run as separate processes).
public struct FileLoginAttemptStore: LoginAttemptStore {
    private let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func loadAttempts() -> [LoginAttempt] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([LoginAttempt].self, from: data)) ?? []
    }

    public func saveAttempts(_ attempts: [LoginAttempt]) {
        guard let data = try? JSONEncoder().encode(attempts) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

/// Local guard that keeps the client inside CWA's login rate limit.
///
/// CWA allows 3 logins per minute and 40 per day per username, and the web UI shares that
/// budget, so the defaults stay below it (2 per minute, 30 per day). The guard records an
/// attempt *before* it is sent; a refused attempt surfaces as `CWAError.rateLimited`.
public actor LoginRateLimiter {
    /// Limits applied per username.
    public struct Limits: Sendable, Equatable {
        public var perMinute: Int
        public var perDay: Int

        public init(perMinute: Int, perDay: Int) {
            self.perMinute = perMinute
            self.perDay = perDay
        }

        /// 2 per minute, 30 per day: below CWA's 3 and 40 with room for the web UI.
        public static let `default` = Limits(perMinute: 2, perDay: 30)
    }

    private let store: any LoginAttemptStore
    private let limits: Limits
    private let now: @Sendable () -> Date
    private var serverBlockedUntil: [String: Date] = [:]

    public init(
        store: any LoginAttemptStore = InMemoryLoginAttemptStore(),
        limits: Limits = .default,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.store = store
        self.limits = limits
        self.now = now
    }

    /// Records an attempt for `username`, or throws `CWAError.rateLimited` without recording
    /// when the attempt would exceed the limits.
    public func acquire(for username: String, kind: LoginAttempt.Kind = .explicit) throws {
        let user = username.lowercased()
        let current = now()
        if let blocked = serverBlockedUntil[user], blocked > current {
            throw CWAError.rateLimited(retryAfter: blocked)
        }
        let recent = store.loadAttempts().filter { current.timeIntervalSince($0.date) < 86_400 }
        let mine = recent.filter { $0.username == user }.sorted { $0.date < $1.date }
        let lastMinute = mine.filter { current.timeIntervalSince($0.date) < 60 }
        if lastMinute.count >= limits.perMinute, let oldest = lastMinute.first {
            throw CWAError.rateLimited(retryAfter: oldest.date.addingTimeInterval(60))
        }
        if mine.count >= limits.perDay, let oldest = mine.first {
            throw CWAError.rateLimited(retryAfter: oldest.date.addingTimeInterval(86_400))
        }
        store.saveAttempts(recent + [LoginAttempt(username: user, date: current, kind: kind)])
    }

    /// What is left of the budget for `username` right now.
    public func budget(for username: String) -> LoginBudget {
        let user = username.lowercased()
        let current = now()
        let mine = recentAttempts(for: user).sorted { $0.date < $1.date }
        let lastMinute = mine.filter { current.timeIntervalSince($0.date) < 60 }
        var next: Date?
        if lastMinute.count >= limits.perMinute, let oldest = lastMinute.first { next = oldest.date.addingTimeInterval(60) }
        if mine.count >= limits.perDay, let oldest = mine.first {
            next = max(next ?? .distantPast, oldest.date.addingTimeInterval(86_400))
        }
        if let blocked = serverBlockedUntil[user], blocked > current { next = max(next ?? .distantPast, blocked) }
        let silent = mine.filter { $0.kind == .silent }
        return LoginBudget(
            limits: limits,
            remainingThisMinute: max(0, limits.perMinute - lastMinute.count),
            remainingToday: max(0, limits.perDay - mine.count),
            nextAllowed: next,
            usedToday: mine.count,
            silentToday: silent.count,
            lastSilent: silent.last?.date
        )
    }

    /// Records that the server itself refused a login, so no further attempt is made before `until`.
    public func noteServerRateLimit(for username: String, until: Date) {
        serverBlockedUntil[username.lowercased()] = until
    }

    /// Attempts recorded for `username` in the last 24 hours (for diagnostics and tests).
    public func recentAttempts(for username: String) -> [LoginAttempt] {
        let current = now()
        return store.loadAttempts().filter {
            $0.username == username.lowercased() && current.timeIntervalSince($0.date) < 86_400
        }
    }
}
