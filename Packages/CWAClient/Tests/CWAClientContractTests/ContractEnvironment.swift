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
    }

    static let repoRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    static let cacheDirectory = repoRoot.appendingPathComponent(".cache")
    static let cookieFile = cacheDirectory.appendingPathComponent("contract-cookies.plist")
    static let attemptsFile = cacheDirectory.appendingPathComponent("contract-login-attempts.json")
    static let probeCookieFile = cacheDirectory.appendingPathComponent("contract-probe-cookies.plist")
    static let probeAttemptsFile = cacheDirectory.appendingPathComponent("contract-probe-login-attempts.json")

    /// True when the probe account is configured too.
    static var hasProbe: Bool { isAvailable && settings?.probe != nil }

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
        return Settings(url: url, credentials: Credentials(username: user, password: password), probe: probe)
    }()

    /// True when the suite is configured and the server answers `/health` within 3 seconds.
    static let isAvailable: Bool = {
        guard let settings, let url = URL(string: settings.url + "/health") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        let box = ResultBox()
        let semaphore = DispatchSemaphore(value: 0)
        URLSession(configuration: .ephemeral).dataTask(with: request) { _, response, _ in
            box.ok = (response as? HTTPURLResponse)?.statusCode == 200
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
    static let shared = ContractContext(probe: false)
    /// The `probe` account, with its own cookies and login budget.
    static let probe = ContractContext(probe: true)

    private let isProbe: Bool
    private var cached: CWAClient?
    private var storage: HTTPCookieStorage?

    init(probe: Bool) {
        isProbe = probe
    }

    private var cookieFile: URL { isProbe ? ContractEnvironment.probeCookieFile : ContractEnvironment.cookieFile }

    func client() throws -> CWAClient {
        if let cached { return cached }
        guard let settings = ContractEnvironment.settings else { throw ContractError.notConfigured }
        let credentials: Credentials
        if isProbe {
            guard let probe = settings.probe else { throw ContractError.notConfigured }
            credentials = probe
        } else {
            credentials = settings.credentials
        }
        let storage = URLSessionConfiguration.ephemeral.httpCookieStorage ?? HTTPCookieStorage.shared
        restoreCookies(into: storage)
        let client = CWAClient(
            configuration: try ServerConfiguration(serverURL: settings.url, userAgent: "Colophon-ContractTests/1"),
            credentialProvider: StaticCredentialProvider(credentials),
            rateLimiter: LoginRateLimiter(store: FileLoginAttemptStore(
                url: isProbe ? ContractEnvironment.probeAttemptsFile : ContractEnvironment.attemptsFile)),
            cookieStorage: storage
        )
        self.cached = client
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
