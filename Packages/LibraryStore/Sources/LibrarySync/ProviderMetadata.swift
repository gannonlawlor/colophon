import CWAClient
import LibraryStore
import Foundation

// MARK: - Names

/// Folding rules for comparing names written differently ("Sci-Fi" / "scifi", "Émile" / "Emile").
public enum NameKey {
    /// Case- and diacritic-folded, trimmed.
    public static func folded(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Folded, letters and digits only: the key for near-duplicates.
    public static func key(_ text: String) -> String {
        String(folded(text).unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// Folded words (letters and digits), for similarity.
    public static func words(_ text: String) -> [String] {
        folded(text).components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }
}

/// How the library writes author names.
public enum AuthorConvention: Sendable, Equatable {
    /// "Arthur Conan Doyle" (calibre's default).
    case firstLast
    /// "Doyle, Arthur Conan".
    case lastFirst

    /// The convention most of `names` follow (first-last when there are none).
    public static func detect(from names: [String]) -> AuthorConvention {
        guard !names.isEmpty else { return .firstLast }
        let commas = names.filter { $0.contains(",") }.count
        return commas * 2 > names.count ? .lastFirst : .firstLast
    }
}

// MARK: - Proposal

/// A provider result cleaned up for this library: whitespace collapsed, languages as the
/// server's display names, cover URL without tracking parameters, authors in the library's
/// convention, tags and names reusing the library's spelling of near-duplicates, the description
/// as HTML the server keeps unchanged.
public struct MetadataProposal: Sendable, Equatable, Identifiable {
    public var id: String { record.id }
    public var record: ProviderRecord
    public var title: String
    public var authors: [String]
    public var series: String?
    public var seriesIndex: Double?
    public var description: String?
    public var publisher: String?
    public var pubdate: PublicationDate?
    /// The provider gave only a year (the date shows as the year; stored as 1 January).
    public var pubdateIsYearOnly: Bool
    public var languages: [String]
    /// 0–10.
    public var rating: Int?
    public var identifiers: [BookIdentifier]
    public var tags: [String]
    public var coverURL: String?

    public init(record: ProviderRecord, title: String, authors: [String] = [], series: String? = nil, seriesIndex: Double? = nil,
                description: String? = nil, publisher: String? = nil, pubdate: PublicationDate? = nil, pubdateIsYearOnly: Bool = false,
                languages: [String] = [], rating: Int? = nil, identifiers: [BookIdentifier] = [], tags: [String] = [], coverURL: String? = nil) {
        self.record = record
        self.title = title
        self.authors = authors
        self.series = series
        self.seriesIndex = seriesIndex
        self.description = description
        self.publisher = publisher
        self.pubdate = pubdate
        self.pubdateIsYearOnly = pubdateIsYearOnly
        self.languages = languages
        self.rating = rating
        self.identifiers = identifiers
        self.tags = tags
        self.coverURL = coverURL
    }

    /// The year, for result lists.
    public var year: Int? { pubdate?.year }
}

/// Values already in the library that proposals should reuse.
public struct LibraryVocabulary: Sendable, Equatable {
    public var authors: [String]
    public var tags: [String]
    public var series: [String]
    public var publishers: [String]
    public var languages: [String]

    public init(authors: [String] = [], tags: [String] = [], series: [String] = [], publishers: [String] = [], languages: [String] = []) {
        self.authors = authors
        self.tags = tags
        self.series = series
        self.publishers = publishers
        self.languages = languages
    }

    public var knownNames: KnownNames {
        KnownNames(authors: authors, tags: tags, series: series, publishers: publishers)
    }
}

/// Turns raw provider results into proposals (pure; unit-tested).
public struct ProviderMetadataNormaliser: Sendable {
    public var vocabulary: LibraryVocabulary
    public var authorConvention: AuthorConvention

    public init(vocabulary: LibraryVocabulary) {
        self.vocabulary = vocabulary
        self.authorConvention = AuthorConvention.detect(from: vocabulary.authors)
    }

    public func proposal(from record: ProviderRecord) -> MetadataProposal {
        let (pubdate, yearOnly) = Self.publicationDate(record.publishedDate)
        var authors: [String] = []
        for raw in record.authors {
            let name = reuse(Self.authorName(Self.clean(raw), convention: authorConvention), in: vocabulary.authors)
            guard !name.isEmpty, !authors.contains(where: { NameKey.key($0) == NameKey.key(name) }) else { continue }
            authors.append(name)
        }
        var tags: [String] = []
        for raw in record.tags {
            // Calibre turns commas in tags into semicolons; the server would split them.
            let tag = reuse(Self.clean(raw).replacingOccurrences(of: ",", with: ";"), in: vocabulary.tags)
            guard !tag.isEmpty, !tags.contains(where: { NameKey.key($0) == NameKey.key(tag) }) else { continue }
            tags.append(tag)
        }
        var languages: [String] = []
        for raw in record.languages {
            guard let name = Self.languageName(raw, known: vocabulary.languages),
                  !languages.contains(where: { $0.lowercased() == name.lowercased() }) else { continue }
            languages.append(name)
        }
        var identifiers: [BookIdentifier] = []
        for (type, value) in record.identifiers.sorted(by: { $0.key.lowercased() < $1.key.lowercased() }) {
            let cleanType = Self.clean(type).lowercased()
            var cleanValue = Self.clean(value)
            if cleanType == "isbn" { cleanValue = cleanValue.replacingOccurrences(of: "[^0-9Xx]", with: "", options: .regularExpression) }
            guard !cleanType.isEmpty, !cleanValue.isEmpty, !identifiers.contains(where: { $0.type == cleanType }) else { continue }
            identifiers.append(BookIdentifier(type: cleanType, value: cleanValue))
        }
        let series = record.series.map(Self.clean).flatMap { $0.isEmpty ? nil : reuse($0, in: vocabulary.series) }
        return MetadataProposal(
            record: record,
            title: Self.clean(record.title),
            authors: authors,
            series: series,
            seriesIndex: series == nil ? nil : (record.seriesIndex ?? 1),
            description: ServerValueRules.safeDescriptionHTML(from: record.description),
            publisher: record.publisher.map(Self.clean).flatMap { $0.isEmpty ? nil : reuse($0, in: vocabulary.publishers) },
            pubdate: pubdate,
            pubdateIsYearOnly: yearOnly,
            languages: languages,
            rating: Self.rating(record.rating),
            identifiers: identifiers,
            tags: tags,
            coverURL: record.coverURL.flatMap(Self.cleanCoverURL)
        )
    }

    // MARK: - Rules

    /// Trimmed, inner whitespace collapsed to single spaces.
    public static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    /// The library's spelling of `name` when one differs only in case, spacing, punctuation or accents.
    public func reuse(_ name: String, in existing: [String]) -> String {
        let key = NameKey.key(name)
        guard !key.isEmpty else { return name }
        return existing.first { $0 == name } ?? existing.first { NameKey.key($0) == key } ?? name
    }

    /// "Doyle, Arthur Conan" → "Arthur Conan Doyle" for a first-last library (only for the
    /// unambiguous one-comma form). Names are left alone in a last-first library.
    public static func authorName(_ name: String, convention: AuthorConvention) -> String {
        guard convention == .firstLast else { return name }
        let parts = name.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty,
              !["jr", "jr.", "sr", "sr.", "ii", "iii", "phd", "md"].contains(parts[1].lowercased())
        else { return name }
        return "\(parts[1]) \(parts[0])"
    }

    /// An English display name ("English") for a language code (`en`, `eng`, `en-GB`) or name,
    /// preferring the spelling already used in the library. `nil` when unrecognised.
    public static func languageName(_ raw: String, known: [String] = []) -> String? {
        let text = clean(raw)
        guard !text.isEmpty else { return nil }
        if let match = known.first(where: { $0.lowercased() == text.lowercased() }) { return match }
        let english = Locale(identifier: "en")
        let code = text.replacingOccurrences(of: "_", with: "-").split(separator: "-").first.map(String.init) ?? text
        if code.count <= 3, code.allSatisfy(\.isLetter) {
            let lowered = code.lowercased()
            let fixed = ["ger": "deu", "fre": "fra", "dut": "nld", "chi": "zho", "cze": "ces", "gre": "ell", "per": "fas", "rum": "ron"][lowered] ?? lowered
            if let name = english.localizedString(forLanguageCode: fixed), name.lowercased() != fixed {
                return known.first { $0.lowercased() == name.lowercased() } ?? name
            }
            return nil
        }
        // A name: capitalised the way the server lists names ("english" → "English").
        for identifier in Locale.LanguageCode.isoLanguageCodes {
            if let name = english.localizedString(forLanguageCode: identifier.identifier), name.lowercased() == text.lowercased() {
                return name
            }
        }
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// Query parameters that only track the click (removed from cover URLs).
    static let trackingParameters: Set<String> = [
        "fbclid", "gclid", "dclid", "msclkid", "mc_cid", "mc_eid", "igshid", "ref", "ref_", "tag", "_encoding",
        "psc", "qid", "sr", "spm", "si", "linkcode", "linkid", "camp", "creative", "creativeasin",
    ]

    /// An `http(s)` cover URL without tracking parameters; `nil` for anything else (including the
    /// server's own "no cover" placeholder that providers echo back).
    public static func cleanCoverURL(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              components.host?.isEmpty == false,
              !components.path.hasSuffix("generic_cover.svg")
        else { return nil }
        if let items = components.queryItems {
            let kept = items.filter { item in
                let name = item.name.lowercased()
                return !name.hasPrefix("utm_") && !name.hasPrefix("pd_rd_") && !name.hasPrefix("pf_rd_") && !trackingParameters.contains(name)
            }
            components.queryItems = kept.isEmpty ? nil : kept
        }
        components.fragment = nil
        return components.string
    }

    /// `2013-02-13`, `2013-02`, `2013`, `2013-02-13T00:00:00Z`. The flag is true for a bare year.
    public static func publicationDate(_ raw: String?) -> (PublicationDate?, Bool) {
        guard let raw = raw?.trimmingCharacters(in: .whitespaces), raw.count >= 4 else { return (nil, false) }
        let head = String(raw.prefix(10))
        let parts = head.split(separator: "-").map(String.init)
        guard let year = Int(parts[0].prefix(4)), parts[0].count >= 4, (1000...2999).contains(year) else { return (nil, false) }
        let month = parts.count > 1 ? Int(parts[1].prefix(2)) : nil
        let day = parts.count > 2 ? Int(parts[2].prefix(2)) : nil
        if let month, (1...12).contains(month) {
            let validDay = day.flatMap { (1...31).contains($0) ? $0 : nil } ?? 1
            return (PublicationDate(year: year, month: month, day: validDay), false)
        }
        return (PublicationDate(year: year, month: 1, day: 1), true)
    }

    /// Provider stars (0–5, sometimes 0–10) as calibre's 0–10 in half stars.
    public static func rating(_ stars: Double?) -> Int? {
        guard let stars, stars > 0, stars.isFinite else { return nil }
        let value = stars > 5 ? stars : stars * 2
        let rounded = Int(value.rounded())
        return rounded > 0 ? min(10, rounded) : nil
    }
}

// MARK: - Ranking

/// Orders provider results so the closest title and author match comes first.
public enum ProviderRanking {
    static let stopWords: Set<String> = ["the", "a", "an", "of", "and", "le", "la", "les", "der", "die", "das", "el"]

    /// 0…1: how well a title matches (Dice coefficient over significant words, with a bonus for
    /// an exact match ignoring case and punctuation).
    public static func titleScore(_ candidate: String, _ target: String) -> Double {
        if NameKey.key(candidate) == NameKey.key(target), !NameKey.key(target).isEmpty { return 1 }
        let a = Set(NameKey.words(candidate).filter { !stopWords.contains($0) })
        let b = Set(NameKey.words(target).filter { !stopWords.contains($0) })
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        return 0.9 * Double(2 * a.intersection(b).count) / Double(a.count + b.count)
    }

    /// 0…1: the best match between any proposed and any current author (surname weighs most).
    public static func authorScore(_ candidates: [String], _ targets: [String]) -> Double {
        let usable = targets.filter { !AuthorPlaceholders.isPlaceholder($0) && NameKey.key($0) != "unknown" }
        guard !candidates.isEmpty, !usable.isEmpty else { return 0 }
        var best = 0.0
        for candidate in candidates {
            let a = Set(NameKey.words(candidate))
            for target in usable {
                if NameKey.key(candidate) == NameKey.key(target) { return 1 }
                let b = Set(NameKey.words(target))
                guard !a.isEmpty, !b.isEmpty else { continue }
                var score = Double(2 * a.intersection(b).count) / Double(a.count + b.count)
                // The same last word (surname) in either order counts for a lot.
                if let lastA = NameKey.words(candidate).last, let lastB = NameKey.words(target).last, lastA == lastB { score = max(score, 0.7) }
                best = max(best, score)
            }
        }
        return best
    }

    /// The score used for ordering.
    public static func score(_ proposal: MetadataProposal, title: String, authors: [String]) -> Double {
        var completeness = 0.0
        if proposal.description != nil { completeness += 0.02 }
        if proposal.coverURL != nil { completeness += 0.02 }
        if !proposal.identifiers.isEmpty { completeness += 0.01 }
        if proposal.pubdate != nil { completeness += 0.01 }
        // The author counts fully only when the title matches too: another book by the same
        // author is a worse match than the right title from an edition without authors.
        let titleMatch = titleScore(proposal.title, title)
        return titleMatch * 0.6 + authorScore(proposal.authors, authors) * 0.34 * (0.5 + 0.5 * titleMatch) + completeness
    }

    /// Best first; ties keep the providers' order.
    ///
    /// With a `providerOrder` (provider ids, preferred first) every result from an earlier
    /// provider comes before the results of a later one, best first within each provider;
    /// providers not in the list follow, mixed, best first.
    public static func rank(_ proposals: [MetadataProposal], title: String, authors: [String],
                            providerOrder: [String] = []) -> [MetadataProposal] {
        let place = Dictionary(providerOrder.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        return proposals.enumerated()
            .map { (offset: $0.offset, proposal: $0.element, score: score($0.element, title: title, authors: authors),
                    place: place[$0.element.record.providerID] ?? Int.max) }
            .sorted {
                if $0.place != $1.place { return $0.place < $1.place }
                return $0.score != $1.score ? $0.score > $1.score : $0.offset < $1.offset
            }
            .map(\.proposal)
    }
}

// MARK: - Comparison

/// The fields a provider result can fill, in display order.
public enum ProposalField: String, CaseIterable, Sendable, Hashable, Identifiable {
    case cover, title, authors, series, description, publisher, pubdate, languages, rating, identifiers, tags

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .cover: "Cover"
        case .title: "Title"
        case .authors: "Authors"
        case .series: "Series"
        case .description: "Description"
        case .publisher: "Publisher"
        case .pubdate: "Published"
        case .languages: "Language"
        case .rating: "Rating"
        case .identifiers: "Identifiers"
        case .tags: "Tags"
        }
    }

    /// The save pipeline's fields this one writes.
    public var editableFields: [EditableField] {
        switch self {
        case .cover: []
        case .title: [.title]
        case .authors: [.authors]
        case .series: [.series, .seriesIndex]
        case .description: [.comments]
        case .publisher: [.publisher]
        case .pubdate: [.pubdate]
        case .languages: [.languages]
        case .rating: [.rating]
        case .identifiers: [.identifiers]
        case .tags: [.tags]
        }
    }

    /// Written through the full edit form (subject to its refusals).
    public var usesFullForm: Bool { self == .cover || self == .pubdate || self == .identifiers }

    /// Merged item by item rather than replaced.
    public var isItemized: Bool { self == .tags || self == .identifiers }
}

extension MetadataProposal: Hashable {
    /// Hashes the result id (equal proposals share it), so proposals can be navigation values.
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// One value inside an itemised field (a tag, an identifier).
public struct ProposalItem: Sendable, Equatable, Identifiable {
    public enum Change: Sendable, Equatable {
        /// Not in the book yet.
        case add
        /// The book has this type with another value (identifiers).
        case replace(old: String)
        /// The book already has it.
        case same
    }

    /// Tag name, or identifier type.
    public var id: String
    public var label: String
    public var change: Change
    public var isOn: Bool
    /// Why it cannot be applied, or `nil`.
    public var unavailable: String?
}

/// One field of the comparison.
public struct ProposalRow: Sendable, Equatable, Identifiable {
    public enum Status: Sendable, Equatable {
        /// The proposal says the same as the book (after the server's equivalences).
        case identical
        case differs
    }

    public var field: ProposalField
    public var id: ProposalField { field }
    /// Display text of the book's value ("" when empty).
    public var current: String
    /// Display text of the proposed value.
    public var proposed: String
    public var status: Status
    /// The book has no value for this field (so the default is to fill it).
    public var currentIsEmpty: Bool
    public var isOn: Bool
    /// Why the field cannot be applied, or `nil`.
    public var unavailable: String?
    /// Tags and identifiers, item by item.
    public var items: [ProposalItem]

    /// Items that would change something.
    public var changingItems: [ProposalItem] { items.filter { $0.change != .same } }
}

/// Current book vs a provider proposal, field by field, with the user's choices. Pure: the app
/// renders it and applies `edited` through `BookEditor.save` (and `coverURL` through
/// `BookEditor.replaceCover`).
public struct ProposalComparison: Sendable, Equatable {
    public let current: BookMetadata
    public let proposal: MetadataProposal
    public let identifiersKnown: Bool
    public let hasCover: Bool
    public private(set) var rows: [ProposalRow]

    /// - Parameters:
    ///   - current: the book as just loaded from the server (with the edit form).
    ///   - canEdit: `false` makes every field unavailable (no edit role).
    public init(current: BookMetadata, identifiersKnown: Bool, hasCover: Bool, proposal: MetadataProposal,
                vocabulary: LibraryVocabulary, canEdit: Bool = true) {
        self.current = current
        self.proposal = proposal
        self.identifiersKnown = identifiersKnown
        self.hasCover = hasCover
        self.rows = Self.makeRows(current: current, identifiersKnown: identifiersKnown, hasCover: hasCover,
                                  proposal: proposal, vocabulary: vocabulary, canEdit: canEdit)
    }

    // MARK: - Reading

    public func row(_ field: ProposalField) -> ProposalRow? { rows.first { $0.field == field } }

    /// Fields with a different proposed value, in display order.
    public var changedRows: [ProposalRow] { rows.filter { $0.status == .differs } }

    /// Fields where the provider agrees with the book (shown collapsed under "No change").
    public var identicalRows: [ProposalRow] { rows.filter { $0.status == .identical } }

    /// Fields (or items) switched on that can be applied.
    public var selectedFields: [ProposalField] {
        rows.filter { row in
            guard row.status == .differs, row.unavailable == nil else { return false }
            return row.field.isItemized ? row.items.contains { $0.isOn && $0.unavailable == nil && $0.change != .same } : row.isOn
        }.map(\.field)
    }

    public var hasSelection: Bool { !selectedFields.isEmpty }

    /// The book's metadata with the chosen values applied (tags and identifiers merged).
    public var edited: BookMetadata { apply(to: current) }

    /// Applies the chosen values to `target` (the loaded book, or an editor's draft): replaced
    /// fields take the proposed value; chosen tags are added to the target's tags and chosen
    /// identifiers added or replaced by type, leaving the target's other values alone.
    public func apply(to target: BookMetadata) -> BookMetadata {
        var value = target
        for field in selectedFields {
            switch field {
            case .cover: break
            case .title: value.title = proposal.title
            case .authors: value.authors = proposal.authors
            case .series:
                value.series = proposal.series
                value.seriesIndex = proposal.seriesIndex
            case .description: value.comments = proposal.description
            case .publisher: value.publisher = proposal.publisher
            case .pubdate: value.pubdate = proposal.pubdate
            case .languages: value.languages = proposal.languages
            case .rating: value.rating = proposal.rating
            case .tags:
                for item in row(.tags)?.items ?? [] where item.isOn && item.unavailable == nil && item.change == .add {
                    if !value.tags.contains(where: { $0.lowercased() == item.id.lowercased() }) { value.tags.append(item.id) }
                }
            case .identifiers:
                for item in row(.identifiers)?.items ?? [] where item.isOn && item.unavailable == nil && item.change != .same {
                    guard let proposed = proposal.identifiers.first(where: { $0.type == item.id }) else { continue }
                    if let index = value.identifiers.firstIndex(where: { $0.type.lowercased() == item.id }) {
                        value.identifiers[index].value = proposed.value
                    } else {
                        value.identifiers.append(proposed)
                    }
                }
            }
        }
        return value
    }

    /// The cover to fetch, when the cover is switched on.
    public var coverURL: String? {
        selectedFields.contains(.cover) ? proposal.coverURL : nil
    }

    // MARK: - Choosing

    public mutating func set(_ field: ProposalField, on: Bool) {
        guard let index = rows.firstIndex(where: { $0.field == field }), rows[index].unavailable == nil else { return }
        rows[index].isOn = on
        if rows[index].field.isItemized {
            for item in rows[index].items.indices where rows[index].items[item].unavailable == nil && rows[index].items[item].change != .same {
                rows[index].items[item].isOn = on
            }
        }
    }

    public mutating func set(_ field: ProposalField, item: String, on: Bool) {
        guard let index = rows.firstIndex(where: { $0.field == field }),
              let itemIndex = rows[index].items.firstIndex(where: { $0.id == item }),
              rows[index].items[itemIndex].unavailable == nil else { return }
        rows[index].items[itemIndex].isOn = on
        rows[index].isOn = rows[index].items.contains { $0.isOn && $0.change != .same }
    }

    /// Switches every available changed field on or off.
    public mutating func setAll(_ on: Bool) {
        for row in changedRows where row.unavailable == nil { set(row.field, on: on) }
    }

    // MARK: - Building

    static func isPlaceholder(_ text: String) -> Bool {
        let key = NameKey.key(text)
        return key.isEmpty || key == "unknown" || AuthorPlaceholders.isPlaceholder(text)
    }

    /// Why the full edit form cannot be used for this book (the protector's refusals, checked up
    /// front so the user sees them before committing).
    public static func fullFormBlocker(for current: BookMetadata, knownAuthors: [String]) -> String? {
        let commaTags = ServerValueRules.commaValues(current.tags)
        if !commaTags.isEmpty {
            return "This book has the tag “\(commaTags[0])”, which contains a comma. Saving this field re-sends every field and the server would split that tag."
        }
        let hazards = ServerValueRules.descriptionHazards(current.comments)
        if !hazards.isEmpty {
            return "The book’s description contains \(hazards[0]). Saving this field re-sends the description and the server would change it."
        }
        for author in current.authors where !ServerValueRules.renameVictims(of: author, among: knownAuthors).isEmpty {
            return "Saving this field re-sends the author “\(author)”, which the server would match to another author and rename."
        }
        return nil
    }

    static func renameProblem(_ value: String, among names: [String], kind: String) -> String? {
        let victims = ServerValueRules.renameVictims(of: value, among: names)
        guard let first = victims.first else { return nil }
        return "The server would rename the existing \(kind) “\(first)” to “\(value)” on every book."
    }

    static func makeRows(current: BookMetadata, identifiersKnown: Bool, hasCover: Bool, proposal: MetadataProposal,
                         vocabulary: LibraryVocabulary, canEdit: Bool) -> [ProposalRow] {
        let noEdit = canEdit ? nil : "Editing needs the edit permission on the server."
        let formBlocker = fullFormBlocker(for: current, knownAuthors: vocabulary.authors)
        var rows: [ProposalRow] = []

        func add(_ field: ProposalField, current currentText: String, proposed: String, identical: Bool, empty: Bool, unavailable: String? = nil) {
            // A first description is saved through the form as well (`FullFormChange.comments`).
            let needsForm = field.usesFullForm || (field == .description && empty)
            let reason = noEdit ?? (needsForm ? formBlocker : nil) ?? unavailable
            rows.append(ProposalRow(field: field, current: currentText, proposed: proposed, status: identical ? .identical : .differs,
                                    currentIsEmpty: empty, isOn: !identical && empty && reason == nil, unavailable: identical ? nil : reason, items: []))
        }

        if let cover = proposal.coverURL {
            add(.cover, current: hasCover ? "Current cover" : "", proposed: cover, identical: false, empty: !hasCover)
        }
        if !proposal.title.isEmpty {
            add(.title, current: current.title, proposed: proposal.title, identical: proposal.title == current.title,
                empty: isPlaceholder(current.title))
        }
        if !proposal.authors.isEmpty {
            let problem = proposal.authors.first { $0.contains("&") }.map { "“\($0)” contains “&”, which the server treats as a separator between authors." }
                ?? proposal.authors.lazy.compactMap { renameProblem($0, among: vocabulary.authors, kind: "author") }.first
            add(.authors, current: current.authors.joined(separator: " & "), proposed: proposal.authors.joined(separator: " & "),
                identical: proposal.authors == current.authors, empty: current.authors.allSatisfy(isPlaceholder), unavailable: problem)
        }
        if let series = proposal.series {
            let index = proposal.seriesIndex ?? 1
            let same = current.series == series && abs((current.seriesIndex ?? 1) - index) < 0.0001
            add(.series, current: current.series.map { "\($0) #\(SeriesIndexValue.text(current.seriesIndex ?? 1))" } ?? "",
                proposed: "\(series) #\(SeriesIndexValue.text(index))", identical: same, empty: current.series == nil,
                unavailable: renameProblem(series, among: vocabulary.series, kind: "series"))
        }
        if let description = proposal.description {
            let same = ServerValueRules.normalisedDescription(description) == ServerValueRules.normalisedDescription(current.comments)
            add(.description, current: current.comments ?? "", proposed: description, identical: same, empty: (current.comments ?? "").isEmpty)
        }
        if let publisher = proposal.publisher {
            add(.publisher, current: current.publisher ?? "", proposed: publisher, identical: publisher == current.publisher,
                empty: current.publisher == nil, unavailable: renameProblem(publisher, among: vocabulary.publishers, kind: "publisher"))
        }
        if let pubdate = proposal.pubdate {
            let text = proposal.pubdateIsYearOnly ? String(pubdate.year) : pubdate.formValue
            let same = proposal.pubdateIsYearOnly ? current.pubdate?.year == pubdate.year : current.pubdate == pubdate
            add(.pubdate, current: current.pubdate?.formValue ?? "", proposed: text, identical: same, empty: current.pubdate == nil)
        }
        if !proposal.languages.isEmpty {
            let same = proposal.languages.map { $0.lowercased() }.sorted() == current.languages.map { $0.lowercased() }.sorted()
            add(.languages, current: current.languages.joined(separator: ", "), proposed: proposal.languages.joined(separator: ", "),
                identical: same, empty: current.languages.isEmpty)
        }
        if let rating = proposal.rating {
            add(.rating, current: current.rating.map { RatingValue.stars($0) + " ★" } ?? "", proposed: RatingValue.stars(rating) + " ★",
                identical: rating == current.rating, empty: current.rating == nil)
        }
        if !proposal.identifiers.isEmpty {
            let existing = MetadataComparison.identifierMap(current.identifiers)
            let reason = noEdit ?? formBlocker ?? (identifiersKnown ? nil : "The book’s identifiers could not be loaded, so they cannot be merged safely.")
            var items: [ProposalItem] = []
            for identifier in proposal.identifiers {
                let change: ProposalItem.Change
                if let old = existing[identifier.type] {
                    change = old == identifier.value ? .same : .replace(old: old)
                } else {
                    change = .add
                }
                items.append(ProposalItem(id: identifier.type, label: "\(identifier.type): \(identifier.value)", change: change,
                                          isOn: change == .add && reason == nil, unavailable: change == .same ? nil : reason))
            }
            let identical = items.allSatisfy { $0.change == .same }
            rows.append(ProposalRow(
                field: .identifiers,
                current: current.identifiers.map { "\($0.type): \($0.value)" }.joined(separator: ", "),
                proposed: proposal.identifiers.map { "\($0.type): \($0.value)" }.joined(separator: ", "),
                status: identical ? .identical : .differs, currentIsEmpty: current.identifiers.isEmpty,
                isOn: items.contains { $0.isOn }, unavailable: identical ? nil : reason, items: items
            ))
        }
        if !proposal.tags.isEmpty {
            let empty = current.tags.isEmpty
            var items: [ProposalItem] = []
            for tag in proposal.tags {
                let present = current.tags.contains { $0.lowercased() == tag.lowercased() }
                let problem = noEdit ?? (tag.contains(",") ? "“\(tag)” contains a comma, which the server treats as a separator." : nil)
                    ?? renameProblem(tag, among: vocabulary.tags, kind: "tag")
                items.append(ProposalItem(id: tag, label: tag, change: present ? .same : .add,
                                          isOn: !present && empty && problem == nil, unavailable: present ? nil : problem))
            }
            let identical = items.allSatisfy { $0.change == .same }
            rows.append(ProposalRow(
                field: .tags, current: current.tags.joined(separator: ", "), proposed: proposal.tags.joined(separator: ", "),
                status: identical ? .identical : .differs, currentIsEmpty: empty, isOn: items.contains { $0.isOn },
                unavailable: identical ? nil : noEdit, items: items
            ))
        }
        let order = ProposalField.allCases
        return rows.sorted { order.firstIndex(of: $0.field)! < order.firstIndex(of: $1.field)! }
    }
}
