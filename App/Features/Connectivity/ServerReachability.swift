import CWAClient
import Foundation
import Network
import Observation
import os

/// Whether the server can be used right now. "Signed out" is a separate matter (the app's route):
/// an unreachable server never signs anyone out and never spends a login attempt.
enum ServerAvailability: Equatable, Sendable {
    /// Requests go through.
    case available
    /// A request failed at the network level; a probe of `/health` decides. Requests still go through.
    case checking
    /// The server is unreachable (or the device is offline). Requests fail at once on the device,
    /// except the `/health` probe, until a probe succeeds.
    case unavailable(UnavailableReason, since: Date)

    var isUnavailable: Bool {
        if case .unavailable = self { return true }
        return false
    }

    /// The state without the failure text (which can name the server), for logs.
    var logName: String {
        switch self {
        case .available: "available"
        case .checking: "checking"
        case .unavailable(.deviceOffline, _): "unavailable (device offline)"
        case .unavailable(.serverUnreachable, _): "unavailable (server unreachable)"
        }
    }
}

enum UnavailableReason: Equatable, Sendable {
    /// The device has no usable network path.
    case deviceOffline
    /// The device is online but the server did not answer.
    case serverUnreachable(String)
}

/// The offline state machine, without timers or I/O (unit-tested). The coordinator feeds it
/// events and carries out the effects it returns.
struct ReachabilityMachine: Equatable {
    enum Event: Equatable {
        /// A real request got an answer (any HTTP status).
        case requestSucceeded
        /// A request failed before an answer arrived.
        case requestFailed(deviceOffline: Bool, message: String)
        /// The system's network path changed.
        case pathChanged(satisfied: Bool)
        case probeSucceeded
        case probeFailed(deviceOffline: Bool, message: String)
        /// The back-off timer fired, the app came to the foreground, or the user tapped Retry.
        case retry
    }

    enum Effect: Equatable {
        /// Ask `/health` now.
        case probe
        /// Fire `.retry` after this many seconds.
        case scheduleRetry(TimeInterval)
        /// The server is back after being unavailable: resume syncs, uploads and jobs.
        case recovered
    }

    private(set) var availability: ServerAvailability = .available
    /// Failed probes in a row (drives the back-off).
    private(set) var failedProbes = 0
    /// Set once the machine has been `unavailable`; recovery is announced only then.
    private var wasUnavailable = false
    /// When the current outage began (kept through re-checks).
    private var outageStart: Date?

    /// 5, 10, 20, 40, then every 60 seconds.
    static func backoff(afterFailures failures: Int) -> TimeInterval {
        min(60, 5 * pow(2, Double(max(0, failures - 1))))
    }

    mutating func handle(_ event: Event, now: Date) -> [Effect] {
        switch event {
        case .requestSucceeded, .probeSucceeded:
            let announce = wasUnavailable
            availability = .available
            failedProbes = 0
            wasUnavailable = false
            outageStart = nil
            return announce ? [.recovered] : []

        case .requestFailed:
            guard availability == .available else { return [] }
            availability = .checking
            return [.probe]

        case .pathChanged(let satisfied):
            if !satisfied {
                if case .unavailable(.deviceOffline, _) = availability { return [] }
                availability = .unavailable(.deviceOffline, since: since(now))
                wasUnavailable = true
                return []
            }
            guard availability != .available else { return [] }
            availability = .checking
            return [.probe]

        case .probeFailed(let deviceOffline, let message):
            failedProbes += 1
            availability = .unavailable(deviceOffline ? .deviceOffline : .serverUnreachable(message), since: since(now))
            wasUnavailable = true
            return [.scheduleRetry(Self.backoff(afterFailures: failedProbes))]

        case .retry:
            guard availability.isUnavailable else { return [] }
            availability = .checking
            return [.probe]
        }
    }

    private mutating func since(_ now: Date) -> Date {
        if let outageStart { return outageStart }
        outageStart = now
        return now
    }
}

/// Shared between the transport (any thread) and the coordinator (main actor): whether to fail
/// requests at once, and where to report what requests saw.
final class ReachabilityReporter: @unchecked Sendable {
    private let lock = NSLock()
    private var failFast = false
    private var available = true
    private var handler: (@Sendable (ReachabilityMachine.Event) -> Void)?
    private var proxyErrorHandler: (@Sendable () -> Void)?
    /// Debug/UI tests (`COLOPHON_UITEST_UNREACHABLE=1`): every request fails as if the server
    /// were down, the `/health` probe included.
    let simulatesUnreachableServer: Bool

    init(simulatesUnreachableServer: Bool = false) {
        self.simulatesUnreachableServer = simulatesUnreachableServer
    }

    var isFailingFast: Bool { lock.withLock { failFast } }

    func update(availability: ServerAvailability) {
        lock.withLock {
            failFast = availability.isUnavailable
            available = availability == .available
        }
    }

    func setHandler(_ handler: (@Sendable (ReachabilityMachine.Event) -> Void)?) {
        lock.withLock { self.handler = handler }
    }

    func reportSuccess() {
        // Only interesting while not available (keeps cover loads from hopping to the main actor).
        let (isAvailable, handler) = lock.withLock { (available, self.handler) }
        guard !isAvailable else { return }
        handler?(.requestSucceeded)
    }

    /// A reverse proxy answered for the server (502, 503, 504): the network path works, but the
    /// server behind it does not answer there. Another address of the profile may (failover).
    func setProxyErrorHandler(_ handler: (@Sendable () -> Void)?) {
        lock.withLock { proxyErrorHandler = handler }
    }

    func reportProxyError() {
        let handler = lock.withLock { proxyErrorHandler }
        handler?()
    }

    func reportFailure(_ error: URLError) {
        let handler = lock.withLock { self.handler }
        handler?(.requestFailed(deviceOffline: ReachabilityTransport.isDeviceOffline(error), message: error.localizedDescription))
    }
}

/// Wraps the app's transport: reports reachability, and while the server is unavailable fails
/// requests at once (no waiting for timeouts, and no request that could lead to a login).
/// The `/health` probe always goes through.
struct ReachabilityTransport: HTTPTransport {
    let inner: any HTTPTransport
    let reporter: ReachabilityReporter

    static func isProbe(_ request: URLRequest) -> Bool {
        request.url?.path.hasSuffix("/health") == true
    }

    /// Failures that say nothing reached the server (as opposed to TLS or protocol problems).
    static func isReachabilityFailure(_ error: URLError) -> Bool {
        [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .cannotConnectToHost, .cannotFindHost,
         .dnsLookupFailed, .timedOut, .internationalRoamingOff, .callIsActive].contains(error.code)
    }

    /// What a reverse proxy answers when the server behind it is down (Caddy, nginx: 502;
    /// Traefik: 502/503; a timeout: 504). CWA itself answers 503 only from `/health`.
    static func isProxyError(_ status: Int) -> Bool {
        [502, 503, 504].contains(status)
    }

    static func isDeviceOffline(_ error: URLError) -> Bool {
        [.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff].contains(error.code)
    }

    private func gate(_ request: URLRequest) throws -> Bool {
        let probe = Self.isProbe(request)
        if reporter.simulatesUnreachableServer {
            // As if the server were down: reported like a real failure.
            let error = URLError(.cannotConnectToHost)
            if !probe, !reporter.isFailingFast { reporter.reportFailure(error) }
            throw error
        }
        if !probe, reporter.isFailingFast { throw URLError(.cannotConnectToHost) }
        return probe
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let probe = try gate(request)
        do {
            let response = try await inner.send(request)
            if !probe {
                reporter.reportSuccess()
                if Self.isProxyError(response.statusCode) { reporter.reportProxyError() }
            }
            return response
        } catch let error as URLError where Self.isReachabilityFailure(error) {
            if !probe { reporter.reportFailure(error) }
            throw error
        }
    }

    func download(_ request: URLRequest, progress: @escaping DownloadProgressHandler) async throws -> (HTTPResponse, URL) {
        let probe = try gate(request)
        do {
            let result = try await inner.download(request, progress: progress)
            if !probe {
                reporter.reportSuccess()
                if Self.isProxyError(result.0.statusCode) { reporter.reportProxyError() }
            }
            return result
        } catch let error as URLError where Self.isReachabilityFailure(error) {
            if !probe { reporter.reportFailure(error) }
            throw error
        }
    }

    func clearCookies() async {
        await inner.clearCookies()
    }

    func clearCookies(forHost host: String) async {
        await inner.clearCookies(forHost: host)
    }

    func cookies(forHost host: String) async -> [HTTPCookie] {
        await inner.cookies(forHost: host)
    }

    func addCookies(_ cookies: [HTTPCookie]) async {
        await inner.addCookies(cookies)
    }
}

/// The app's view of the server's reachability: runs the state machine, probes `/health` with
/// back-off, follows the system's network path, and announces recovery.
@MainActor
@Observable
final class ServerReachability {
    private(set) var availability: ServerAvailability = .available
    /// The current path is Wi-Fi or wired (not cellular, not Low Data Mode). `true` until known.
    private(set) var isOnUnmeteredNetwork = true
    /// Low Data Mode is on for the current network; readable from any thread (the background
    /// details pass asks before each request).
    nonisolated let lowDataMode = OSAllocatedUnfairLock(initialState: false)

    /// Asks the server's `/health`; `nil` means "answered". Set per signed-in session.
    var probe: (@MainActor () async -> URLError?)?
    /// After a failed probe: whether iOS's Local Network privilege is what stops the app
    /// (`LocalNetworkAccess.check` on the address in use). Set per signed-in session.
    var checkLocalNetwork: (@MainActor () async -> LocalNetworkAccess)?
    /// What that check found during the current outage (`.unknown` while available).
    private(set) var localNetwork: LocalNetworkAccess = .unknown
    /// The host of the address in use may be on the local network (for the banner's hint).
    var serverMayBeLocal: (@MainActor () -> Bool)?
    /// Called once when the server is back after being unavailable.
    var onRecovered: (@MainActor () -> Void)?
    /// Called when the system's network path changes while it is usable (failover between addresses).
    var onPathChange: (@MainActor () -> Void)?
    /// Injectable sleep (tests).
    var sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    var now: () -> Date = Date.init

    let reporter: ReachabilityReporter
    private var machine = ReachabilityMachine()
    private var retryTask: Task<Void, Never>?
    private var probeTask: Task<Void, Never>?
    private var pathMonitor: NWPathMonitor?
    private let logger = Logger(subsystem: "com.jackabee.colophon", category: "Reachability")

    init(reporter: ReachabilityReporter) {
        self.reporter = reporter
        reporter.setHandler { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
    }

    var isAvailable: Bool { !availability.isUnavailable }

    /// The reason write controls are off, or `nil` when they can be used.
    var writeBlockReason: String? {
        switch availability {
        case .available, .checking: nil
        case .unavailable(.deviceOffline, _): "You’re offline. Changes need the server."
        case .unavailable(.serverUnreachable, _): "The server can’t be reached. Changes need the server."
        }
    }

    /// Starts following the system's network path (call once).
    func startMonitoringPath() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            let unmetered = !path.isExpensive && !path.isConstrained
            self?.lowDataMode.withLock { $0 = path.isConstrained }
            Task { @MainActor in
                guard let self else { return }
                self.isOnUnmeteredNetwork = unmetered
                self.handle(.pathChanged(satisfied: satisfied))
                if satisfied { self.onPathChange?() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.jackabee.colophon.path"))
        pathMonitor = monitor
    }

    /// Retry now (Retry button, app foreground).
    func retry() {
        handle(.retry)
    }

    /// Back to a clean state (sign-out).
    func reset() {
        retryTask?.cancel()
        probeTask?.cancel()
        machine = ReachabilityMachine()
        publish()
    }

    func handle(_ event: ReachabilityMachine.Event) {
        let effects = machine.handle(event, now: now())
        publish()
        for effect in effects {
            switch effect {
            case .probe:
                runProbe()
            case .scheduleRetry(let delay):
                retryTask?.cancel()
                let sleep = self.sleep
                retryTask = Task { [weak self] in
                    do { try await sleep(delay) } catch { return }
                    self?.handle(.retry)
                }
            case .recovered:
                retryTask?.cancel()
                logger.info("Server reachable again")
                onRecovered?()
            }
        }
    }

    private func publish() {
        if machine.availability == .available, localNetwork != .unknown { localNetwork = .unknown }
        if availability != machine.availability {
            logger.info("Server availability: \(self.machine.availability.logName, privacy: .public)")
        }
        availability = machine.availability
        reporter.update(availability: availability)
    }

    private func runProbe() {
        guard probeTask == nil else { return }
        guard let probe else {
            // Nothing to ask (signed out): assume reachable; the next request decides again.
            handle(.probeSucceeded)
            return
        }
        probeTask = Task { [weak self] in
            let failure = await probe()
            guard let self else { return }
            self.probeTask = nil
            if let failure {
                // A denied Local Network privilege looks like any other failure (Apple documents
                // no URLSession error for it); the check tells it apart.
                if let check = self.checkLocalNetwork { self.localNetwork = await check() }
                self.handle(.probeFailed(deviceOffline: ReachabilityTransport.isDeviceOffline(failure), message: failure.localizedDescription))
            } else {
                self.handle(.probeSucceeded)
            }
        }
    }
}

extension CWAClient {
    /// `/health` for the reachability probe: `nil` when the server answered at all (any status:
    /// a reverse proxy error page still means the network path works), otherwise the network error.
    func probeReachability() async -> URLError? {
        do {
            _ = try await session.send(HTTPRequest(path: "/health", auth: .none, expects: .any, timeout: 10))
            return nil
        } catch CWAError.network(let failure) {
            return URLError(URLError.Code(rawValue: failure.code))
        } catch {
            return nil
        }
    }
}
