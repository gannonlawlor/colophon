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
            return "\(progress.completed) of \(total)"
        }
        return progress.completed > 0 ? "\(progress.completed)" : ""
    }

    static func describe(_ activity: SyncActivity) -> String {
        switch activity {
        case .idle: "Up to date"
        case .running(let progress?): "\(title(for: progress.phase)) \(detail(for: progress))".trimmingCharacters(in: .whitespaces)
        case .running(nil): "Syncing…"
        case .failed(let message): message
        }
    }
}
