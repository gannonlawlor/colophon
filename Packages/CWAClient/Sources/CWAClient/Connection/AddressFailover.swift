import Foundation

/// Chooses which of a profile's addresses to use, without timers or I/O (unit-tested). The
/// app's coordinator feeds it events and carries out the effects it returns.
///
/// Rules:
/// - The first address in the user's order whose quick probe answered as CWA is used. A checked
///   address whose sign-in gateway answered the probe counts as answering (see `answers`).
/// - An address is used only after it was verified to lead to the same library (once; the
///   verified set is persisted with the profile). One that leads to another library is never used.
/// - Everything is re-evaluated when the network path changes, when a request to the active
///   address fails at the network level, and when the list changes. A better (earlier) address
///   that becomes reachable is switched back to at the next evaluation.
/// - When no address answers, the active one stays as it is (the reachability machinery shows
///   the server as unavailable and retries).
/// - A web-page sign-in's session belongs to one host. When no checked address answers and
///   another address answers but has no session (its check was refused, or its gateway answered
///   and it was never checked), the machine asks for a sign-in there (`.signInNeeded`) instead of
///   using it unchecked; the check runs again once the user has signed in.
public struct AddressFailover: Sendable, Equatable {
    public enum Event: Sendable, Equatable {
        /// Launch, sign-in, foreground, or the reachability retry.
        case evaluate
        /// The system's network path changed (and is usable).
        case pathChanged
        /// A request to `address` failed before any answer arrived.
        case requestFailed(address: UUID)
        /// The probes of every address finished.
        case probed([UUID: AddressProbeResult])
        /// The same-library check of `address` finished.
        case verified(UUID, SameServerCheck.Verdict)
        /// The same-library check could not run (no answer, sign-in refused); try the next address.
        case verificationFailed(UUID, String)
        /// The same-library check could not run because the address has no session of its own
        /// (a web-page sign-in made at another host).
        case needsSignIn(UUID)
        /// The user edited, reordered or removed addresses.
        case addressesChanged([UUID])
    }

    public enum Effect: Sendable, Equatable {
        /// Probe every address now (in parallel) and report `.probed`.
        case probeAll
        /// Check that `address` leads to the same library and report `.verified`.
        case verify(UUID)
        /// Send requests to `address` from now on.
        case activate(UUID)
        /// No address can be used right now.
        case noneUsable
        /// No checked address answers, but this one would after a sign-in there (web-page sign-in).
        case signInNeeded(UUID)
    }

    /// What the machine knows about one address (for display).
    public enum Status: Sendable, Equatable {
        case unknown
        case usable(latency: TimeInterval)
        case unusable(AddressProbeResult.Problem?)
        /// Leads to another library: never used.
        case differentLibrary(String)
        /// Could not be checked (sign-in refused, no answer during the check).
        case unchecked(String)
        /// Answers, but needs its own sign-in before it can be checked and used.
        case needsSignIn
    }

    public private(set) var order: [UUID]
    public private(set) var active: UUID?
    public private(set) var verified: Set<UUID>
    public private(set) var excluded: [UUID: String] = [:]
    public private(set) var probes: [UUID: AddressProbeResult] = [:]
    private var failedChecks: [UUID: String] = [:]
    private var needsSignIn: Set<UUID> = []
    /// A probe round or a verification is under way; further triggers are folded into it.
    public private(set) var isEvaluating = false
    private var evaluateAgain = false

    /// - Parameters:
    ///   - verified: addresses already known to lead to this library (the sign-in address, and
    ///     those checked before).
    public init(order: [UUID], active: UUID?, verified: Set<UUID>) {
        self.order = order
        self.active = active ?? order.first
        self.verified = verified
    }

    /// The first address in the list.
    public var primary: UUID? { order.first }
    public var isUsingPrimary: Bool { active == nil || active == primary }

    public func status(of id: UUID) -> Status {
        if let reason = excluded[id] { return .differentLibrary(reason) }
        if needsSignIn.contains(id) { return .needsSignIn }
        if let reason = failedChecks[id] { return .unchecked(reason) }
        guard let probe = probes[id] else { return .unknown }
        return answers(id) ? .usable(latency: probe.latency) : .unusable(probe.problem)
    }

    /// The address can be used now: CWA answered its probe, or it is an address already checked
    /// to lead to this library whose sign-in gateway answered (the probe carries no session, so
    /// a gateway in front always answers it with its sign-in; the session's own requests pass,
    /// and an ended gateway session is handled like any ended session).
    private func answers(_ id: UUID) -> Bool {
        guard let probe = probes[id] else { return false }
        return probe.isUsable || (probe.reachedGateway && verified.contains(id))
    }

    public mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .evaluate, .pathChanged:
            return startRound()
        case .requestFailed(let address):
            guard address == active else { return [] }
            return startRound()
        case .addressesChanged(let ids):
            order = ids
            let keep = Set(ids)
            verified.formIntersection(keep)
            excluded = excluded.filter { keep.contains($0.key) }
            probes = probes.filter { keep.contains($0.key) }
            failedChecks = failedChecks.filter { keep.contains($0.key) }
            needsSignIn.formIntersection(keep)
            if let current = active, !keep.contains(current) { active = nil }
            return startRound()
        case .probed(let results):
            probes = results
            failedChecks = [:]
            needsSignIn = []
            return decide()
        case .verified(let id, let verdict):
            if verdict.isUsable {
                verified.insert(id)
            } else if case .differentLibrary(let reason) = verdict {
                excluded[id] = reason
            } else if case .undecided(let reason) = verdict {
                failedChecks[id] = reason
            }
            return decide()
        case .verificationFailed(let id, let reason):
            failedChecks[id] = reason
            return decide()
        case .needsSignIn(let id):
            needsSignIn.insert(id)
            return decide()
        }
    }

    private mutating func startRound() -> [Effect] {
        if isEvaluating {
            evaluateAgain = true
            return []
        }
        isEvaluating = true
        return [.probeAll]
    }

    private mutating func decide() -> [Effect] {
        let candidates = order.filter { id in
            answers(id) && excluded[id] == nil && failedChecks[id] == nil && !needsSignIn.contains(id)
        }
        guard let choice = candidates.first else {
            if let id = order.first(where: { id in
                excluded[id] == nil && (needsSignIn.contains(id)
                    || (probes[id]?.reachedGateway == true && !verified.contains(id)))
            }) {
                return finish([.noneUsable, .signInNeeded(id)])
            }
            return finish([.noneUsable])
        }
        if !verified.contains(choice) {
            return [.verify(choice)]
        }
        if choice == active { return finish([]) }
        active = choice
        return finish([.activate(choice)])
    }

    private mutating func finish(_ effects: [Effect]) -> [Effect] {
        isEvaluating = false
        if evaluateAgain {
            evaluateAgain = false
            return effects + startRound()
        }
        return effects
    }
}
