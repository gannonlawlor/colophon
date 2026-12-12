import CoreGraphics
import CWAClient
import Foundation
import ImageIO
import LibraryStore
import LibrarySync
import Testing
import UIKit
@testable import Colophon

@Suite("autocomplete and near-duplicates")
struct NameMatchingTests {
    let tags = [
        FacetValue(valueID: 1, name: "Science Fiction", bookCount: 3),
        FacetValue(valueID: 2, name: "Sci-Fi", bookCount: 9),
        FacetValue(valueID: 3, name: "Classics", bookCount: 12),
        FacetValue(valueID: 4, name: "Fiction", bookCount: 20),
        FacetValue(valueID: 5, name: "Historical Fiction", bookCount: 2),
        FacetValue(valueID: 6, name: "Mystery", bookCount: 5),
    ]

    @Test func prefixMatchesComeFirstThenWordsThenContains() {
        let rows = NameMatching.suggestions(for: "fic", in: tags)
        #expect(rows.map(\.name) == ["Fiction", "Science Fiction", "Historical Fiction", "fic"])
        #expect(rows.first?.kind == .existing(count: 20))
        #expect(rows.last?.kind == .create)
        let sci = NameMatching.suggestions(for: "sci", in: tags)
        #expect(sci.prefix(2).map(\.name) == ["Sci-Fi", "Science Fiction"], "by book count within the prefix group")
    }

    @Test func noCreateRowForAnExistingNameAndExcludedValues() {
        let rows = NameMatching.suggestions(for: "mystery", in: tags)
        #expect(rows.map(\.name) == ["Mystery"])
        #expect(NameMatching.suggestions(for: "myst", in: tags, excluding: ["Mystery"]).map(\.name) == ["myst"])
        #expect(NameMatching.suggestions(for: "  ", in: tags).isEmpty)
    }

    @Test func caseOnlyDifferencesUseTheExistingSpelling() {
        #expect(NameMatching.canonical("classics ", in: tags) == "Classics")
        #expect(NameMatching.canonical("Horror", in: tags) == "Horror")
    }

    @Test func nearDuplicatesIgnoreCaseSpacingPunctuationAndAccents() {
        #expect(NameMatching.nearDuplicates(of: "SciFi", in: tags).map(\.name) == ["Sci-Fi"])
        #expect(NameMatching.nearDuplicates(of: "sci fi", in: tags).map(\.name) == ["Sci-Fi"])
        #expect(NameMatching.nearDuplicates(of: "Sci-Fi", in: tags).isEmpty, "an exact name is not a near-duplicate")
        #expect(NameMatching.nearDuplicates(of: "sci-fi", in: tags).isEmpty, "a case-only difference is canonicalised instead")
        let authors = [FacetValue(valueID: 1, name: "Émile Zola", bookCount: 1)]
        #expect(NameMatching.nearDuplicates(of: "Emile Zola", in: authors).count == 1)
    }
}

@Suite("description markup")
struct DescriptionMarkupTests {
    @Test func simpleDescriptionsRoundTrip() throws {
        let html = "<p>Long Island, <b>1922</b>. A <i>green</i> light &amp; a <a href=\"https://example.org/x\">link</a>.</p><p>Line one<br>line two</p>"
        let markup = try #require(DescriptionMarkup.markup(fromHTML: html))
        #expect(markup == "Long Island, **1922**. A *green* light & a [link](https://example.org/x).\n\nLine one\nline two")
        #expect(DescriptionMarkup.html(fromMarkup: markup) == html)
    }

    @Test func listsHeadingsAndQuotes() throws {
        let html = "<h2>Contents</h2><ul><li>One</li><li>Two</li></ul><ol><li>First</li></ol><blockquote>Said</blockquote>"
        let markup = try #require(DescriptionMarkup.markup(fromHTML: html))
        #expect(markup == "## Contents\n\n- One\n- Two\n\n1. First\n\n> Said")
        #expect(DescriptionMarkup.html(fromMarkup: markup) == html)
    }

    @Test func markupCharactersInTextAreEscaped() throws {
        let html = "<p>5 * 3 = 15 [sic] &lt;tag&gt;</p>"
        let markup = try #require(DescriptionMarkup.markup(fromHTML: html))
        #expect(markup == "5 \\* 3 = 15 \\[sic\\] <tag>")
        #expect(DescriptionMarkup.html(fromMarkup: markup) == html)
    }

    @Test func anythingElseIsEditedAsHTML() {
        #expect(DescriptionMarkup.markup(fromHTML: "<p><strong>Bold</strong></p>") == nil, "<strong> would become <b>")
        #expect(DescriptionMarkup.markup(fromHTML: "<p class=\"x\">a</p>") == nil)
        #expect(DescriptionMarkup.markup(fromHTML: "<div>a</div>") == nil)
        #expect(DescriptionMarkup.markup(fromHTML: "Plain text without tags") == nil)
        #expect(DescriptionMarkup.markup(fromHTML: "<ul><li><p>nested</p></li></ul>") == nil)
        #expect(DescriptionMarkup.markup(fromHTML: nil) == "")
        #expect(DescriptionMarkup.html(fromMarkup: "  \n\n ") == nil)
    }
}

@Suite("cover processing")
struct CoverImageProcessorTests {
    func image(width: Int, height: Int) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    func size(of data: Data) throws -> CGSize {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return CGSize(width: properties[kCGImagePropertyPixelWidth] as? Int ?? 0, height: properties[kCGImagePropertyPixelHeight] as? Int ?? 0)
    }

    @Test func cropRectangles() {
        let wide = CGSize(width: 3000, height: 2000)
        #expect(CoverImageProcessor.cropRect(imageSize: wide, framing: .init()) == CGRect(x: 833, y: 0, width: 1334, height: 2000))
        #expect(CoverImageProcessor.cropRect(imageSize: wide, framing: .init(offset: CGPoint(x: -1, y: 0))).minX == 0)
        #expect(CoverImageProcessor.cropRect(imageSize: wide, framing: .init(offset: CGPoint(x: 1, y: 0))).maxX == 3000)
        let tall = CGSize(width: 1000, height: 2000)
        #expect(CoverImageProcessor.cropRect(imageSize: tall, framing: .init()) == CGRect(x: 0, y: 250, width: 1000, height: 1500))
        let zoomed = CoverImageProcessor.cropRect(imageSize: tall, framing: .init(zoom: 2))
        #expect(zoomed.width == 500 && zoomed.height == 750)
        #expect(zoomed.midX == 500 && zoomed.midY == 1000)
    }

    @Test func cropsDownscalesAndEncodesJPEG() throws {
        let source = try image(width: 4000, height: 3000)
        let crop = CoverImageProcessor.cropRect(imageSize: CGSize(width: 4000, height: 3000), framing: .init())
        let data = try CoverImageProcessor.encode(source, crop: crop)
        #expect(CoverImageProcessor.isJPEG(data))
        let result = try size(of: data)
        #expect(result.height == 1600)
        #expect(abs(result.width / result.height - CoverImageProcessor.aspect) < 0.01)
    }

    @Test func keepsASmallJPEGUnchanged() throws {
        let source = try image(width: 400, height: 600)
        let jpeg = try CoverImageProcessor.jpeg(source, quality: 0.9)
        #expect(try CoverImageProcessor.encode(source, crop: nil, original: jpeg) == jpeg)
        let png = try #require(UIImage(cgImage: source).pngData())
        let converted = try CoverImageProcessor.encode(source, crop: nil, original: png)
        #expect(CoverImageProcessor.isJPEG(converted))
        #expect(try size(of: converted) == CGSize(width: 400, height: 600))
    }

    @Test func testImageIsACover() throws {
        let image = try #require(CoverImageProcessor.testImage())
        #expect(CoverEditorModel.hasCoverAspect(image))
    }
}

@Suite("metadata editor")
@MainActor
struct MetadataEditorTests {
    nonisolated static func snapshot(_ metadata: BookMetadata) -> BookSnapshot {
        let listing = RemoteBook(id: 7, uuid: "u7", title: metadata.title, titleSort: metadata.titleSort, authors: metadata.authors,
                                 authorSort: metadata.authorSort, series: metadata.series, seriesIndex: metadata.seriesIndex,
                                 tags: metadata.tags, publishers: metadata.publisher.map { [$0] } ?? [], languages: metadata.languages,
                                 comments: metadata.comments, hasCover: true, isbn: nil, dateAdded: Date(), path: "",
                                 isArchived: false, isRead: false, fileCount: 1, customColumns: [])
        let details = RemoteBookDetails(id: 7, uuid: "u7", pubdate: metadata.pubdate?.date, rating: metadata.rating, lastModified: Date(),
                                        formats: [], languageCodes: [], tags: metadata.tags, authors: metadata.authors)
        let form = BookEditForm(bookID: 7, fields: [FormField("pubdate", metadata.pubdate?.formValue ?? "")],
                                identifiers: metadata.identifiers, customColumns: [])
        return BookSnapshot(listing: listing, details: details, form: form)
    }

    nonisolated static let original = BookMetadata(
        title: "Emma", titleSort: "Emma", authors: ["Jane Austen"], authorSort: "Austen, Jane", series: "Austen", seriesIndex: 2,
        tags: ["Classics"], publisher: "John Murray", languages: ["English"], comments: "<p>Handsome, <b>clever</b>, and rich.</p>",
        rating: 7, pubdate: PublicationDate(year: 1815, month: 12, day: 23), identifiers: [BookIdentifier(type: "isbn", value: "1")]
    )

    final class Recorder: @unchecked Sendable {
        let lock = NSLock()
        var saved: [(BookMetadata, BookMetadata)] = []
        var report = SaveReport()
    }

    func model(_ recorder: Recorder, report: @escaping @Sendable (BookMetadata, BookMetadata) -> SaveReport) -> MetadataEditorViewModel {
        let service = MetadataEditorService(
            load: { _, _ in Self.snapshot(Self.original) },
            save: { _, base, edited, _, progress, _ in
                recorder.lock.withLock { recorder.saved.append((base, edited)) }
                for field in EditableField.changes(from: base, to: edited) { progress(field, .saving) }
                return report(base, edited)
            }
        )
        let vocabulary = EditorVocabulary(tags: [FacetValue(valueID: 1, name: "Classics", bookCount: 4), FacetValue(valueID: 2, name: "Love Stories", bookCount: 2)])
        return MetadataEditorViewModel(bookID: 7, titleHint: "Emma", service: service, vocabulary: vocabulary)
    }

    @Test func loadingShowsTheDescriptionAsMarkupAndNothingIsDirty() async {
        let model = model(Recorder()) { _, _ in SaveReport() }
        await model.load()
        #expect(model.loadState == .loaded)
        #expect(model.descriptionMode == .markup)
        #expect(model.descriptionText == "Handsome, **clever**, and rich.")
        #expect(model.seriesIndexText == "2")
        #expect(!model.hasChanges)
        #expect(!model.canSave)
    }

    @Test func diffingAndSaveOrder() async {
        let model = model(Recorder()) { _, _ in SaveReport() }
        await model.load()
        model.draft.tags.reverse()
        #expect(!model.hasChanges, "tag order is not a change")
        model.addTag("love stories")
        #expect(model.draft.tags.contains("Love Stories"), "canonicalised to the existing spelling")
        model.draft.title = "Emma "
        #expect(!model.changes.contains(.title), "surrounding spaces are not a change")
        model.draft.rating = 8
        model.seriesIndexText = "2.5"
        model.descriptionText = "Handsome, **clever**, and very rich."
        model.draft.pubdate = nil
        #expect(model.changes == [.seriesIndex, .tags, .rating, .comments, .pubdate])
        #expect(model.effectiveDraft.comments == "<p>Handsome, <b>clever</b>, and very rich.</p>")
        #expect(model.effectiveDraft.seriesIndex == 2.5)
    }

    @Test func validationBlocksSaving() async {
        let model = model(Recorder()) { _, _ in SaveReport() }
        await model.load()
        model.seriesIndexText = "two"
        #expect(model.validationErrors[.seriesIndex] != nil)
        #expect(!model.canSave)
        model.seriesIndexText = "3"
        model.draft.tags.append("Holmes, Sherlock")
        #expect(model.validationErrors[.tags] != nil)
        model.draft.tags.removeLast()
        model.draft.title = "  "
        #expect(model.validationErrors[.title] != nil)
    }

    @Test func partialFailureKeepsFailedFieldsDirty() async {
        let recorder = Recorder()
        let model = model(recorder) { base, edited in
            var observed = base
            observed.rating = edited.rating // saved
            var report = SaveReport()
            report.fields = [.rating: .saved, .publisher: .failed("Your account is not allowed to make this change.")]
            report.final = Self.snapshot(observed)
            return report
        }
        await model.load()
        model.draft.rating = 10
        model.draft.publisher = "Penguin"
        let closed = await model.save()
        #expect(!closed)
        #expect(model.state(of: .rating) == .saved)
        #expect(model.state(of: .publisher) == .failed("Your account is not allowed to make this change."))
        #expect(model.base?.rating == 10)
        #expect(model.draft.publisher == "Penguin", "still edited")
        #expect(model.changes == [.publisher], "only the failed field is dirty")
        #expect(model.saveSummary?.contains("Not saved: Publisher") == true)
        #expect(recorder.saved.count == 1)
    }

    @Test func aCompleteSaveCloses() async {
        let model = model(Recorder()) { _, edited in
            var report = SaveReport()
            report.fields = [.title: .saved]
            report.final = Self.snapshot(edited)
            return report
        }
        await model.load()
        model.draft.title = "Emma (Annotated)"
        #expect(await model.save())
        #expect(!model.hasChanges)
    }

    @Test func aForbiddenLoadExplainsWhy() async {
        let service = MetadataEditorService(load: { _, _ in throw CWAError.forbidden }, save: { _, _, _, _, _, _ in SaveReport() })
        let model = MetadataEditorViewModel(bookID: 7, titleHint: "Emma", service: service, vocabulary: EditorVocabulary())
        await model.load()
        #expect(model.loadState == .failed("Your account is not allowed to edit books on this server."))
    }

    @Test func unrepresentableDescriptionsAreEditedAsHTMLAndKeptWhenUntouched() async {
        let service = MetadataEditorService(
            load: { _, _ in
                var metadata = Self.original
                metadata.comments = "<div><p>Kept <strong>exactly</strong></p></div>"
                return Self.snapshot(metadata)
            },
            save: { _, _, _, _, _, _ in SaveReport() }
        )
        let model = MetadataEditorViewModel(bookID: 7, titleHint: "Emma", service: service, vocabulary: EditorVocabulary())
        await model.load()
        #expect(model.descriptionMode == .html)
        #expect(model.descriptionText == "<div><p>Kept <strong>exactly</strong></p></div>")
        #expect(!model.hasChanges)
        model.descriptionText = "<div><p>Kept <u>exactly</u></p></div>"
        #expect(model.validationErrors[.comments] != nil, "the server would escape <u>")
    }
}

@Suite("library actions")
@MainActor
struct LibraryActionsTests {
    final class Calls: @unchecked Sendable {
        let lock = NSLock()
        var flags: [(BookFlag, Bool, Int)] = []
        var shelves: [String] = []
        var ensureFavoritesCount = 0
        var failNext: (any Error)?

        func take() -> (any Error)? {
            lock.withLock { defer { failNext = nil }; return failNext }
        }
    }

    func setUp(withFavoritesShelf: Bool = true) throws -> (LibraryStore, LibraryActions, Calls) {
        let store = try Library.store()
        if withFavoritesShelf {
            try store.replaceShelves([ShelfInput(serverID: 9, kind: .regular, name: "Favourites", isPublic: false, bookIDs: [1])])
        }
        let calls = Calls()
        let performer = LibraryActionPerformer(
            setFlag: { flag, value, bookID, _ in
                if let error = calls.take() { throw error }
                calls.lock.withLock { calls.flags.append((flag, value, bookID)) }
                return .changed
            },
            addToShelf: { bookID, shelf in
                if let error = calls.take() { throw error }
                calls.lock.withLock { calls.shelves.append("add \(bookID) \(shelf.serverID)") }
            },
            removeFromShelf: { bookID, shelf in
                if let error = calls.take() { throw error }
                calls.lock.withLock { calls.shelves.append("remove \(bookID) \(shelf.serverID)") }
            },
            ensureFavoritesShelf: {
                if let error = calls.take() { throw error }
                calls.lock.withLock { calls.ensureFavoritesCount += 1 }
                if let existing = try store.favoritesShelf() { return existing }
                try store.replaceShelves([ShelfInput(serverID: 42, kind: .regular, name: FavoritesShelf.defaultName, isPublic: false, bookIDs: [])])
                return try store.favoritesShelf()!
            }
        )
        return (store, LibraryActions(store: store, performer: performer, toastDuration: .seconds(60)), calls)
    }

    @Test func optimisticReadWithUndo() async throws {
        let (store, actions, calls) = try setUp()
        let task = actions.setRead(true, bookID: 1, title: "Emma")
        #expect(try store.bookState(id: 1)?.isRead == true, "shown at once")
        await task?.value
        #expect(actions.toast?.message == "Marked “Emma” as read.")
        #expect(actions.toast?.canUndo == true)
        actions.performUndo()
        await waitUntil { calls.lock.withLock { calls.flags.count } == 2 }
        #expect(calls.flags.map(\.1) == [true, false])
        #expect(try store.bookState(id: 1)?.isRead == false)
    }

    @Test func aRefusedChangeIsRolledBackWithAMessage() async throws {
        let (store, actions, calls) = try setUp()
        calls.failNext = CWAError.forbidden
        await actions.setArchived(true, bookID: 2, title: "Pride and Prejudice")?.value
        #expect(try store.bookState(id: 2)?.isArchived == false, "rolled back")
        #expect(actions.toast?.isError == true)
        #expect(actions.toast?.message.hasPrefix("Couldn’t archive “Pride and Prejudice”.") == true)
        #expect(actions.toast?.canUndo == false)
    }

    @Test func archivedBooksLeaveTheDefaultListLive() async throws {
        let (store, actions, _) = try setUp()
        let before = try store.bookCount(matching: BookQuery())
        await actions.setArchived(true, bookID: 3, title: "A Study in Scarlet")?.value
        #expect(try store.bookCount(matching: BookQuery()) == before - 1)
    }

    @Test func shelfMembershipIsOptimisticAndRolledBack() async throws {
        let (store, actions, calls) = try setUp()
        let shelf = try #require(try store.shelves().first)
        let add = actions.add(bookID: 2, title: "Pride and Prejudice", to: shelf)
        #expect(try store.shelfBookIDs(shelf: 9) == [1, 2])
        await add?.value
        #expect(calls.shelves == ["add 2 9"])
        calls.failNext = CWAError.forbidden
        await actions.remove(bookID: 1, title: "Emma", from: shelf)?.value
        #expect(try store.shelfBookIDs(shelf: 9).contains(1), "rolled back")
        #expect(actions.toast?.message.contains("not allowed to change this shelf") == true)
    }

    @Test func aSecondTapWhileInFlightIsIgnored() async throws {
        let (_, actions, calls) = try setUp()
        let first = actions.setRead(true, bookID: 1, title: "Emma")
        let second = actions.setRead(true, bookID: 1, title: "Emma")
        #expect(second == nil)
        await first?.value
        #expect(calls.flags.count == 1)
    }

    @Test func optimisticFavoriteWithUndo() async throws {
        let (store, actions, calls) = try setUp()
        #expect(actions.isFavorite(1) == true)
        #expect(actions.isFavorite(2) == false)

        let add = actions.setFavorite(true, bookID: 2, title: "Pride and Prejudice")
        #expect(actions.isFavorite(2) == true, "shown at once")
        #expect(try store.shelfBookIDs(shelf: 9) == [1, 2])
        await add?.value
        #expect(calls.shelves == ["add 2 9"])
        #expect(actions.toast?.message == "Added “Pride and Prejudice” to Favorites.")
        #expect(actions.toast?.canUndo == true)

        actions.performUndo()
        await waitUntil { calls.lock.withLock { calls.shelves.count } == 2 }
        #expect(calls.shelves == ["add 2 9", "remove 2 9"])
        #expect(actions.isFavorite(2) == false)
        #expect(try store.shelfBookIDs(shelf: 9) == [1])
    }

    @Test func firstFavoriteCreatesShelfAndRollsBackOnFailure() async throws {
        let (store, actions, calls) = try setUp(withFavoritesShelf: false)
        #expect(actions.isFavorite(2) == false)

        calls.failNext = CWAError.forbidden
        await actions.setFavorite(true, bookID: 2, title: "Pride and Prejudice")?.value
        #expect(actions.isFavorite(2) == false, "rolled back when shelf creation failed")
        #expect(actions.toast?.isError == true)

        await actions.setFavorite(true, bookID: 2, title: "Pride and Prejudice")?.value
        #expect(calls.ensureFavoritesCount == 1)
        #expect(calls.shelves == ["add 2 42"])
        #expect(actions.isFavorite(2) == true)
        #expect(try store.shelfBookIDs(shelf: 42) == [2])
    }
}
