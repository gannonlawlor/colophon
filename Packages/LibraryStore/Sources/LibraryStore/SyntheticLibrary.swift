import Foundation

/// A deterministic library of made-up books for performance tests and the app's debug stress
/// mode (`-ColophonSyntheticBooks 5000`). Shaped like a real library: many authors with several
/// books each, a fifth of the books in series, a long tail of tags, a few languages and formats,
/// some books without covers or descriptions, a few archived and read.
public enum SyntheticLibrary {
    /// `count` books with ids starting at `firstID`, added one every 37 minutes back from `newest`.
    public static func books(count: Int, firstID: Int = 1_000_000, newest: Date = Date(timeIntervalSince1970: 1_796_000_000)) -> [BookInput] {
        var random = SplitMix(seed: 0xC0105)
        let first = ["Ada", "Basil", "Clara", "Dmitri", "Élodie", "Farid", "Greta", "Hiro", "Inés", "Jonas", "Kofi", "Lena",
                     "Mateo", "Nadia", "Olaf", "Priya", "Quentin", "Rosa", "Søren", "Tomás", "Ursula", "Viktor", "Wen", "Yusuf", "Zoë"]
        let last = ["Abernathy", "Bachmann", "Castellanos", "Dubois", "Eriksen", "Fairfax", "Gonçalves", "Halloran", "Ishikawa",
                    "Jovanović", "Kowalski", "Lindqvist", "Moreau", "Nakamura", "Okafor", "Petrov", "Quiroga", "Rasmussen",
                    "Szabó", "Thorne", "Underwood", "Valdés", "Whitaker", "Xu", "Yilmaz", "Zielinski", "Brontë", "Núñez"]
        let words = ["Silent", "River", "Glass", "Winter", "Garden", "Empire", "Shadow", "Letters", "Harbour", "Machine",
                     "Orchard", "Lantern", "Kingdom", "Night", "Paper", "Iron", "Salt", "Library", "Comet", "Meridian",
                     "Café", "Fjord", "Mirror", "Atlas", "Ember", "Quiet", "Northern", "Hidden", "Last", "Velvet"]
        let tagPool = (0..<320).map { "Subject \($0 / 26 + 1) \(UnicodeScalar(65 + $0 % 26).map(String.init) ?? "")" }
            + ["Fiction", "Mystery", "Science Fiction", "History", "Biography", "Poetry", "Fantasy", "Romance", "Travel", "Philosophy"]
        let languages = ["English", "English", "English", "English", "French", "German", "Spanish", "Japanese"]
        let publishers = ["Penguin", "Faber & Faber", "Gallimard", "Suhrkamp", "Anagrama", "Hayakawa", "Vintage", "Tor"]
        var authors: [(name: String, sort: String)] = []
        for index in 0..<900 {
            let given = first[index % first.count]
            let family = last[(index / first.count) % last.count]
            let suffix = index >= first.count * last.count ? " II" : ""
            authors.append(("\(given) \(family)\(suffix)", "\(family), \(given)\(suffix)"))
        }
        let seriesNames = (0..<260).map { "The \(words[$0 % words.count]) \(["Cycle", "Chronicles", "Saga", "Quartet"][$0 % 4]) \($0 / 30 + 1)" }
        var seriesPosition: [Int: Double] = [:]

        return (0..<count).map { index in
            let author = authors[Int(random.next() % UInt64(authors.count))]
            var bookAuthors = [author]
            if random.next() % 25 == 0 { bookAuthors.append(authors[Int(random.next() % UInt64(authors.count))]) }
            let titleWords = (0..<(2 + Int(random.next() % 3))).map { _ in words[Int(random.next() % UInt64(words.count))] }
            let article = ["", "The ", "A ", ""][Int(random.next() % 4)]
            let core = titleWords.joined(separator: " ")
            let title = "\(article)\(core) \(index)"
            let titleSort = article.isEmpty ? title : "\(core) \(index), \(article.trimmingCharacters(in: .whitespaces))"
            var series: String?
            var seriesIndex: Double?
            if random.next() % 5 == 0 {
                let seriesNumber = Int(random.next() % UInt64(seriesNames.count))
                series = seriesNames[seriesNumber]
                let position = (seriesPosition[seriesNumber] ?? 0) + 1
                seriesPosition[seriesNumber] = position
                seriesIndex = position
            }
            let tags = (0..<Int(random.next() % 5)).map { _ in tagPool[Int(random.next() % UInt64(tagPool.count))] }
            return BookInput(
                id: firstID + index,
                uuid: "synthetic-\(firstID + index)",
                title: title,
                titleSort: titleSort,
                authors: bookAuthors.map(\.name),
                authorSort: bookAuthors.map(\.sort).joined(separator: " & "),
                series: series,
                seriesIndex: seriesIndex,
                tags: tags,
                publishers: random.next() % 3 == 0 ? [] : [publishers[Int(random.next() % UInt64(publishers.count))]],
                languages: [languages[Int(random.next() % UInt64(languages.count))]],
                comments: random.next() % 4 == 0 ? nil : "<p>A synthetic book about <b>\(core.lowercased())</b>.</p><p>Number \(index).</p>",
                hasCover: random.next() % 10 != 0,
                dateAdded: newest.addingTimeInterval(-Double(index) * 37 * 60),
                path: "Synthetic/\(index)",
                isArchived: random.next() % 50 == 0,
                isRead: random.next() % 6 == 0
            )
        }
    }

    /// Formats for the books from `books(count:)`, as the OPDS pass would store them.
    public static func formats(for books: [BookInput]) -> [EnrichmentInput] {
        books.map { book in
            var formats = [FormatInput(format: "EPUB", size: Int64(200_000 + book.id % 900_000), modified: nil)]
            if book.id % 7 == 0 { formats.append(FormatInput(format: "PDF", size: Int64(1_000_000 + book.id % 4_000_000), modified: nil)) }
            if book.id % 11 == 0 { formats = [FormatInput(format: "MOBI", size: 500_000, modified: nil)] }
            return EnrichmentInput(bookID: book.id, source: .opds, pubdate: nil, formats: formats)
        }
    }
}

extension LibraryStore {
    /// Replaces nothing: adds `count` synthetic books (and their formats) to the store. Debug and tests only.
    public func addSyntheticBooks(count: Int) throws {
        let books = SyntheticLibrary.books(count: count)
        for chunk in stride(from: 0, to: books.count, by: 500) {
            let slice = Array(books[chunk..<min(chunk + 500, books.count)])
            try upsertBooks(slice)
            try applyEnrichment(SyntheticLibrary.formats(for: slice))
        }
    }
}

/// A small deterministic random generator (the standard one cannot be seeded).
struct SplitMix {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
