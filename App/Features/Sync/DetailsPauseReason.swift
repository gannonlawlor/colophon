import Foundation

/// Why the background details pass (ratings, last-modified dates; one request per book) stopped
/// before the end. Listing, formats, tags and shelves are never held back by it.
enum DetailsPauseReason: Equatable, Sendable {
    case lowPowerMode
    case lowDataMode
    /// Stopped for another reason (the app went to the background, a cancelled sync).
    case interrupted

    /// The reason to hold the pass right now, or `nil` to go on.
    static func current(lowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled, lowDataMode: Bool) -> DetailsPauseReason? {
        if lowPowerMode { return .lowPowerMode }
        if lowDataMode { return .lowDataMode }
        return nil
    }
}
