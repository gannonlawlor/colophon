import Foundation

/// What a full-form save is meant to change. Every other field must come out unchanged.
public struct FullFormChange: Sendable, Equatable {
    /// `.some(nil)` clears the date; `nil` leaves it.
    public var pubdate: PublicationDate??
    /// The complete new identifier list; `nil` leaves identifiers alone.
    public var identifiers: [BookIdentifier]?
    /// A public http(s) URL for the server to download as the new cover.
    public var coverURL: String?
    /// A new cover image file.
    public var coverImage: CoverImage?
    /// A description (HTML) for a book that has none; `nil` leaves the description alone.
    ///
    /// The single-field route cannot add a first description on CWA 4.0.8: it answers 500 before
    /// committing, the text stays in the server's open database session (shown by some reads and
    /// not by others) and reaches the disk only if a later write happens to commit it. The form
    /// commits it.
    public var comments: String?

    public init(pubdate: PublicationDate?? = nil, identifiers: [BookIdentifier]? = nil, coverURL: String? = nil,
                coverImage: CoverImage? = nil, comments: String? = nil) {
        self.pubdate = pubdate
        self.identifiers = identifiers
        self.coverURL = coverURL
        self.coverImage = coverImage
        self.comments = comments
    }

    public var isEmpty: Bool {
        pubdate == nil && identifiers == nil && coverURL == nil && coverImage == nil && comments == nil
    }
}

/// Why the protector will not post the full form for a book.
public struct FullFormRefusal: Error, Sendable, Equatable, LocalizedError {
    public enum Reason: Sendable, Equatable {
        /// Tags containing commas would be split, and no route can write them back.
        case commaTags([String])
        /// The description holds markup the sanitiser would change (listed).
        case descriptionHazards([String])
        /// An author name would rename a different existing author on every book.
        case authorRename(author: String, victims: [String])
        /// The form lacks a field whose omission resets data (the server's form changed).
        case missingField(String)
        /// The form disagrees with the book's other sources: it is stale or not understood.
        case formMismatch(field: String, form: String, expected: String)
    }

    public var reason: Reason

    public init(_ reason: Reason) {
        self.reason = reason
    }

    public var errorDescription: String? {
        switch reason {
        case .commaTags(let tags):
            let list = tags.map { "“\($0)”" }.joined(separator: ", ")
            return "Not saved: this book has the tag \(list), which contains a comma. Saving a first description, the publication date, identifiers or a cover sends every field again, and the server would split that tag in two; no server route can put it back. Rename or remove the tag in Tags first, then save again."
        case .descriptionHazards(let hazards):
            return "Not saved: the description contains \(hazards.joined(separator: " and ")). Saving the publication date, identifiers or cover re-saves the description, and the server would change it. Edit the description to remove that formatting first, then save again."
        case .authorRename(let author, let victims):
            return "Not saved: sending the author “\(author)” would make the server rename “\(victims.joined(separator: "”, “"))” on every book (it matches names case-insensitively, with “_” and “%” as wildcards)."
        case .missingField(let name):
            return "Not saved: the server’s edit form has no “\(name)” field. This server version is not supported for this kind of edit, and sending the form without it would reset data."
        case .formMismatch(let field, let form, let expected):
            return "Not saved: the server’s edit form shows \(field) as “\(form)” but the book has “\(expected)”. The book may have changed on the server; reload and try again."
        }
    }
}

/// A full-form post that keeps every field the user did not change.
public struct FullFormPlan: Sendable, Equatable {
    public var submission: EditFormSubmission
    /// The book's metadata after the post, if the server behaves.
    public var expected: BookMetadata
}

/// One corrective write after a full-form post.
public struct FieldRepair: Sendable, Equatable {
    public enum Target: Sendable, Equatable {
        case field(BookField)
        case customColumn(String)
    }

    public var target: Target
    /// The value to send.
    public var value: String
    /// For `authors`: keep the stored author sort (it is repaired separately).
    public var recomputeSort: Bool

    public init(_ target: Target, value: String, recomputeSort: Bool = false) {
        self.target = target
        self.value = value
        self.recomputeSort = recomputeSort
    }
}

/// A field that differs from what was expected.
public struct MetadataDiscrepancy: Sendable, Equatable, CustomStringConvertible {
    public var field: String
    public var expected: String
    public var observed: String

    public init(field: String, expected: String, observed: String) {
        self.field = field
        self.expected = expected
        self.observed = observed
    }

    public var description: String { "\(field): expected “\(expected)”, server has “\(observed)”" }
}

/// Plans full edit-form posts (`POST /admin/book/<id>`) so they change only what is intended,
/// and works out the single-field repairs for anything the server mangled anyway.
///
/// The form rewrites every field it is sent and resets the ones it is not (API_NOTES §5.2). The
/// protector therefore:
/// 1. **refuses** when the round trip would damage something that cannot be repaired: tags
///    containing commas, descriptions with markup the sanitiser changes, author names that would
///    rename another author, and forms missing a field whose omission resets data;
/// 2. **builds** the post from a freshly fetched form, every field exactly as the server
///    presented it except the intended change, with the true rating (the form truncates half
///    stars) and without `csrf_token`/`detail_view`;
/// 3. **reconciles** afterwards: compares the re-read book with the expectation and lists
///    single-field repairs for every restorable difference (author sort, title sort, rating…)
///    and the differences nothing can repair.
public enum FullFormProtector {
    /// Fields whose omission changes data (API_NOTES §5.2), checked before posting.
    public static let requiredFields = ["title", "authors", "tags", "series", "series_index", "pubdate", "publisher", "languages", "rating", "comments"]

    /// - Parameters:
    ///   - form: the edit form, fetched just now.
    ///   - current: the book's metadata from the same fresh snapshot.
    ///   - knownAuthors: every author name in the library (for the rename check); may be empty.
    public static func plan(form: BookEditForm, current: BookMetadata, change: FullFormChange,
                            knownAuthors: [String] = []) -> Result<FullFormPlan, FullFormRefusal> {
        let commaTags = form.rewritesEveryField ? ServerValueRules.commaValues(current.tags) : []
        if !commaTags.isEmpty { return .failure(FullFormRefusal(.commaTags(commaTags))) }

        let hazards = (form.rewritesEveryField ? ServerValueRules.descriptionHazards(current.comments) : []) + ServerValueRules.descriptionHazards(change.comments)
        if !hazards.isEmpty { return .failure(FullFormRefusal(.descriptionHazards(hazards))) }

        for author in current.authors where form.rewritesEveryField {
            let victims = ServerValueRules.renameVictims(of: author, among: knownAuthors)
            if !victims.isEmpty { return .failure(FullFormRefusal(.authorRename(author: author, victims: victims))) }
        }

        for name in requiredFields where form.value(of: name) == nil {
            return .failure(FullFormRefusal(.missingField(name)))
        }

        // The form must describe the same book state as the other sources.
        let checks: [(String, String, String, Bool)] = [
            ("the title", form.value(of: "title") ?? "", current.title, false),
            ("the authors", form.value(of: "authors") ?? "", current.authors.joined(separator: " & "), false),
            ("the tags", form.value(of: "tags") ?? "", current.tags.joined(separator: ", "), true),
            ("the series", form.value(of: "series") ?? "", current.series ?? "", false),
            ("the publisher", form.value(of: "publisher") ?? "", current.publisher ?? "", false),
            ("the languages", form.value(of: "languages") ?? "", current.languages.joined(separator: ", "), true),
        ]
        for (field, formValue, expected, unordered) in checks
        where normalisedList(formValue, unordered: unordered) != normalisedList(expected, unordered: unordered) {
            return .failure(FullFormRefusal(.formMismatch(field: field, form: formValue, expected: expected)))
        }
        // The form must agree with the true rating, or the rating we are about to send back is
        // not the book's (e.g. the details were missing). CWA 4.0.8's template truncates half
        // stars (`|int`, "3" for 3.5); a server that fixed it shows "3.5". Both agree.
        if !formRatingAgrees(form.value(of: "rating"), with: current.rating) {
            return .failure(FullFormRefusal(.formMismatch(field: "the rating", form: form.value(of: "rating") ?? "",
                                                          expected: RatingValue.stars(current.rating))))
        }
        if normalisedDescriptionText(form.value(of: "comments")) != normalisedDescriptionText(current.comments) {
            return .failure(FullFormRefusal(.formMismatch(field: "the description", form: form.value(of: "comments") ?? "",
                                                          expected: current.comments ?? "")))
        }

        var expected = current
        var fields: [FormField] = []
        for field in form.fields {
            switch field.name {
            case "csrf_token", "detail_view":
                continue
            case "rating":
                // The template truncates half stars (`|int`); the route stores what it is sent.
                fields.append(FormField("rating", RatingValue.stars(current.rating)))
            case "pubdate":
                if let newDate = change.pubdate {
                    fields.append(FormField("pubdate", newDate?.formValue ?? ""))
                    expected.pubdate = newDate
                } else {
                    fields.append(field)
                }
            case "cover_url":
                fields.append(FormField("cover_url", change.coverURL ?? field.value))
            case "comments":
                if let description = change.comments {
                    fields.append(FormField("comments", description))
                    expected.comments = description
                } else {
                    fields.append(field)
                }
            case let name where name.hasPrefix("identifier-type-") || name.hasPrefix("identifier-val-"):
                if change.identifiers == nil { fields.append(field) }
            default:
                fields.append(field)
            }
        }
        if let identifiers = change.identifiers {
            for (index, identifier) in identifiers.enumerated() {
                fields.append(FormField("identifier-type-new\(index)", identifier.type))
                fields.append(FormField("identifier-val-new\(index)", identifier.value))
            }
            expected.identifiers = identifiers
        }
        var submission = EditFormSubmission(bookID: form.bookID, fields: fields, cover: change.coverImage)
        if !form.rewritesEveryField { submission.original = form }
        return .success(FullFormPlan(submission: submission, expected: expected))
    }

    /// Compares the book after a post with the expectation.
    /// - Returns: repairs for every difference a single-field route can undo (in a safe order),
    ///   and the differences that remain unrepairable.
    public static func reconcile(expected: BookMetadata, observed: BookMetadata) -> (repairs: [FieldRepair], unrepairable: [MetadataDiscrepancy]) {
        var repairs: [FieldRepair] = []
        var unrepairable: [MetadataDiscrepancy] = []
        for difference in MetadataComparison.differences(expected: expected, observed: observed) {
            switch difference.field {
            case .title:
                repairs.append(FieldRepair(.field(.title), value: expected.title, recomputeSort: false))
            case .titleSort:
                repairs.append(FieldRepair(.field(.titleSort), value: expected.titleSort))
            case .authors:
                if ServerValueRules.ampersandValues(expected.authors).isEmpty {
                    repairs.append(FieldRepair(.field(.authors), value: expected.authors.joined(separator: " & "), recomputeSort: false))
                } else {
                    unrepairable.append(difference.discrepancy)
                }
            case .authorSort:
                repairs.append(FieldRepair(.field(.authorSort), value: expected.authorSort))
            case .series:
                repairs.append(FieldRepair(.field(.series), value: expected.series ?? ""))
            case .seriesIndex:
                if let index = expected.seriesIndex {
                    repairs.append(FieldRepair(.field(.seriesIndex), value: SeriesIndexValue.text(index)))
                } else {
                    unrepairable.append(difference.discrepancy)
                }
            case .tags:
                if ServerValueRules.commaValues(expected.tags).isEmpty {
                    repairs.append(FieldRepair(.field(.tags), value: expected.tags.joined(separator: ",")))
                } else {
                    unrepairable.append(difference.discrepancy)
                }
            case .publisher:
                repairs.append(FieldRepair(.field(.publishers), value: expected.publisher ?? ""))
            case .languages:
                repairs.append(FieldRepair(.field(.languages), value: expected.languages.joined(separator: ", ")))
            case .comments:
                repairs.append(FieldRepair(.field(.comments), value: expected.comments ?? ""))
            case .rating:
                repairs.append(FieldRepair(.field(.rating), value: RatingValue.stars(expected.rating)))
            case .customColumn(let key):
                repairs.append(FieldRepair(.customColumn(key), value: expected.customColumns[key] ?? ""))
            case .pubdate, .identifiers:
                unrepairable.append(difference.discrepancy)
            }
        }
        // Authors before their sort (an authors write may recompute it); series before its index.
        let order: (FieldRepair) -> Int = { repair in
            switch repair.target {
            case .field(.title): 0
            case .field(.titleSort): 1
            case .field(.authors): 2
            case .field(.authorSort): 3
            case .field(.series): 4
            case .field(.seriesIndex): 5
            case .field: 6
            case .customColumn: 7
            }
        }
        return (repairs.enumerated().sorted { (order($0.element), $0.offset) < (order($1.element), $1.offset) }.map(\.element), unrepairable)
    }

    /// Whether the edit form's rating (stars, whole or with a half) describes `rating` (half
    /// stars, 0–10): exactly, or truncated to whole stars as CWA 4.0.8's template does.
    static func formRatingAgrees(_ formValue: String?, with rating: Int?) -> Bool {
        let text = (formValue ?? "").trimmingCharacters(in: .whitespaces)
        let halfStars: Int
        if text.isEmpty {
            halfStars = 0
        } else if let stars = Double(text), stars.isFinite {
            halfStars = Int((stars * 2).rounded())
        } else {
            return false
        }
        let actual = rating ?? 0
        return halfStars == actual || halfStars == (actual / 2) * 2
    }

    static func normalisedList(_ text: String, unordered: Bool = false) -> String {
        let items = text.split(whereSeparator: { $0 == "," || $0 == "&" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return (unordered ? items.sorted() : items).joined(separator: "\u{1F}")
    }

    static func normalisedDescriptionText(_ html: String?) -> String {
        ServerValueRules.normalisedDescription(html)
    }
}

/// Field-by-field comparison of two metadata values with the server's equivalences (tag and
/// language order, series index without a series, description whitespace).
public enum MetadataComparison {
    public enum Field: Sendable, Hashable, CustomStringConvertible {
        case title, titleSort, authors, authorSort, series, seriesIndex, tags, publisher, languages, comments, rating, pubdate, identifiers
        case customColumn(String)

        public var description: String {
            switch self {
            case .title: "title"
            case .titleSort: "title sort"
            case .authors: "authors"
            case .authorSort: "author sort"
            case .series: "series"
            case .seriesIndex: "series index"
            case .tags: "tags"
            case .publisher: "publisher"
            case .languages: "languages"
            case .comments: "description"
            case .rating: "rating"
            case .pubdate: "publication date"
            case .identifiers: "identifiers"
            case .customColumn(let key): key
            }
        }
    }

    public struct Difference: Sendable, Equatable {
        public var field: Field
        public var discrepancy: MetadataDiscrepancy
    }

    /// Every field that differs. Identifiers are compared only when `expected` lists some or
    /// `compareIdentifiers` is set (they are unknown without the edit form).
    public static func differences(expected: BookMetadata, observed: BookMetadata, compareIdentifiers: Bool = true) -> [Difference] {
        var out: [Difference] = []
        func check(_ field: Field, _ a: String, _ b: String, equal: Bool? = nil) {
            if !(equal ?? (a == b)) {
                out.append(Difference(field: field, discrepancy: MetadataDiscrepancy(field: field.description, expected: a, observed: b)))
            }
        }
        check(.title, expected.title, observed.title)
        check(.titleSort, expected.titleSort, observed.titleSort)
        check(.authors, expected.authors.joined(separator: " & "), observed.authors.joined(separator: " & "))
        check(.authorSort, expected.authorSort, observed.authorSort)
        check(.series, expected.series ?? "", observed.series ?? "")
        if expected.series != nil, observed.series != nil {
            let a = expected.seriesIndex ?? 1, b = observed.seriesIndex ?? 1
            check(.seriesIndex, SeriesIndexValue.text(a), SeriesIndexValue.text(b), equal: abs(a - b) < 0.000_1)
        }
        check(.tags, expected.tags.joined(separator: ", "), observed.tags.joined(separator: ", "),
              equal: expected.tags.sorted() == observed.tags.sorted())
        check(.publisher, expected.publisher ?? "", observed.publisher ?? "")
        check(.languages, expected.languages.joined(separator: ", "), observed.languages.joined(separator: ", "),
              equal: expected.languages.map { $0.lowercased() }.sorted() == observed.languages.map { $0.lowercased() }.sorted())
        check(.comments, expected.comments ?? "", observed.comments ?? "",
              equal: ServerValueRules.normalisedDescription(expected.comments) == ServerValueRules.normalisedDescription(observed.comments))
        check(.rating, RatingValue.stars(expected.rating), RatingValue.stars(observed.rating))
        check(.pubdate, expected.pubdate?.formValue ?? "", observed.pubdate?.formValue ?? "")
        if compareIdentifiers {
            let a = identifierMap(expected.identifiers), b = identifierMap(observed.identifiers)
            check(.identifiers, describe(a), describe(b), equal: a == b)
        }
        for key in Set(expected.customColumns.keys).union(observed.customColumns.keys).sorted() {
            check(.customColumn(key), expected.customColumns[key] ?? "", observed.customColumns[key] ?? "")
        }
        return out
    }

    /// Identifiers as a type → value map (types lower-cased, values trimmed).
    public static func identifierMap(_ identifiers: [BookIdentifier]) -> [String: String] {
        Dictionary(identifiers.map { ($0.type.lowercased(), $0.value.trimmingCharacters(in: .whitespaces)) }, uniquingKeysWith: { _, last in last })
    }

    static func describe(_ map: [String: String]) -> String {
        map.keys.sorted().map { "\($0):\(map[$0] ?? "")" }.joined(separator: ", ")
    }
}
