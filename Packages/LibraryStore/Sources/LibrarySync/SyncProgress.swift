import Foundation

/// Phases of a sync, in the order a full sync runs them.
public enum SyncPhase: String, Sendable, Equatable {
    /// Paging through `/ajax/listbooks` and upserting.
    case listing
    /// Removing books the server no longer lists.
    case removingDeleted
    /// OPDS pass: formats, sizes, publication dates.
    case formats
    /// Per-book `/ajax/book`: ratings, last-modified, exact tags.
    case details
    /// Shelf lists and membership.
    case shelves
}

/// A progress report. `total` is `nil` while unknown.
public struct SyncProgress: Sendable, Equatable {
    public var phase: SyncPhase
    public var completed: Int
    public var total: Int?

    public init(phase: SyncPhase, completed: Int, total: Int?) {
        self.phase = phase
        self.completed = completed
        self.total = total
    }

    /// 0…1 within the phase, `nil` when the total is unknown.
    public var fraction: Double? {
        guard let total, total > 0 else { return nil }
        return min(1, Double(completed) / Double(total))
    }
}

/// What a full sync did.
public struct FullSyncReport: Sendable, Equatable {
    public var listed = 0
    public var inserted = 0
    public var updated = 0
    public var deleted = 0
    /// False when the listing pass saw fewer books than the server reported, so deletion was skipped.
    public var deletionApplied = false
    public var enrichment = EnrichmentReport()

    public init() {}
}

/// What an enrichment run did.
public struct EnrichmentReport: Sendable, Equatable {
    /// Books updated from OPDS pages.
    public var opdsBooks = 0
    /// Books whose `/ajax/book` details were fetched.
    public var detailsFetched = 0
    /// Books the server had no details for.
    public var detailsMissing = 0

    public init() {}
}

/// What a quick sync did.
public struct QuickSyncReport: Sendable, Equatable {
    /// Ids of books that were not stored before.
    public var newBookIDs: [Int] = []
    /// False when no known book was reached within the page budget; run a full sync.
    public var reachedKnownBook = true
    /// True when the store was empty, or the server lists fewer books than are stored (some were
    /// deleted elsewhere), so a full sync is needed.
    public var needsFullSync = false

    public init() {}
}

/// Sync-engine errors (server errors surface as `CWAError`).
public enum SyncError: Error, Sendable, Equatable {
    /// Another sync operation is running on this engine.
    case alreadyRunning
}

/// Keys the sync engine keeps in the store's `syncState` table.
public enum SyncStateKey {
    /// Date of the last completed full listing pass.
    public static let lastFullSync = "sync.lastFullSync"
    /// Date of the last quick sync.
    public static let lastQuickSync = "sync.lastQuickSync"
    /// Date of the last shelves sync.
    public static let lastShelvesSync = "sync.lastShelvesSync"
    /// Date the last enrichment run finished.
    public static let lastEnrichment = "sync.lastEnrichment"
    /// The account's locale from the last full sync ("en", "de"): the language of the server's
    /// language names (`LanguageNames`).
    public static let accountLocale = "sync.accountLocale"
    /// Generation of an interrupted full listing pass (resume marker).
    static let resumeGeneration = "sync.resume.generation"
    /// Next listbooks offset of an interrupted full listing pass.
    static let resumeOffset = "sync.resume.offset"
    /// Next OPDS offset of an interrupted OPDS pass.
    static let opdsResumeOffset = "sync.resume.opdsOffset"
}
