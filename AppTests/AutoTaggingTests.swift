import Foundation
import LibraryStore
import LibrarySync
import Testing
@testable import Colophon

@Suite("auto-tag normalizer")
struct AutoTagNormalizerTests {
    @Test func adoptsLibrarySpellingsSplitsCommasAndDropsExistingBookTags() {
        let libraryTags = ["Sci-Fi", "Historical Fiction", "Mystery", "Émigré"]
        let raw = [
            "#scifi",
            "historical fiction, Thriller",
            "MYSTERY",
            "emigre",
            "Space Opera",
            "space-opera",
            String(repeating: "x", count: 80),
            "   ",
        ]
        let result = AutoTagNormalizer.normalize(
            raw: raw,
            existingOnBook: ["mystery"],
            libraryTags: libraryTags
        )
        #expect(result == [
            SuggestedTag(name: "Sci-Fi", isExistingLibraryTag: true),
            SuggestedTag(name: "Historical Fiction", isExistingLibraryTag: true),
            SuggestedTag(name: "Thriller", isExistingLibraryTag: false),
            SuggestedTag(name: "Émigré", isExistingLibraryTag: true),
            SuggestedTag(name: "Space Opera", isExistingLibraryTag: false),
        ])
    }

    @Test func capsAtMaxCount() {
        let result = AutoTagNormalizer.normalize(
            raw: ["One", "Two", "Three", "Four", "Five", "Six", "Seven"],
            existingOnBook: [],
            libraryTags: [],
            maxCount: 5
        )
        #expect(result.count == 5)
    }

    @Test func plainTextStripsHTMLAndTruncatesOnWordBoundary() {
        let html = "<p>A <b>gripping</b> story of <i>exploration</i> and discovery.</p>"
        #expect(AutoTagNormalizer.plainText(fromHTML: html) == "A gripping story of exploration and discovery.")

        let long = "<p>" + Array(repeating: "word", count: 40).joined(separator: " ") + "</p>"
        let truncated = AutoTagNormalizer.plainText(fromHTML: long, maxCharacters: 25)
        #expect(truncated == "word word word word word…")
    }

    @Test func promptIncludesMetadataAndVocabulary() {
        let input = AutoTagBookInput(
            bookID: 1,
            title: "Dune",
            authors: ["Frank Herbert"],
            series: "Dune",
            descriptionPlainText: "Desert planet politics and ecology.",
            existingTags: ["Classic"],
            publisher: "Chilton",
            languages: ["English"]
        )
        let prompt = AutoTagNormalizer.prompt(for: input, topLibraryTags: ["Science Fiction", "Fantasy"])
        #expect(prompt.contains("Title: Dune"))
        #expect(prompt.contains("Authors: Frank Herbert"))
        #expect(prompt.contains("Series: Dune"))
        #expect(prompt.contains("Already tagged with (do not repeat): Classic"))
        #expect(prompt.contains("Description: Desert planet politics and ecology."))
        #expect(prompt.contains("Science Fiction, Fantasy"))
    }
}

private actor SaveRecorder {
    var attempts: [Int: Int] = [:]
    var savedByBook: [Int: [String]] = [:]
    var lastSingle: (Int, String, [String])?
    var savedOrder: [Int] = []

    func recordSingle(id: Int, title: String, tags: [String]) -> BulkOutcome {
        lastSingle = (id, title, tags)
        return .succeeded
    }

    func recordBatch(id: Int, tags: [String], failFirstForBook: Int? = nil) -> BulkOutcome {
        attempts[id, default: 0] += 1
        if id == failFirstForBook, attempts[id] == 1 {
            return .failed("Temporary failure")
        }
        savedByBook[id] = tags
        savedOrder.append(id)
        return .succeeded
    }
}

@MainActor
@Suite("auto-tag book model")
struct AutoTagBookModelTests {
    @Test func unavailableReportsReason() async {
        let service = AutoTagService(
            availability: { .unavailable("Apple Intelligence is off.") },
            suggest: { _, _, _ in Issue.record("should not suggest when unavailable"); return [] },
            saveTags: { _, _, _ in .succeeded }
        )
        let model = AutoTagBookModel(
            input: AutoTagBookInput(bookID: 7, title: "Dune"),
            service: service,
            topLibraryTags: [],
            allLibraryTags: []
        )
        await model.generate()
        #expect(model.state == .unavailable("Apple Intelligence is off."))
    }

    @Test func generateToggleAndApplySavesSelectedTagsOnly() async {
        let recorder = SaveRecorder()
        let service = AutoTagService(
            availability: { .available },
            suggest: { _, _, _ in
                [
                    SuggestedTag(name: "Science Fiction", isExistingLibraryTag: true),
                    SuggestedTag(name: "Ecology", isExistingLibraryTag: false),
                ]
            },
            saveTags: { id, title, tags in
                await recorder.recordSingle(id: id, title: title, tags: tags)
            }
        )
        let model = AutoTagBookModel(
            input: AutoTagBookInput(bookID: 42, title: "Dune"),
            service: service,
            topLibraryTags: ["Science Fiction"],
            allLibraryTags: ["Science Fiction"]
        )
        await model.generate()
        #expect(model.selectedTags == ["Science Fiction", "Ecology"])

        model.toggle(SuggestedTag(name: "Ecology", isExistingLibraryTag: false))
        #expect(model.selectedTags == ["Science Fiction"])

        let ok = await model.apply()
        #expect(ok)
        #expect(model.didSave)
        let saved = await recorder.lastSingle
        #expect(saved?.0 == 42)
        #expect(saved?.1 == "Dune")
        #expect(saved?.2 == ["Science Fiction"])
    }

    @Test func saveFailureSurfacesError() async {
        let service = AutoTagService(
            availability: { .available },
            suggest: { _, _, _ in [SuggestedTag(name: "Fantasy", isExistingLibraryTag: false)] },
            saveTags: { _, _, _ in .failed("Server unreachable") }
        )
        let model = AutoTagBookModel(
            input: AutoTagBookInput(bookID: 5, title: "Book"),
            service: service,
            topLibraryTags: [],
            allLibraryTags: []
        )
        await model.generate()
        let ok = await model.apply()
        #expect(!ok)
        #expect(!model.didSave)
        #expect(model.saveError == "Server unreachable")
    }
}

@MainActor
@Suite("batch auto-tag model")
struct BatchAutoTagModelTests {
    private func makeStoreWithUntaggedBooks() throws -> LibraryStore {
        let store = try LibraryStore.inMemory()
        _ = try store.upsertBooks([
            BookInput(id: 1, uuid: "u1", title: "Tagged Book", titleSort: "Tagged Book", authors: ["Author A"],
                      authorSort: "Author A", tags: ["Mystery"], languages: ["English"], comments: "Has tags",
                      hasCover: true, dateAdded: Date(timeIntervalSince1970: 100)),
            BookInput(id: 2, uuid: "u2", title: "Untagged One", titleSort: "Untagged One", authors: ["Author B"],
                      authorSort: "Author B", tags: [], languages: ["English"], comments: "Space battle in orbit",
                      hasCover: true, dateAdded: Date(timeIntervalSince1970: 200)),
            BookInput(id: 3, uuid: "u3", title: "Untagged Two", titleSort: "Untagged Two", authors: ["Author C"],
                      authorSort: "Author C", tags: [], languages: ["English"], comments: "Another galactic voyage",
                      hasCover: true, dateAdded: Date(timeIntervalSince1970: 300)),
        ])
        return store
    }

    @Test func batchUnifiesNewTagSpellingAcrossBooksAndRetriesFailures() async throws {
        let store = try makeStoreWithUntaggedBooks()
        let recorder = SaveRecorder()

        let service = AutoTagService(
            availability: { .available },
            suggest: { input, _, known in
                // Book 3 runs first (newest dateAdded), introduces "Space Opera";
                // Book 2 proposes lowercase "space opera" and should adopt Book 3's spelling.
                let raw = input.bookID == 3 ? ["Space Opera", "Mystery"] : ["space opera"]
                return AutoTagNormalizer.normalize(raw: raw, existingOnBook: input.existingTags, libraryTags: known)
            },
            saveTags: { id, _, tags in
                await recorder.recordBatch(id: id, tags: tags, failFirstForBook: 2)
            }
        )

        let model = BatchAutoTagModel(store: store, service: service, archived: .hide)
        await model.start()

        #expect(model.stage == .reviewing)
        #expect(model.entries.map(\.id) == [3, 2])
        #expect(model.entries[0].suggested == [
            SuggestedTag(name: "Space Opera", isExistingLibraryTag: false),
            SuggestedTag(name: "Mystery", isExistingLibraryTag: true),
        ])
        // Book 2 adopted Book 3's exact spelling while still marked as a new library tag.
        #expect(model.entries[1].suggested == [
            SuggestedTag(name: "Space Opera", isExistingLibraryTag: false),
        ])

        await model.applySelected()
        #expect(model.stage == .finished)
        #expect(model.savedCount == 1)
        #expect(model.failedSaveCount == 1)
        let firstPass = await recorder.savedByBook
        #expect(firstPass[3] == ["Space Opera", "Mystery"])
        #expect(firstPass[2] == nil)

        await model.retryFailed()
        #expect(model.stage == .finished)
        #expect(model.savedCount == 2)
        #expect(model.failedSaveCount == 0)
        let secondPass = await recorder.savedByBook
        #expect(secondPass[2] == ["Space Opera"])
    }

    @Test func toggleBookSkipsItDuringApply() async throws {
        let store = try makeStoreWithUntaggedBooks()
        let recorder = SaveRecorder()
        let service = AutoTagService(
            availability: { .available },
            suggest: { _, _, _ in [SuggestedTag(name: "Fiction", isExistingLibraryTag: false)] },
            saveTags: { id, _, tags in
                await recorder.recordBatch(id: id, tags: tags)
            }
        )
        let model = BatchAutoTagModel(store: store, service: service, archived: .hide)
        await model.start()
        #expect(model.readyBookCount == 2)
        model.toggleBook(2)
        #expect(model.readyBookCount == 1)
        await model.applySelected()
        let savedIDs = await recorder.savedOrder
        #expect(savedIDs == [3])
    }

    @Test func emptyUntaggedLibraryShowsEmptyStage() async throws {
        let store = try LibraryStore.inMemory()
        _ = try store.upsertBooks([
            BookInput(id: 1, uuid: "u1", title: "Already Tagged", titleSort: "Already Tagged", authors: ["Author"],
                      authorSort: "Author", tags: ["Classic"], languages: ["English"], hasCover: true, dateAdded: Date()),
        ])
        let service = AutoTagService(
            availability: { .available },
            suggest: { _, _, _ in [] },
            saveTags: { _, _, _ in .succeeded }
        )
        let model = BatchAutoTagModel(store: store, service: service, archived: .hide)
        await model.start()
        #expect(model.stage == .empty)
    }
}
