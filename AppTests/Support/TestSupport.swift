import Foundation
import Testing

/// A sleep the test releases by hand, so debounce logic is tested without real time.
final class ManualSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [UUID: CheckedContinuation<Void, any Error>] = [:]
    private var cancelledEarly: Set<UUID> = []
    private var _requested: [Duration] = []

    var pendingCount: Int { lock.withLock { pending.count } }
    var requested: [Duration] { lock.withLock { _requested } }

    func sleep(_ duration: Duration) async throws {
        let id = UUID()
        lock.withLock { _requested.append(duration) }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let resumeNow = lock.withLock { () -> Bool in
                    if cancelledEarly.remove(id) != nil { return true }
                    pending[id] = continuation
                    return false
                }
                if resumeNow { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let continuation = lock.withLock { () -> CheckedContinuation<Void, any Error>? in
                if let continuation = pending.removeValue(forKey: id) { return continuation }
                cancelledEarly.insert(id)
                return nil
            }
            continuation?.resume(throwing: CancellationError())
        }
    }

    /// Ends every pending sleep.
    func advance() {
        let all = lock.withLock { () -> [CheckedContinuation<Void, any Error>] in
            defer { pending = [:] }
            return Array(pending.values)
        }
        for continuation in all { continuation.resume() }
    }
}

/// Polls `condition` on the main actor until it holds or the timeout passes.
@MainActor
func waitUntil(_ condition: () -> Bool, timeout: Duration = .seconds(5), sourceLocation: SourceLocation = #_sourceLocation) async {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while !condition() {
        guard clock.now < deadline else {
            Issue.record("condition not met in time", sourceLocation: sourceLocation)
            return
        }
        try? await Task.sleep(for: .milliseconds(5))
    }
}

/// A fresh, empty `UserDefaults` suite.
func freshDefaults() -> UserDefaults {
    let name = "colophon.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name) ?? .standard
    defaults.removePersistentDomain(forName: name)
    return defaults
}
