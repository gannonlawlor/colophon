import Foundation
import Testing
@testable import LibraryStore

@Suite("store: needs-attention rules")
struct AttentionTests {
    let store: LibraryStore

    static func date(_ year: Int) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = 1
        components.day = 1
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: components)!
    }

    init() throws {
        store = try LibraryStore.inMemory()
        let added = Self.date(2026)
        _ = try store.upsertBooks([
            // Complete.
            BookInput(id: 1, uuid: "u1", title: "Emma", titleSort: "Emma", authors: ["Jane Austen"], authorSort: "Austen, Jane",
                      series: "Austen", seriesIndex: 1, tags: ["Classics"], publishers: ["John Murray"], languages: ["English"],
                      comments: "<p>Handsome, clever and rich.</p>", isbn: "9780141439587", dateAdded: added),
            // Bare upload.
            BookInput(id: 2, uuid: "u2", title: "the_war_of_the_worlds", titleSort: "the_war_of_the_worlds", authors: ["Unknown"],
                      authorSort: "Unknown", comments: "<p></p>", hasCover: false, dateAdded: added),
            // File name with extension, archived.
            BookInput(id: 3, uuid: "u3", title: "Dracula.epub", titleSort: "Dracula.epub", authors: ["Bram Stoker"], authorSort: "Stoker, Bram",
                      tags: ["Horror"], languages: ["English"], comments: "A novel.", dateAdded: added, isArchived: true),
            // Identifiers not loaded yet, no isbn.
            BookInput(id: 4, uuid: "u4", title: "Kim", titleSort: "Kim", authors: ["Rudyard Kipling"], authorSort: "Kipling, Rudyard",
                      tags: ["Adventure"], publishers: ["Macmillan"], languages: ["English"], comments: "India.", dateAdded: added),
        ])
        try store.applyEnrichment([
            EnrichmentInput(bookID: 1, source: .details, pubdate: Self.date(1815), formats: []),
            EnrichmentInput(bookID: 2, source: .details, pubdate: Self.date(101), formats: []),
            EnrichmentInput(bookID: 3, source: .details, pubdate: nil, formats: []),
        ])
        try store.setIdentifiers([], bookID: 2)
        try store.setIdentifiers([(type: "isbn", value: "1")], bookID: 3)
    }

    func ids(_ rule: AttentionRule, dismissed: Bool = false, archived: ArchivedFilter = .hide) throws -> Set<Int> {
        var query = BookQuery()
        query.filter.attention = AttentionScope(rule: rule, dismissed: dismissed)
        query.filter.archived = archived
        return Set(try store.bookIDs(matching: query))
    }

    @Test func rulesMatchWhatIsMissing() throws {
        #expect(try ids(.noCover) == [2])
        #expect(try ids(.noDescription) == [2], "an empty paragraph is no description")
        #expect(try ids(.noTags) == [2])
        #expect(try ids(.noSeries) == [2, 4])
        #expect(try ids(.noLanguage) == [2])
        #expect(try ids(.noPublisher) == [2])
        #expect(try ids(.unknownAuthor) == [2])
        #expect(try ids(.fileNameTitle) == [2])
        #expect(try ids(.fileNameTitle, archived: .include) == [2, 3], "archived books only when asked")
    }

    @Test func unknownAuthorPlaceholderInOtherLanguages() throws {
        // CWA writes `_('Unknown')` in the uploader's language.
        _ = try store.upsertBooks([
            BookInput(id: 5, uuid: "u5", title: "Faust", titleSort: "Faust", authors: ["Unbekannt"], authorSort: "Unbekannt", dateAdded: Self.date(2026)),
            BookInput(id: 6, uuid: "u6", title: "Ilias", titleSort: "Ilias", authors: ["inconnu"], authorSort: "inconnu", dateAdded: Self.date(2026)),
            BookInput(id: 7, uuid: "u7", title: "Genji", titleSort: "Genji", authors: ["不明"], authorSort: "不明", dateAdded: Self.date(2026)),
            BookInput(id: 8, uuid: "u8", title: "Ulysses", titleSort: "Ulysses", authors: ["James Joyce"], authorSort: "Joyce, James", dateAdded: Self.date(2026)),
        ])
        #expect(try ids(.unknownAuthor) == [2, 5, 6, 7])
        #expect(AuthorPlaceholders.isPlaceholder(" Unbekannt "))
        #expect(!AuthorPlaceholders.isPlaceholder("Unbekannter Soldat"))
    }

    @Test func unknownIsNotMissing() throws {
        // Identifiers: 1 has an ISBN from the listing, 2 is loaded and empty, 4 is not loaded.
        #expect(try ids(.noIdentifiers) == [2])
        // Publication date: 2 has calibre's placeholder; 4 has no details yet.
        #expect(try ids(.noPubdate) == [2])
        #expect(try ids(.noPubdate, archived: .include) == [2, 3])
        let counts = try store.attentionCounts()
        #expect(counts[.noIdentifiers] == AttentionCount(matching: 1, dismissed: 0, unknown: 1))
        #expect(counts[.noPubdate] == AttentionCount(matching: 1, dismissed: 0, unknown: 1))
        #expect(counts[.noCover]?.unknown == 0)
    }

    @Test func dismissalsAreSeparateAndReversible() throws {
        try store.dismissAttention(bookID: 2, rule: .noCover)
        #expect(try ids(.noCover).isEmpty)
        #expect(try ids(.noCover, dismissed: true) == [2])
        #expect(try ids(.noTags) == [2], "only for that rule")
        #expect(try store.attentionCounts([.noCover])[.noCover] == AttentionCount(matching: 0, dismissed: 1))
        try store.restoreAttention(bookID: 2, rule: .noCover)
        #expect(try ids(.noCover) == [2])
    }

    @Test func aFixedBookLeavesTheQueue() throws {
        try store.dismissAttention(bookID: 4, rule: .noSeries)
        _ = try store.upsertBooks([
            BookInput(id: 2, uuid: "u2", title: "The War of the Worlds", titleSort: "War of the Worlds, The", authors: ["H. G. Wells"],
                      authorSort: "Wells, H. G.", tags: ["Science fiction"], comments: "<p></p>", hasCover: false, dateAdded: Self.date(2026)),
        ])
        #expect(try ids(.noTags).isEmpty)
        #expect(try ids(.unknownAuthor).isEmpty)
        #expect(try ids(.fileNameTitle).isEmpty)
        #expect(try ids(.noSeries, dismissed: true) == [4], "dismissals survive syncs")
    }

    @Test func countsFollowChanges() async throws {
        var iterator = store.observeAttentionCounts([.noCover]).makeAsyncIterator()
        let first = try await iterator.next()
        #expect(first?[.noCover]?.matching == 1)
        try store.dismissAttention(bookID: 2, rule: .noCover)
        let second = try await iterator.next()
        #expect(second?[.noCover]?.matching == 0)
    }
}
