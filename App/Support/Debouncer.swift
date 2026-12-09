import Foundation

/// Delays an action until its input has been quiet for an interval; each new input cancels the
/// pending one. The sleep is injected so tests can control time.
@MainActor
final class Debouncer<Value: Sendable> {
    typealias Sleep = @Sendable (Duration) async throws -> Void

    private let interval: Duration
    private let sleep: Sleep
    private var pending: Task<Void, Never>?

    init(interval: Duration, sleep: @escaping Sleep = { try await Task.sleep(for: $0) }) {
        self.interval = interval
        self.sleep = sleep
    }

    /// Schedules `action(value)` after the interval, replacing anything scheduled before.
    /// With `immediately`, runs it now (and still cancels the pending one).
    func submit(_ value: Value, immediately: Bool = false, action: @escaping @MainActor (Value) -> Void) {
        pending?.cancel()
        pending = nil
        if immediately {
            action(value)
            return
        }
        let interval = self.interval
        let sleep = self.sleep
        pending = Task { @MainActor in
            do {
                try await sleep(interval)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            action(value)
        }
    }

    /// Drops whatever is pending.
    func cancel() {
        pending?.cancel()
        pending = nil
    }

    /// The pending task (tests await it).
    var pendingTask: Task<Void, Never>? { pending }
}
