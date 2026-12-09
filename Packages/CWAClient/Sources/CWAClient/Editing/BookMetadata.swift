import Foundation

/// A calendar date as calibre stores a publication date (no time, no time zone).
public struct PublicationDate: Sendable, Hashable, Comparable, CustomStringConvertible {
    public var year: Int
    public var month: Int
    public var day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    /// Parses the edit form's `YYYY-MM-DD`. `nil` for empty text, malformed text and calibre's
    /// "undefined" date (year 101 or earlier).
    public init?(formValue: String) {
        let parts = formValue.trimmingCharacters(in: .whitespaces).split(separator: "-")
        guard parts.count == 3, parts[0].count == 4, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...12).contains(month), (1...31).contains(day), year > 101
        else { return nil }
        self.init(year: year, month: month, day: day)
    }

    /// The UTC calendar date of a parsed server date (`/ajax/book` dates are UTC midnight).
    public init(date: Date) {
        let parts = Self.utc.dateComponents([.year, .month, .day], from: date)
        self.init(year: parts.year ?? 1, month: parts.month ?? 1, day: parts.day ?? 1)
    }

    /// `YYYY-MM-DD`, what the edit form posts.
    public var formValue: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    /// UTC midnight of the date.
    public var date: Date {
        Self.utc.date(from: DateComponents(year: year, month: month, day: day)) ?? Date(timeIntervalSince1970: 0)
    }

    public var description: String { formValue }

    public static func < (lhs: PublicationDate, rhs: PublicationDate) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }()
}

/// Every editable field of a book, combined from the three server sources (listing row,
/// `/ajax/book` details, edit form). This is what the editor edits, what the save pipeline
/// verifies against after each write, and what the full-form protector reasons about.
public struct BookMetadata: Sendable, Hashable {
    public var title: String
    public var titleSort: String
    /// In order. The server joins them with `" & "`.
    public var authors: [String]
    public var authorSort: String
    public var series: String?
    /// Only meaningful with a series.
    public var seriesIndex: Double?
    /// Exact tag names (from `/ajax/book`, which does not split tags containing commas).
    public var tags: [String]
    /// Calibre stores one publisher per book.
    public var publisher: String?
    /// Display names in the server's locale ("English").
    public var languages: [String]
    /// Sanitised HTML; `nil` when the book has no description.
    public var comments: String?
    /// 0–10 (two per star; odd values are half stars); `nil` when unrated.
    public var rating: Int?
    /// `nil` when undefined.
    public var pubdate: PublicationDate?
    /// Types lower-cased. Empty when unknown (see `BookSnapshot.identifiersKnown`).
    public var identifiers: [BookIdentifier]
    /// Custom column values as the listing serialises them, by route key (`custom_column_1`).
    public var customColumns: [String: String]

    public init(
        title: String, titleSort: String, authors: [String], authorSort: String, series: String? = nil,
        seriesIndex: Double? = nil, tags: [String] = [], publisher: String? = nil, languages: [String] = [],
        comments: String? = nil, rating: Int? = nil, pubdate: PublicationDate? = nil,
        identifiers: [BookIdentifier] = [], customColumns: [String: String] = [:]
    ) {
        self.title = title
        self.titleSort = titleSort
        self.authors = authors
        self.authorSort = authorSort
        self.series = series
        self.seriesIndex = seriesIndex
        self.tags = tags
        self.publisher = publisher
        self.languages = languages
        self.comments = comments
        self.rating = rating
        self.pubdate = pubdate
        self.identifiers = identifiers
        self.customColumns = customColumns
    }
}

/// What the server holds for one book right now: the listing row, `/ajax/book` details and,
/// when loaded, the edit form. Every write starts from and ends with one of these.
public struct BookSnapshot: Sendable, Equatable {
    public var listing: RemoteBook
    public var details: RemoteBookDetails?
    public var form: BookEditForm?

    public init(listing: RemoteBook, details: RemoteBookDetails?, form: BookEditForm?) {
        self.listing = listing
        self.details = details
        self.form = form
    }

    public var bookID: Int { listing.id }

    /// Identifiers are only known when the edit form was loaded.
    public var identifiersKnown: Bool { form != nil }

    /// The combined metadata. Exact tags and the rating come from the details; the publication
    /// date from the form when loaded (its exact text), otherwise from the details.
    public var metadata: BookMetadata {
        let pubdate: PublicationDate?
        if let form, let value = form.value(of: "pubdate") {
            pubdate = PublicationDate(formValue: value)
        } else {
            pubdate = details?.pubdate.map(PublicationDate.init(date:))
        }
        let publisher = listing.publishers.isEmpty ? nil : listing.publishers.joined(separator: ", ")
        return BookMetadata(
            title: listing.title,
            titleSort: listing.titleSort,
            authors: listing.authors,
            authorSort: listing.authorSort,
            series: listing.series,
            seriesIndex: listing.series == nil ? nil : listing.seriesIndex,
            tags: details?.tags ?? listing.tags,
            publisher: publisher,
            languages: listing.languages,
            comments: listing.comments,
            rating: details?.rating,
            pubdate: pubdate,
            identifiers: form?.identifiers ?? [],
            customColumns: Dictionary(listing.customColumns.map { ($0.key, $0.value) }, uniquingKeysWith: { first, _ in first })
        )
    }
}

/// Ratings as the server's routes take them: stars, halves allowed (`3.5`).
public enum RatingValue {
    /// `7` → `"3.5"`, `8` → `"4"`, `nil` → `""` (clears the rating).
    public static func stars(_ rating: Int?) -> String {
        guard let rating, rating > 0 else { return "" }
        return rating % 2 == 0 ? String(rating / 2) : "\(rating / 2).5"
    }
}

/// Series positions as the server's routes take them: `"5"`, `"1.5"`.
public enum SeriesIndexValue {
    public static func text(_ index: Double) -> String {
        if index.rounded() == index, abs(index) < 1e15 { return String(Int(index)) }
        var text = String(format: "%.2f", index)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }
}
