import Foundation
@testable import CWAClient

/// Settings and the shared, logged-in client for the contract suite.
///
/// The suite is opt-in: it runs only when `CWA_CONTRACT_URL`, `CWA_CONTRACT_USER` and
/// `CWA_CONTRACT_PASSWORD` are set (scripts/test-contract.sh reads them from `.env.test`) and
/// the server answers `/health`. It refuses any host other than 127.0.0.1/localhost.
///
/// Login budget: cookies persist in `.cache/contract-cookies.plist` and login attempts in
/// `.cache/contract-login-attempts.json`, so a run normally reuses the previous session and
/// logs in at most once (through the client's own silent re-login and rate-limit guard).
enum ContractEnvironment {
    struct Settings: Sendable {
        let url: String
        let credentials: Credentials
        /// The `probe` account (no edit, delete or shelf-editing roles), for refusal tests.
        let probe: Credentials?
        /// The `admin` account (read-only uses here: the capability probes).
        let admin: Credentials?
        /// The library-shapes `restricted` account (test-server/shapes.py), when set.
        let restricted: Credentials?
    }

    static let repoRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    /// `CWA_CONTRACT_CACHE_DIR` gives a version-matrix run its own sessions (test-server/matrix.sh).
    static let cacheDirectory = ProcessInfo.processInfo.environment["CWA_CONTRACT_CACHE_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        ?? repoRoot.appendingPathComponent(".cache")
    static let cookieFile = cacheDirectory.appendingPathComponent("contract-cookies.plist")
    static let attemptsFile = cacheDirectory.appendingPathComponent("contract-login-attempts.json")
    static let probeCookieFile = cacheDirectory.appendingPathComponent("contract-probe-cookies.plist")
    static let probeAttemptsFile = cacheDirectory.appendingPathComponent("contract-probe-login-attempts.json")
    /// Shared with UploadKit's contract suite (same files, same User-Agent), so one admin session serves both.
    static let adminCookieFile = cacheDirectory.appendingPathComponent("contract-admin-cookies.plist")
    static let adminAttemptsFile = cacheDirectory.appendingPathComponent("contract-admin-login-attempts.json")
    static let restrictedCookieFile = cacheDirectory.appendingPathComponent("contract-restricted-cookies.plist")
    static let restrictedAttemptsFile = cacheDirectory.appendingPathComponent("contract-restricted-login-attempts.json")

    /// The CWA version the server under test runs: `CWA_CONTRACT_VERSION` (an image tag, set by
    /// scripts/test-contract.sh for a version-matrix run), otherwise the tested version.
    static let expectedVersion: ServerVersion = ProcessInfo.processInfo.environment["CWA_CONTRACT_VERSION"]
        .flatMap { ServerVersion($0) } ?? .tested

    /// CWA 5 and later: everything through `/api/v1` (docs/API_NOTES.md §18).
    static let usesJSONAPI = expectedVersion.usesJSONAPI

    /// True when the probe account is configured too.
    static var hasProbe: Bool { isAvailable && settings?.probe != nil }

    /// True when the admin account is configured too.
    static var hasAdmin: Bool { isAvailable && settings?.admin != nil }

    static let settings: Settings? = {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["CWA_CONTRACT_URL"], let user = env["CWA_CONTRACT_USER"],
              let password = env["CWA_CONTRACT_PASSWORD"], !url.isEmpty
        else { return nil }
        guard let host = URL(string: url)?.host, ["127.0.0.1", "localhost"].contains(host) else { return nil }
        var probe: Credentials?
        if let probeUser = env["CWA_CONTRACT_PROBE_USER"], let probePassword = env["CWA_CONTRACT_PROBE_PASSWORD"], !probeUser.isEmpty {
            probe = Credentials(username: probeUser, password: probePassword)
        }
        var admin: Credentials?
        if let adminUser = env["CWA_CONTRACT_ADMIN_USER"], let adminPassword = env["CWA_CONTRACT_ADMIN_PASSWORD"], !adminUser.isEmpty {
            admin = Credentials(username: adminUser, password: adminPassword)
        }
        var restricted: Credentials?
        if let name = env["CWA_CONTRACT_RESTRICTED_USER"], let secret = env["CWA_CONTRACT_RESTRICTED_PASSWORD"], !name.isEmpty {
            restricted = Credentials(username: name, password: secret)
        }
        return Settings(url: url, credentials: Credentials(username: user, password: password), probe: probe, admin: admin,
                        restricted: restricted)
    }()

    /// True when the suite is configured and the server answers `/health` within 3 seconds.
    /// Stock Calibre-Web has no `/health`: it answers 404 (docs/API_NOTES.md §17).
    private static let isCalibreWeb = ProcessInfo.processInfo.environment["CWA_CONTRACT_VERSION"]?.hasPrefix("Calibre-Web/") == true

    static let isAvailable: Bool = {
        guard let settings, let url = URL(string: settings.url + "/health") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        let box = ResultBox()
        let semaphore = DispatchSemaphore(value: 0)
        URLSession(configuration: .ephemeral).dataTask(with: request) { data, response, _ in
            // 503 with CWA's status JSON is a "degraded" CWA: 3.1.4 always answers so (docs/COMPATIBILITY.md).
            let status = (response as? HTTPURLResponse)?.statusCode
            box.ok = status == 200 || (status == 404 && isCalibreWeb) || (status == 503 && data.map { String(decoding: $0, as: UTF8.self).contains("\"version\"") } == true)
            semaphore.signal()
        }.resume()
        _ = semaphore.wait(timeout: .now() + 5)
        return box.ok
    }()

    private final class ResultBox: @unchecked Sendable {
        var ok = false
    }
}

/// One client for the whole suite, with cookies restored from and saved to disk.
actor ContractContext {
    enum Account {
        case editor, probe, admin, restricted
    }

    static let shared = ContractContext(.editor)
    /// The `probe` account, with its own cookies and login budget.
    static let probe = ContractContext(.probe)
    /// The `admin` account, sharing UploadKit's contract session.
    static let admin = ContractContext(.admin)
    /// The library-shapes `restricted` account, with its own cookies and login budget.
    static let restricted = ContractContext(.restricted)

    private let account: Account
    /// Every request this account's client sent in this process, as "METHOD /path".
    nonisolated let log = RequestLog()
    private var cached: CWAClient?
    private var storage: HTTPCookieStorage?

    init(_ account: Account) {
        self.account = account
    }

    private var cookieFile: URL {
        switch account {
        case .editor: ContractEnvironment.cookieFile
        case .probe: ContractEnvironment.probeCookieFile
        case .admin: ContractEnvironment.adminCookieFile
        case .restricted: ContractEnvironment.restrictedCookieFile
        }
    }

    private var attemptsFile: URL {
        switch account {
        case .editor: ContractEnvironment.attemptsFile
        case .probe: ContractEnvironment.probeAttemptsFile
        case .admin: ContractEnvironment.adminAttemptsFile
        case .restricted: ContractEnvironment.restrictedAttemptsFile
        }
    }

    func client() async throws -> CWAClient {
        if let cached { return cached }
        let client = try makeClient()
        // The app reads the version when it connects; it decides how the server is spoken to.
        _ = try await client.serverVersion()
        cached = client
        return client
    }

    private func makeClient() throws -> CWAClient {
        guard let settings = ContractEnvironment.settings else { throw ContractError.notConfigured }
        let credentials: Credentials
        switch account {
        case .editor:
            credentials = settings.credentials
        case .probe:
            guard let probe = settings.probe else { throw ContractError.notConfigured }
            credentials = probe
        case .admin:
            guard let admin = settings.admin else { throw ContractError.notConfigured }
            credentials = admin
        case .restricted:
            guard let restricted = settings.restricted else { throw ContractError.notConfigured }
            credentials = restricted
        }
        let storage = URLSessionConfiguration.ephemeral.httpCookieStorage ?? HTTPCookieStorage.shared
        restoreCookies(into: storage)
        let client = CWAClient(session: CWASession(
            configuration: try ServerConfiguration(serverURL: settings.url, userAgent: "Colophon-ContractTests/1"),
            transport: RecordingTransport(URLSessionTransport(cookieStorage: storage), log: log),
            credentialProvider: StaticCredentialProvider(credentials),
            rateLimiter: LoginRateLimiter(store: FileLoginAttemptStore(url: attemptsFile))
        ))
        self.storage = storage
        return client
    }

    /// Writes the current cookies so the next run reuses the session.
    func saveCookies() {
        guard let cookies = storage?.cookies else { return }
        let properties = cookies.compactMap { cookie -> [String: Any]? in
            cookie.properties.map { Dictionary(uniqueKeysWithValues: $0.map { ($0.key.rawValue, $0.value) }) }
        }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: properties, format: .binary, options: 0) else { return }
        try? FileManager.default.createDirectory(at: ContractEnvironment.cacheDirectory, withIntermediateDirectories: true)
        try? data.write(to: cookieFile, options: .atomic)
    }

    private func restoreCookies(into storage: HTTPCookieStorage) {
        guard let data = try? Data(contentsOf: cookieFile),
              let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]]
        else { return }
        for entry in list {
            let properties = Dictionary(uniqueKeysWithValues: entry.map { (HTTPCookiePropertyKey($0.key), $0.value) })
            if let cookie = HTTPCookie(properties: properties) { storage.setCookie(cookie) }
        }
    }

    enum ContractError: Error {
        case notConfigured
    }
}

/// The requests a contract client sent, so a test can prove what it did not send (a POST, a login).
final class RequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []

    func append(_ entry: String) { lock.withLock { entries.append(entry) } }
    var all: [String] { lock.withLock { entries } }
}

/// The real transport, recording each request's method and path.
struct RecordingTransport: HTTPTransport {
    let inner: any HTTPTransport
    let log: RequestLog

    init(_ inner: any HTTPTransport, log: RequestLog) {
        self.inner = inner
        self.log = log
    }

    private func record(_ request: URLRequest) {
        log.append("\(request.httpMethod ?? "GET") \(request.url?.path(percentEncoded: true) ?? "?")")
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        record(request)
        return try await inner.send(request)
    }

    func clearCookies() async { await inner.clearCookies() }
    func clearCookies(forHost host: String) async { await inner.clearCookies(forHost: host) }
    func addCookies(_ cookies: [HTTPCookie]) async { await inner.addCookies(cookies) }
    func cookies(forHost host: String) async -> [HTTPCookie] { await inner.cookies(forHost: host) }
    func download(_ request: URLRequest, progress: @escaping DownloadProgressHandler) async throws -> (HTTPResponse, URL) {
        record(request)
        return try await inner.download(request, progress: progress)
    }
}
