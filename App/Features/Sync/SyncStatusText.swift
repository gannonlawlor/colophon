import LibrarySync

/// Human-readable sync progress.
enum SyncStatusText {
    static func title(for phase: SyncPhase) -> String {
        switch phase {
        case .listing: "Reading the library"
        case .removingDeleted: "Removing deleted books"
        case .formats: "Reading formats and dates"
        case .details: "Reading ratings and details"
        case .shelves: "Reading shelves"
        }
    }

    static func detail(for progress: SyncProgress) -> String {
        if let total = progress.total {
            if let remaining = progress.estimatedSecondsRemaining.flatMap(timeLeft) {
                return "\(progress.completed) of \(total), \(remaining)"
            }
            return "\(progress.completed) of \(total)"
        }
        return progress.completed > 0 ? "\(progress.completed)" : ""
    }

    /// "about 12 minutes left"; `nil` for estimates too short to be worth showing.
    static func timeLeft(_ seconds: Double) -> String? {
        guard seconds.isFinite, seconds >= 30 else { return nil }
        if seconds < 90 { return "about a minute left" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "about \(minutes) minutes left" }
        let hours = Int((seconds / 3600).rounded())
        return hours <= 1 ? "about an hour left" : "about \(hours) hours left"
    }

    /// What a paused details pass means for the user, or `nil` when it is not paused.
    static func pauseNote(_ reason: DetailsPauseReason?) -> String? {
        switch reason {
        case nil: nil
        case .lowPowerMode: "Ratings and details wait while Low Power Mode is on"
        case .lowDataMode: "Ratings and details wait while Low Data Mode is on"
        case .interrupted: "Ratings and details continue at the next sync"
        }
    }

    static func describe(_ activity: SyncActivity, detailsPause: DetailsPauseReason? = nil) -> String {
        switch activity {
        case .idle: pauseNote(detailsPause).map { "Up to date. \($0)." } ?? "Up to date"
        case .running(let progress?): "\(title(for: progress.phase)) \(detail(for: progress))".trimmingCharacters(in: .whitespaces)
        case .running(nil): "Syncing…"
        case .failed(let message): message
        }
    }
}
