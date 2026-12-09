import Foundation
import Observation
import os

/// Holds the latest value of a `LibraryStore` observation stream for SwiftUI.
///
/// ```swift
/// @State private var count = LiveQuery(0)
/// …
/// .task { await count.follow(store.observeTotalBookCount()) }
/// ```
/// The `.task` modifier cancels the observation when the view disappears.
@MainActor
@Observable
final class LiveQuery<Value: Sendable> {
    private(set) var value: Value
    private(set) var error: (any Error)?

    init(_ initial: Value) {
        value = initial
    }

    /// Follows the stream until it ends or the calling task is cancelled.
    func follow(_ stream: AsyncThrowingStream<Value, any Error>) async {
        do {
            for try await next in stream {
                value = next
            }
        } catch is CancellationError {
            return
        } catch {
            Logger(subsystem: "com.jackabee.colophon", category: "LiveQuery")
                .error("Observation failed: \(error.localizedDescription, privacy: .public)")
            self.error = error
        }
    }
}
