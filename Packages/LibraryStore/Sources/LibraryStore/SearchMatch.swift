import Foundation
import GRDB

/// Typed search text, turned into conditions on the `bookSearch` FTS table.
///
/// FTS5's unicode61 tokenizer splits words at spaces and punctuation and matches word prefixes.
/// Chinese and Japanese are written without spaces, so a whole run of Han or kana is one token
/// and searching for a word inside it ("猫" in "吾輩は猫である") finds nothing; Korean attaches
/// particles to words ("채식주의자가"). Words that contain those scripts (and Thai, Lao, Khmer or
/// Myanmar, also written without spaces) are matched as substrings of the title, authors, series
/// and tags instead; every other word keeps the indexed prefix match (title, authors, series,
/// tags and description). All words must match.
struct SearchMatch {
    /// Prefix pattern for the words in scripts written with spaces; `nil` when there are none.
    let pattern: FTS5Pattern?
    /// Words matched as substrings.
    let substrings: [String]

    /// `nil` when the text has nothing searchable.
    init?(_ text: String) {
        var spaced: [String] = []
        var unspaced: [String] = []
        for word in text.split(whereSeparator: { $0.isWhitespace }) {
            if word.unicodeScalars.contains(where: Self.isUnspacedScript) {
                unspaced.append(String(word).precomposedStringWithCanonicalMapping)
            } else {
                spaced.append(String(word))
            }
        }
        let pattern = spaced.isEmpty ? nil : FTS5Pattern(matchingAllPrefixesIn: spaced.joined(separator: " "))
        guard pattern != nil || !unspaced.isEmpty else { return nil }
        self.pattern = pattern
        substrings = unspaced
    }

    /// The condition on one `bookSearch` row (the table must be in the FROM clause).
    var rowCondition: SQL {
        var parts: [SQL] = []
        if let pattern {
            parts.append("bookSearch MATCH \(pattern)")
        }
        for word in substrings {
            parts.append("""
                instr(coalesce(bookSearch.title, '') || char(10) || coalesce(bookSearch.authors, '') || char(10) || \
                coalesce(bookSearch.series, '') || char(10) || coalesce(bookSearch.tags, ''), \(word)) > 0
                """)
        }
        return parts.map { "(\($0))" as SQL }.joined(separator: " AND ")
    }

    static func isUnspacedScript(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0E00...0x0EFF,    // Thai, Lao
             0x1000...0x109F,    // Myanmar
             0x1780...0x17FF,    // Khmer
             0x1100...0x11FF,    // Hangul Jamo
             0x2E80...0x2FDF,    // CJK radicals
             0x3040...0x30FF,    // Hiragana, Katakana
             0x3100...0x31FF,    // Bopomofo, Hangul compatibility Jamo, Katakana extensions
             0x3400...0x4DBF,    // CJK extension A
             0x4E00...0x9FFF,    // CJK unified ideographs
             0xAC00...0xD7AF,    // Hangul syllables
             0xF900...0xFAFF,    // CJK compatibility ideographs
             0xFF66...0xFF9F,    // half-width Katakana
             0x20000...0x3134F:  // CJK extensions B–G
            return true
        default:
            return false
        }
    }
}
