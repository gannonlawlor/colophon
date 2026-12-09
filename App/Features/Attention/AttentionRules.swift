import Foundation
import LibraryStore

extension AttentionRule {
    var title: String {
        switch self {
        case .noCover: "No Cover"
        case .noDescription: "No Description"
        case .noTags: "No Tags"
        case .noSeries: "No Series"
        case .noIdentifiers: "No Identifiers"
        case .noLanguage: "No Language"
        case .noPublisher: "No Publisher"
        case .noPubdate: "No Publication Date"
        case .unknownAuthor: "Unknown Author"
        case .fileNameTitle: "Title Looks Like a File Name"
        }
    }

    /// One line under the title.
    var explanation: String {
        switch self {
        case .noCover: "Books without a cover image."
        case .noDescription: "Books with an empty description."
        case .noTags: "Books without any tag."
        case .noSeries: "Books not in a series. Many books are standalone; dismiss those."
        case .noIdentifiers: "No ISBN or other identifier. Books whose identifiers have not been loaded yet are not counted."
        case .noLanguage: "Books without a language."
        case .noPublisher: "Books without a publisher."
        case .noPubdate: "No publication date, or calibre’s placeholder (year 101). Books whose details have not loaded yet are not counted."
        case .unknownAuthor: "The author is missing or a placeholder such as “Unknown”."
        case .fileNameTitle: "Titles ending in .epub, .pdf and so on, or words joined by underscores."
        }
    }

    var systemImage: String {
        switch self {
        case .noCover: "photo"
        case .noDescription: "text.alignleft"
        case .noTags: "tag"
        case .noSeries: "books.vertical"
        case .noIdentifiers: "barcode"
        case .noLanguage: "globe"
        case .noPublisher: "building.2"
        case .noPubdate: "calendar"
        case .unknownAuthor: "person.crop.circle.badge.questionmark"
        case .fileNameTitle: "doc.text"
        }
    }

    /// "Missing cover" for the fix flow.
    var shortProblem: String {
        switch self {
        case .noCover: "Missing cover"
        case .noDescription: "Missing description"
        case .noTags: "Missing tags"
        case .noSeries: "Not in a series"
        case .noIdentifiers: "Missing identifiers"
        case .noLanguage: "Missing language"
        case .noPublisher: "Missing publisher"
        case .noPubdate: "Missing publication date"
        case .unknownAuthor: "Unknown author"
        case .fileNameTitle: "Title looks like a file name"
        }
    }

    /// Off by default: "not in a series" and "no publisher" are normal for many books.
    var isOnByDefault: Bool { self != .noSeries && self != .noPublisher }
}

extension MetadataGap {
    /// The needs-attention rule for a Recently Added indicator.
    var rule: AttentionRule {
        switch self {
        case .cover: .noCover
        case .description: .noDescription
        case .tags: .noTags
        case .series: .noSeries
        case .identifiers: .noIdentifiers
        }
    }
}

/// Which rules count, and whether archived books are included (per device, `UserDefaults`).
struct AttentionPreferences {
    let defaults: UserDefaults

    private enum Key {
        static let disabled = "attention.disabledRules"
        static let enabled = "attention.enabledRules"
        static let archived = "attention.includeArchived"
    }

    func isEnabled(_ rule: AttentionRule) -> Bool {
        if (defaults.stringArray(forKey: Key.enabled) ?? []).contains(rule.rawValue) { return true }
        if (defaults.stringArray(forKey: Key.disabled) ?? []).contains(rule.rawValue) { return false }
        return rule.isOnByDefault
    }

    func setEnabled(_ rule: AttentionRule, _ on: Bool) {
        var enabled = Set(defaults.stringArray(forKey: Key.enabled) ?? [])
        var disabled = Set(defaults.stringArray(forKey: Key.disabled) ?? [])
        if on {
            enabled.insert(rule.rawValue)
            disabled.remove(rule.rawValue)
        } else {
            disabled.insert(rule.rawValue)
            enabled.remove(rule.rawValue)
        }
        defaults.set(enabled.sorted(), forKey: Key.enabled)
        defaults.set(disabled.sorted(), forKey: Key.disabled)
    }

    var enabledRules: [AttentionRule] { AttentionRule.allCases.filter(isEnabled) }

    var includesArchived: Bool {
        get { defaults.bool(forKey: Key.archived) }
        nonmutating set { defaults.set(newValue, forKey: Key.archived) }
    }

    var archivedFilter: ArchivedFilter { includesArchived ? .include : .hide }

    func reset() {
        for key in [Key.disabled, Key.enabled, Key.archived] { defaults.removeObject(forKey: key) }
    }
}

/// The live, observable form of `AttentionPreferences` (owned by `AppModel`).
@MainActor
@Observable
final class AttentionSettings {
    private(set) var enabledRules: [AttentionRule]
    var includesArchived: Bool {
        didSet { preferences.includesArchived = includesArchived }
    }
    private let preferences: AttentionPreferences

    init(defaults: UserDefaults) {
        preferences = AttentionPreferences(defaults: defaults)
        enabledRules = preferences.enabledRules
        includesArchived = preferences.includesArchived
    }

    func isEnabled(_ rule: AttentionRule) -> Bool { enabledRules.contains(rule) }

    func setEnabled(_ rule: AttentionRule, _ on: Bool) {
        preferences.setEnabled(rule, on)
        enabledRules = preferences.enabledRules
    }

    var archivedFilter: ArchivedFilter { includesArchived ? .include : .hide }

    func reset() {
        preferences.reset()
        enabledRules = preferences.enabledRules
        includesArchived = preferences.includesArchived
    }
}
