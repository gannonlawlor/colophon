import Foundation
import Testing
@testable import LibraryStore

/// Non-Latin titles and authors (release plan 1.5, docs/COMPATIBILITY.md "Library shapes"): the
/// same texts as `test-server/shapes.py`.
@Suite("store: non-Latin text")
struct NonLatinTextTests {
    let store: LibraryStore

    static let decomposedTitle = "Café Zoë Decomposed".decomposedStringWithCanonicalMapping
    static let decomposedAuthor = "Zoë Ünal".decomposedStringWithCanonicalMapping

    init() throws {
        store = try LibraryStore.inMemory()
        let rows: [(String, String)] = [
            ("吾輩は猫である", "夏目漱石"),
            ("红楼梦", "曹雪芹"),
            ("채식주의자", "한강"),
            ("Война и мир", "Лев Толстой"),
            ("Ιλιάδα", "Όμηρος"),
            ("ألف ليلة وليلة", "نجيب محفوظ"),
            ("סיפור פשוט", "ש״י עגנון"),
            ("Café Zoë", "Zoë Ünal"),
            (Self.decomposedTitle, Self.decomposedAuthor),
            ("Cat Stories 猫の話", "Shape Author"),
        ]
        _ = try store.upsertBooks(rows.enumerated().map { index, row in
            BookInput(id: index + 1, uuid: "u\(index + 1)", title: row.0, titleSort: row.0, authors: [row.1],
                      authorSort: row.1, dateAdded: Date(timeIntervalSince1970: Double(index) * 86_400))
        })
    }

    func found(_ text: String) throws -> Set<Int> {
        let listed = Set(try store.books(matching: BookQuery(searchText: text)).map(\.id))
        let ranked = Set(try store.search(text).map(\.id))
        #expect(listed == ranked, "the library search and the ranked search agree on “\(text)”")
        return listed
    }

    @Test func wordsInsideChineseAndJapaneseTitlesAreFound() throws {
        #expect(try found("猫") == [1, 10], "a word in the middle of a Japanese title")
        #expect(try found("吾輩") == [1])
        #expect(try found("楼梦") == [2], "the end of a Chinese title")
        #expect(try found("漱石") == [1], "part of an author's name")
        #expect(try found("犬").isEmpty)
    }

    @Test func koreanMatchesInsideAWord() throws {
        #expect(try found("주의") == [3])
        #expect(try found("한강") == [3])
    }

    @Test func mixedScriptsMustAllMatch() throws {
        #expect(try found("cat 猫") == [10])
        #expect(try found("Stories 猫") == [10])
        #expect(try found("dog 猫").isEmpty)
    }

    @Test func scriptsWithSpacesUseThePrefixIndex() throws {
        #expect(try found("война") == [4], "Cyrillic folds case")
        #expect(try found("толст") == [4], "prefix of an author's name")
        #expect(try found("ιλιάδα") == [5], "Greek folds case")
        // SQLite's unicode61 tokenizer removes Latin accents only: Greek must be typed with its
        // accents (known limitation, docs/COMPATIBILITY.md "Library shapes").
        #expect(try found("ιλιαδα").isEmpty)
        #expect(try found("ليلة") == [6])
        #expect(try found("פשוט") == [7])
    }

    @Test func composedAndDecomposedAccentsMatchEachOther() throws {
        #expect(try found("Café") == [8, 9])
        #expect(try found("Café".decomposedStringWithCanonicalMapping) == [8, 9])
        #expect(try found("cafe zoe") == [8, 9])
        #expect(try found("unal") == [8, 9])
    }

    @Test func composedAndDecomposedTitlesSortTogether() throws {
        let titles = try store.books(matching: BookQuery(sort: .title, ascending: true)).map(\.title)
        let composed = try #require(titles.firstIndex(of: "Café Zoë"))
        let decomposed = try #require(titles.firstIndex(of: Self.decomposedTitle))
        #expect(decomposed == composed + 1, "\(titles)")
        #expect(titles.count == 10)
    }

    @Test func unspacedScriptsAreRecognised() {
        #expect(SearchMatch.isUnspacedScript("猫"))
        #expect(SearchMatch.isUnspacedScript("の"))
        #expect(SearchMatch.isUnspacedScript("カ"))
        #expect(SearchMatch.isUnspacedScript("한"))
        #expect(SearchMatch.isUnspacedScript("ไ"))
        #expect(!SearchMatch.isUnspacedScript("я"))
        #expect(!SearchMatch.isUnspacedScript("ل"))
        #expect(!SearchMatch.isUnspacedScript("é"))
        #expect(SearchMatch("  ") == nil)
        #expect(SearchMatch("\"") == nil)
    }
}
