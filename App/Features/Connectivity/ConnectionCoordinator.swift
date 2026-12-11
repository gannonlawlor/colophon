import CWAClient
import Foundation
import LibraryStore
import Observation
import os

/// Runs `AddressFailover` for the signed-in profile: probes its addresses, checks an address
/// leads to the same library before using it, switches the session's endpoint, and remembers
/// the result (verified addresses in the profile, the active address for the share extension).
///
/// Triggers: launch and sign-in, network path changes, and the reachability probe (which runs
/// after a request to the active address failed at the network level).
@MainActor
@Observable
final class ConnectionCoordinator {
    /// The address requests go to now.
    private(set) var activeAddress: ServerAddress?
    /// True when the first address is in use (Settings marks the other case).
    private(set) var isUsingPrimary = true
    /// What the last round found per address (Settings, the connection screen).
    private(set) var statuses: [UUID: AddressFailover.Status] = [:]

    /// The profile's addresses changed in a way the app must keep (verified set).
    var onAccountChanged: (@MainActor (StoredAccount) -> Void)?
    /// The active address changed.
    var onSwitch: (@MainActor (ServerAddress) -> Void)?
    /// No checked address answers, but this one would after a web sign-in there.
    var onSignInNeeded: (@MainActor (ServerAddress) -> Void)?
    /// The address a web sign-in is needed at (see `onSignInNeeded`), until a round no longer asks.
    private(set) var signInAddress: ServerAddress?

    private(set) var account: StoredAccount?
    private(set) var endpoint: ServerEndpoint?
    private var machine = AddressFailover(order: [], active: nil, verified: [])
    private var round: Task<Void, Never>?
    private let transport: any HTTPTransport
    private let rateLimiter: LoginRateLimiter
    private let credentials: any CredentialProvider
    private let sharedDefaults: UserDefaults?
    private let probeTimeout: TimeInterval
    /// The library version and books the same-library check compares with.
    var expectedVersion: () -> ServerVersion? = { nil }
    var knownBooks: () -> [Int: String] = { [:] }
    private let logger = Logger(subsystem: "com.jackabee.colophon", category: "Connection")

    /// - Parameters:
    ///   - transport: the raw shared transport (not the reachability wrapper: probes must go out
    ///     while the server is marked unavailable).
    init(transport: any HTTPTransport, rateLimiter: LoginRateLimiter, credentials: any CredentialProvider,
         sharedDefaults: UserDefaults?, probeTimeout: TimeInterval = AddressProbe.defaultTimeout) {
        self.transport = transport
        self.rateLimiter = rateLimiter
        self.credentials = credentials
        self.sharedDefaults = sharedDefaults
        self.probeTimeout = probeTimeout
    }

    /// Whether there is anything to choose between.
    var hasAlternatives: Bool { (account?.addresses.count ?? 0) > 1 }

    /// The endpoint for a profile: the last active address when it is still in the list (so a
    /// relaunch on the same network does not start with a failing request), else the first.
    func makeEndpoint(for account: StoredAccount) throws -> ServerEndpoint {
        let remembered = account.address(ActiveAddressRecord.load(defaults: sharedDefaults))
        let start = remembered.flatMap { account.verifiedAddressIDs.contains($0.id) && $0.isAllowed ? $0 : nil } ?? account.primary
        let endpoint = ServerEndpoint(try start.configuration(), addressID: start.id)
        adopt(account, endpoint: endpoint)
        return endpoint
    }

    /// Follows `account` (also after its addresses were edited) on `endpoint`.
    func adopt(_ account: StoredAccount, endpoint: ServerEndpoint) {
        let previous = self.account
        self.account = account
        self.endpoint = endpoint
        let active = account.address(endpoint.activeAddressID) ?? account.primary
        if previous?.addresses.map(\.id) != account.addresses.map(\.id) || previous?.verifiedAddressIDs != account.verifiedAddressIDs {
            // A new profile, or its list changed: start from what it says now (statuses are re-learnt
            // by the next round). A round already running finishes with the old list.
            machine = AddressFailover(order: account.addresses.map(\.id), active: active.id, verified: account.verifiedAddressIDs)
        }
        // Headers or URL of the active address may have been edited: apply them now.
        if let current = account.address(endpoint.activeAddressID), let configuration = try? current.configuration() {
            endpoint.activate(configuration, addressID: current.id)
        }
        publish()
    }

    /// Signed out.
    func reset() {
        round?.cancel()
        round = nil
        account = nil
        endpoint = nil
        machine = AddressFailover(order: [], active: nil, verified: [])
        statuses = [:]
        activeAddress = nil
        isUsingPrimary = true
        ActiveAddressRecord.save(nil, defaults: sharedDefaults)
    }

    // MARK: - Triggers

    /// Runs a round now (launch, sign-in, edits) and waits for it.
    func evaluate() async {
        await trigger(.evaluate)
    }

    /// The network path changed: the best address may be different now.
    func pathChanged() {
        guard hasAlternatives else { return }
        Task { await trigger(.pathChanged) }
    }

    /// A reverse proxy at the active address answered for the server (502/503/504): the server
    /// behind it does not answer there, so another address may be better (seen with oauth2-proxy
    /// stopped behind Caddy). At most one round per 15 seconds, however many requests fail.
    func activeAddressAnsweredWithProxyError(now: Date = Date()) {
        guard hasAlternatives, let active = endpoint?.activeAddressID else { return }
        if let last = lastProxyErrorRound, now.timeIntervalSince(last) < 15 { return }
        lastProxyErrorRound = now
        Task { await trigger(.requestFailed(address: active)) }
    }
    private var lastProxyErrorRound: Date?

    /// For the reachability probe: runs a round and says whether the active address answers.
    /// `nil` means usable; otherwise the active address's problem as a URL error.
    func probeForReachability() async -> URLError? {
        guard let active = endpoint?.activeAddressID else { return URLError(.cannotConnectToHost) }
        await trigger(.requestFailed(address: active))
        guard let current = endpoint?.activeAddressID else { return URLError(.cannotConnectToHost) }
        switch machine.status(of: current) {
        case .usable: return nil
        case .unusable(let problem): return Self.urlError(for: problem)
        default: return URLError(.cannotConnectToHost)
        }
    }

    private func trigger(_ event: AddressFailover.Event) async {
        if let round {
            _ = machine.handle(event) // folded into the running round
            await round.value
            return
        }
        let effects = machine.handle(event)
        guard !effects.isEmpty else { return }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.run(effects)
        }
        round = task
        await task.value
        round = nil
    }

    private func run(_ initial: [AddressFailover.Effect]) async {
        var effects = initial
        var askedForSignIn = false
        var decided = false
        while !effects.isEmpty, !Task.isCancelled {
            let effect = effects.removeFirst()
            switch effect {
            case .signInNeeded: askedForSignIn = true; decided = true
            case .activate, .noneUsable: decided = true
            case .probeAll, .verify: break
            }
            effects += await perform(effect)
            publish()
        }
        if decided, !askedForSignIn { signInAddress = nil }
    }

    private func perform(_ effect: AddressFailover.Effect) async -> [AddressFailover.Effect] {
        guard let account else { return [] }
        switch effect {
        case .probeAll:
            logger.notice("Checking \(account.addresses.count, privacy: .public) addresses")
            let results = await probeAll(account.addresses)
            return machine.handle(.probed(results))
        case .verify(let id):
            guard let address = account.address(id) else { return machine.handle(.verificationFailed(id, "removed")) }
            logger.notice("Checking that address \(account.addresses.firstIndex(of: address) ?? -1, privacy: .public) leads to the same library")
            return machine.handle(await verify(address))
        case .activate(let id):
            guard let address = account.address(id), let configuration = try? address.configuration() else { return [] }
            endpoint?.activate(configuration, addressID: id)
            ActiveAddressRecord.save(id, defaults: sharedDefaults)
            logger.notice("Using address \(account.addresses.firstIndex(of: address) ?? -1, privacy: .public) of \(account.addresses.count, privacy: .public)")
            onSwitch?(address)
            return []
        case .noneUsable:
            logger.notice("No address answered")
            return []
        case .signInNeeded(let id):
            guard let address = account.address(id) else { return [] }
            logger.notice("Address \(account.addresses.firstIndex(of: address) ?? -1, privacy: .public) needs its own sign-in")
            signInAddress = address
            if account.signIn == .browser { onSignInNeeded?(address) }
            return []
        }
    }

    private func probeAll(_ addresses: [ServerAddress]) async -> [UUID: AddressProbeResult] {
        let transport = self.transport
        let timeout = probeTimeout
        return await withTaskGroup(of: (UUID, AddressProbeResult).self) { group in
            for address in addresses {
                group.addTask {
                    guard address.isAllowed else {
                        // Plain HTTP to another machine that the user has not accepted.
                        return (address.id, AddressProbeResult(answered: false, version: nil, problem: .plainHTTPNotAllowed, latency: 0))
                    }
                    guard let configuration = try? address.configuration() else {
                        return (address.id, AddressProbeResult(answered: false, version: nil,
                                                               problem: .notCWA("not a valid address"), latency: 0))
                    }
                    return (address.id, await AddressProbe.run(configuration, transport: transport, timeout: timeout))
                }
            }
            var results: [UUID: AddressProbeResult] = [:]
            for await (id, result) in group { results[id] = result }
            return results
        }
    }

    /// Signs in at `address` (sharing the cookie storage, so the session carries over when it
    /// becomes active) and compares the library with the local one.
    private func verify(_ address: ServerAddress) async -> AddressFailover.Event {
        do {
            let signIn = account?.signIn ?? .password
            let client = CWAClient(session: CWASession(
                configuration: try address.configuration(), transport: transport,
                credentialProvider: signIn == .password ? credentials : nil, rateLimiter: rateLimiter,
                basicPolicy: signIn.basicPolicy
            ))
            let verdict = try await client.sameServerVerdict(expectedVersion: expectedVersion(), known: knownBooks())
            switch verdict {
            case .same, .sameLibraryNewVersion:
                if var account {
                    account.verifiedAddressIDs.insert(address.id)
                    self.account = account
                    onAccountChanged?(account)
                }
            case .differentLibrary(let reason):
                logger.error("An address leads to another library: \(reason, privacy: .private)")
            case .undecided(let reason):
                logger.notice("Could not check an address: \(reason, privacy: .private)")
            }
            return .verified(address.id, verdict)
        } catch CWAError.unauthorized where account?.signIn == .browser {
            // The web sign-in's cookies belong to the other address's host.
            return .needsSignIn(address.id)
        } catch {
            logger.notice("Could not sign in at an address to check it: \(String(describing: error), privacy: .private)")
            return .verificationFailed(address.id, AppModel.message(for: error))
        }
    }

    private func publish() {
        guard let account else { return }
        let active = account.address(endpoint?.activeAddressID) ?? account.primary
        if activeAddress != active { activeAddress = active }
        let primary = active.id == account.primary.id
        if isUsingPrimary != primary { isUsingPrimary = primary }
        var next: [UUID: AddressFailover.Status] = [:]
        for address in account.addresses { next[address.id] = machine.status(of: address.id) }
        if statuses != next { statuses = next }
    }

    static func urlError(for problem: AddressProbeResult.Problem?) -> URLError {
        switch problem {
        case .nameNotFound?: URLError(.cannotFindHost)
        case .offline?: URLError(.notConnectedToInternet)
        case .tls?: URLError(.secureConnectionFailed)
        default: URLError(.cannotConnectToHost)
        }
    }
}
