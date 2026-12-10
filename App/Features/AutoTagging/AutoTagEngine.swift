import Foundation
import FoundationModels
import LibraryStore
import LibrarySync

/// Whether Apple Intelligence on-device tagging can run on this device right now.
enum AutoTagAvailability: Equatable, Sendable {
    case available
    case unavailable(String)

    var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }

    var reason: String? {
        if case .unavailable(let message) = self { return message }
        return nil
    }
}

/// Everything the on-device tagger needs about a single book.
struct AutoTagBookInput: Sendable, Equatable {
    var bookID: Int
    var title: String
    var authors: [String]
    var series: String?
    var descriptionPlainText: String?
    var existingTags: [String]
    var publisher: String?
    var languages: [String]

    init(bookID: Int, title: String, authors: [String] = [], series: String? = nil,
         descriptionPlainText: String? = nil, existingTags: [String] = [],
         publisher: String? = nil, languages: [String] = []) {
        self.bookID = bookID
        self.title = title
        self.authors = authors
        self.series = series
        self.descriptionPlainText = descriptionPlainText
        self.existingTags = existingTags
        self.publisher = publisher
        self.languages = languages
    }

    init(detail: BookDetail) {
        self.init(
            bookID: detail.id,
            title: detail.item.title,
            authors: detail.authors.map(\.name),
            series: detail.series?.name,
            descriptionPlainText: AutoTagNormalizer.plainText(fromHTML: detail.comments),
            existingTags: detail.tags.map(\.name),
            publisher: detail.publishers.first?.name,
            languages: detail.languages.map(\.name)
        )
    }

    var hasDescription: Bool {
        guard let descriptionPlainText else { return false }
        return !descriptionPlainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// One cleaned tag suggestion, noting whether it already exists in the library's tag vocabulary.
struct SuggestedTag: Sendable, Equatable, Hashable, Identifiable {
    var id: String { name }
    var name: String
    var isExistingLibraryTag: Bool
}

/// Errors surfaced to the UI when on-device generation cannot produce tags.
enum AutoTagError: LocalizedError, Equatable, Sendable {
    case unavailable(String)
    case blocked(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .unavailable(let message), .blocked(let message), .failed(let message):
            message
        }
    }
}

/// Pure text cleanup, prompt construction, and library-taxonomy alignment for suggested tags.
enum AutoTagNormalizer {
    static let defaultMaxTags = 5
    static let maxTagLength = 60
    static let maxDescriptionCharacters = 1_500
    static let maxLibraryTagsInPrompt = 80

    /// Strips HTML using `DescriptionRenderer` and trims long blurbs on a word boundary so they fit
    /// comfortably inside the on-device model's context window.
    static func plainText(fromHTML html: String?, maxCharacters: Int = maxDescriptionCharacters) -> String? {
        guard let html, !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let rendered = String(DescriptionRenderer.render(html).characters)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rendered.isEmpty else { return nil }
        guard rendered.count > maxCharacters else { return rendered }
        let prefix = rendered.prefix(maxCharacters)
        if let lastSpace = prefix.lastIndex(where: \.isWhitespace) {
            let trimmed = String(prefix[..<lastSpace]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed + "…" }
        }
        return String(prefix).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    /// Cleans raw LLM tag strings: splits accidental commas (CWA splits comma tags), strips
    /// hashtags and extra whitespace, drops tags already on the book, adopts exact spellings from
    /// `libraryTags` to prevent case-insensitive renames, and deduplicates.
    static func normalize(raw: [String], existingOnBook: [String], libraryTags: [String],
                          maxCount: Int = defaultMaxTags) -> [SuggestedTag] {
        var libraryByFolded: [String: String] = [:]
        var libraryByKey: [String: String] = [:]
        for tag in libraryTags {
            let trimmed = cleanTagText(tag)
            guard !trimmed.isEmpty else { continue }
            let folded = NameKey.folded(trimmed)
            let key = NameKey.key(trimmed)
            if libraryByFolded[folded] == nil { libraryByFolded[folded] = trimmed }
            if !key.isEmpty, libraryByKey[key] == nil { libraryByKey[key] = trimmed }
        }

        let bookFolded = Set(existingOnBook.map(NameKey.folded))
        let bookKeys = Set(existingOnBook.map(NameKey.key).filter { !$0.isEmpty })

        var seenFolded: Set<String> = []
        var seenKeys: Set<String> = []
        var result: [SuggestedTag] = []

        let pieces = raw.flatMap { item -> [String] in
            item.split(separator: ",").map(String.init)
        }

        for piece in pieces {
            let cleaned = cleanTagText(piece)
            guard !cleaned.isEmpty, cleaned.count <= maxTagLength else { continue }
            let folded = NameKey.folded(cleaned)
            let key = NameKey.key(cleaned)
            guard !folded.isEmpty, !key.isEmpty else { continue }
            guard !bookFolded.contains(folded), !bookKeys.contains(key) else { continue }

            let canonical = libraryByFolded[folded] ?? libraryByKey[key]
            let finalName = canonical ?? cleaned
            let finalFolded = NameKey.folded(finalName)
            let finalKey = NameKey.key(finalName)

            guard !seenFolded.contains(finalFolded), !seenKeys.contains(finalKey) else { continue }
            seenFolded.insert(finalFolded)
            seenKeys.insert(finalKey)
            result.append(SuggestedTag(name: finalName, isExistingLibraryTag: canonical != nil))
            if result.count >= maxCount { break }
        }

        return result
    }

    /// Trims, removes leading `#`, replaces semicolons/newlines and collapses internal whitespace.
    private static func cleanTagText(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasPrefix("#") {
            value.removeFirst()
            value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        value = value.replacingOccurrences(of: ",", with: " ")
        return value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Loads library tags from the store: the most-used tags first (for the prompt) and all tags
    /// (for exact spelling matching).
    static func loadLibraryTags(from store: LibraryStore) -> (top: [String], all: [String]) {
        let facets = (try? store.facetValues(.tag)) ?? []
        let sorted = facets.sorted { lhs, rhs in
            if lhs.bookCount != rhs.bookCount { return lhs.bookCount > rhs.bookCount }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        let all = sorted.map(\.name)
        let top = Array(all.prefix(maxLibraryTagsInPrompt))
        return (top, all)
    }

    /// Builds a compact, high-signal prompt for the on-device content-tagging model.
    static func prompt(for input: AutoTagBookInput, topLibraryTags: [String]) -> String {
        var lines: [String] = []
        lines.append("Title: \(input.title)")
        if !input.authors.isEmpty {
            lines.append("Authors: \(input.authors.joined(separator: ", "))")
        }
        if let series = input.series, !series.isEmpty {
            lines.append("Series: \(series)")
        }
        if !input.languages.isEmpty {
            lines.append("Language: \(input.languages.joined(separator: ", "))")
        }
        if let publisher = input.publisher, !publisher.isEmpty {
            lines.append("Publisher: \(publisher)")
        }
        if !input.existingTags.isEmpty {
            lines.append("Already tagged with (do not repeat): \(input.existingTags.joined(separator: ", "))")
        }
        if let description = input.descriptionPlainText, !description.isEmpty {
            lines.append("Description: \(description)")
        }
        if !topLibraryTags.isEmpty {
            lines.append("Existing library tags (reuse exact spelling when applicable): \(topLibraryTags.joined(separator: ", "))")
        }
        return lines.joined(separator: "\n")
    }
}

/// Structured output enforced by Apple's on-device FoundationModels guided generation.
@Generable
private struct BookTagOutput: Sendable {
    @Guide(description: "2 to 5 concise genre, theme, or subject tags for this book in Title Case. No commas or hashtags.", .count(1...5))
    var tags: [String]
}

/// Calls Apple's on-device `FoundationModels` content-tagging model.
enum AppleIntelligenceTagGenerator {
    private static let instructions = """
        You are a librarian tagging books for a personal Calibre library. \
        Suggest 2 to 5 concise, accurate genre, theme, or subject tags in Title Case. \
        Prefer reusing matching tags from the existing library tags list with their exact spelling. \
        Only create a new tag when no existing tag fits. \
        Never include the book title, author name, series name, commas, or hashtags.
        """

    private static func makeModel() -> SystemLanguageModel {
        SystemLanguageModel(useCase: .contentTagging, guardrails: .permissiveContentTransformations)
    }

    static func availability() -> AutoTagAvailability {
        switch makeModel().availability {
        case .available:
            return .available
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return .unavailable("This device does not support Apple Intelligence.")
            case .appleIntelligenceNotEnabled:
                return .unavailable("Turn on Apple Intelligence in Settings to auto-tag books on device.")
            case .modelNotReady:
                return .unavailable("Apple Intelligence is still downloading its on-device model. Try again in a moment.")
            @unknown default:
                return .unavailable("On-device Apple Intelligence is not available right now.")
            }
        }
    }

    static func suggestTags(for input: AutoTagBookInput, topLibraryTags: [String],
                            allLibraryTags: [String]) async throws -> [SuggestedTag] {
        let model = makeModel()
        if case .unavailable = model.availability {
            throw AutoTagError.unavailable(availability().reason ?? "On-device Apple Intelligence is unavailable.")
        }
        let session = LanguageModelSession(model: model, instructions: instructions)
        let prompt = AutoTagNormalizer.prompt(for: input, topLibraryTags: topLibraryTags)
        do {
            let response = try await session.respond(to: prompt, generating: BookTagOutput.self)
            return AutoTagNormalizer.normalize(
                raw: response.content.tags,
                existingOnBook: input.existingTags,
                libraryTags: allLibraryTags
            )
        } catch let error as CancellationError {
            throw error
        } catch {
            throw mapError(error)
        }
    }

    private static func mapError(_ error: any Error) -> AutoTagError {
        let description = error.localizedDescription
        let lowered = description.lowercased()
        if lowered.contains("guardrail") || lowered.contains("safety") || lowered.contains("refus") {
            return .blocked("Apple Intelligence declined to tag this book’s description.")
        }
        if lowered.contains("context") || lowered.contains("token") {
            return .failed("The book’s description was too long for the on-device model.")
        }
        if lowered.contains("asset") || lowered.contains("not ready") || lowered.contains("unavailable") {
            return .unavailable("The on-device Apple Intelligence model is not ready right now.")
        }
        return .failed(description.isEmpty ? "Could not suggest tags on device." : description)
    }
}

/// Injectable service boundary for single-book and batch auto-tagging.
struct AutoTagService: Sendable {
    var availability: @Sendable () -> AutoTagAvailability
    var suggest: @Sendable (_ input: AutoTagBookInput, _ topLibraryTags: [String], _ allLibraryTags: [String]) async throws -> [SuggestedTag]
    var saveTags: @Sendable (_ bookID: Int, _ title: String, _ tagsToAdd: [String]) async -> BulkOutcome

    static func live(editor: BookEditor) -> AutoTagService {
        AutoTagService(
            availability: { AppleIntelligenceTagGenerator.availability() },
            suggest: { input, top, all in
                try await AppleIntelligenceTagGenerator.suggestTags(for: input, topLibraryTags: top, allLibraryTags: all)
            },
            saveTags: { bookID, title, tags in
                await editor.bulkEdit(.addTags(tags), bookID: bookID, position: 0, titleHints: [title])
            }
        )
    }

    #if DEBUG
    func stubbing(tags: [String]) -> AutoTagService {
        var copy = self
        copy.availability = { .available }
        copy.suggest = { input, _, all in
            AutoTagNormalizer.normalize(raw: tags, existingOnBook: input.existingTags, libraryTags: all)
        }
        return copy
    }
    #endif
}
