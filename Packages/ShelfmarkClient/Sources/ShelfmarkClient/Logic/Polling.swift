#if SHELFMARK
import Foundation

/// Time for polling, injectable so tests never sleep.
public protocol ShelfmarkClock: Sendable {
    var now: Date { get }
    func sleep(seconds: TimeInterval) async throws
}

/// Wall-clock time and `Task.sleep`.
public struct ShelfmarkSystemClock: ShelfmarkClock {
    public init() {}
    public var now: Date { Date() }
    public func sleep(seconds: TimeInterval) async throws {
        try await Task.sleep(for: .milliseconds(Int(max(seconds, 0) * 1000)))
    }
}

/// Poll intervals: start fast, slow down while nothing changes, snap back when something does,
/// and back off harder after failures.
public struct ShelfmarkBackoff: Sendable, Equatable {
    public var initial: TimeInterval
    public var multiplier: Double
    public var maximum: TimeInterval
    /// Ceiling while errors repeat (server down).
    public var errorMaximum: TimeInterval
    public private(set) var current: TimeInterval
    public private(set) var consecutiveErrors = 0

    public init(initial: TimeInterval = 2, multiplier: Double = 1.5, maximum: TimeInterval = 30, errorMaximum: TimeInterval = 60) {
        self.initial = initial
        self.multiplier = multiplier
        self.maximum = maximum
        self.errorMaximum = errorMaximum
        self.current = initial
    }

    /// The interval to wait after a poll, updated for its outcome.
    public mutating func next(changed: Bool) -> TimeInterval {
        consecutiveErrors = 0
        current = changed ? initial : min(current * multiplier, maximum)
        return current
    }

    /// The interval after a failed poll: doubles, up to `errorMaximum`.
    public mutating func nextAfterError() -> TimeInterval {
        consecutiveErrors += 1
        current = min(max(current, initial) * 2, errorMaximum)
        return current
    }

    public mutating func reset() {
        current = initial
        consecutiveErrors = 0
    }
}

/// Polls until a condition holds or a deadline passes, with backoff. Used for the hand-off
/// (wait for a finished download to appear in the library) and by tests of the queue poller.
public enum ShelfmarkBoundedPoll {
    public enum Outcome<Value: Sendable>: Sendable {
        case found(Value)
        case timedOut
    }

    /// Calls `attempt` until it returns a value or `window` seconds pass on `clock`. `attempt`
    /// errors count as "not yet". Respects task cancellation.
    public static func run<Value: Sendable>(
        window: TimeInterval,
        backoff: ShelfmarkBackoff = ShelfmarkBackoff(initial: 2, multiplier: 1.5, maximum: 15),
        clock: any ShelfmarkClock,
        attempt: @Sendable () async throws -> Value?
    ) async throws -> Outcome<Value> {
        var backoff = backoff
        let deadline = clock.now.addingTimeInterval(window)
        while true {
            try Task.checkCancellation()
            if let value = try? await attempt() { return .found(value) }
            let remaining = deadline.timeIntervalSince(clock.now)
            if remaining <= 0 { return .timedOut }
            try await clock.sleep(seconds: min(backoff.next(changed: false), remaining))
        }
    }
}
#endif
