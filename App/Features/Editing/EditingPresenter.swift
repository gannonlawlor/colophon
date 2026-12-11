import LibraryStore
import LibrarySync
import SwiftUI

/// Opens the metadata editor, "Fetch Metadata" and the cover editor for one book, and chains
/// "Apply and Review" from the fetch sheet into the editor. Shared by book detail and the
/// needs-attention fix flow; attach `.editingSheets(presenter)` to the presenting view.
@MainActor
@Observable
final class EditingPresenter {
    var editor: MetadataEditorViewModel?
    var fetch: MetadataSearchModel?
    var coverEditor: CoverEditorModel?
    var autoTag: AutoTagBookModel?
    /// "Apply and Review" choices waiting for the fetch sheet to close before the editor opens.
    var reviewAfterFetch: ReviewedProposal?
    fileprivate var fetchSetup: MetadataFetchSetup?
    fileprivate var pendingBook: (id: Int, title: String)?

    struct Book {
        var id: Int
        var title: String
        var authors: [String]
        var isbn: String?
    }

    static func fetchSetup(_ app: AppModel) -> MetadataFetchSetup? {
        guard app.mayEditBooks else { return nil }
        return app.metadataFetch.map {
            MetadataFetchSetup(service: $0, vocabulary: .load(from: app.store), canEdit: app.mayEditBooks, providers: app.metadataProviders)
        }
    }

    func openEditor(_ book: Book, app: AppModel, review: ReviewedProposal? = nil) {
        guard let pipeline = app.editor else { return }
        let model = MetadataEditorViewModel(bookID: book.id, titleHint: book.title,
                                            service: .live(editor: pipeline), vocabulary: .load(from: app.store))
        model.fetch = Self.fetchSetup(app)
        model.reviewOnLoad = review
        editor = model
    }

    func openFetch(_ book: Book, app: AppModel) {
        guard let setup = Self.fetchSetup(app) else { return }
        fetchSetup = setup
        pendingBook = (book.id, book.title)
        let subject = MetadataSearchSubject(bookID: book.id, title: book.title, authors: book.authors, isbn: book.isbn)
        fetch = MetadataSearchModel(subject: subject, service: setup.service, vocabulary: setup.vocabulary, preferences: setup.providers)
    }

    func openCoverEditor(_ book: Book, app: AppModel) {
        guard let pipeline = app.editor else { return }
        let bookID = book.id
        let hints = [book.title]
        coverEditor = CoverEditorModel(bookID: bookID, title: book.title, images: app.providerImages) { source in
            try await pipeline.replaceCover(bookID: bookID, titleHints: hints, source: source)
        }
    }

    func openAutoTag(_ detail: BookDetail, app: AppModel) {
        guard app.mayEditBooks, let service = app.autoTag else { return }
        let (top, all) = AutoTagNormalizer.loadLibraryTags(from: app.store)
        autoTag = AutoTagBookModel(
            input: AutoTagBookInput(detail: detail),
            service: service,
            topLibraryTags: top,
            allLibraryTags: all
        )
    }

    fileprivate func fetchClosed(app: AppModel) {
        guard let reviewed = reviewAfterFetch, let book = pendingBook else { return }
        reviewAfterFetch = nil
        openEditor(Book(id: book.id, title: book.title, authors: []), app: app, review: reviewed)
    }
}

private struct EditingSheets: ViewModifier {
    @Bindable var presenter: EditingPresenter
    let currentCover: BookListItem?
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content
            .sheet(item: $presenter.editor) { model in
                MetadataEditorView(model: model)
                    .presentationSizing(.page)
            }
            .sheet(item: $presenter.coverEditor) { model in
                if let currentCover {
                    CoverEditorView(model: model, current: currentCover)
                        .presentationSizing(.form)
                }
            }
            .sheet(item: $presenter.fetch, onDismiss: { presenter.fetchClosed(app: app) }) { search in
                if let setup = presenter.fetchSetup {
                    MetadataFetchView(model: search, context: .detail(onReview: { presenter.reviewAfterFetch = $0 }),
                                      service: setup.service, vocabulary: setup.vocabulary, canEdit: setup.canEdit)
                        .presentationSizing(.page)
                }
            }
            .sheet(item: $presenter.autoTag) { model in
                AutoTagBookSheet(model: model)
                    .presentationSizing(.form)
            }
    }
}

extension View {
    /// The editor, fetch and cover sheets of `presenter`. `currentCover` is the book shown as
    /// "current" in the cover editor.
    func editingSheets(_ presenter: EditingPresenter, currentCover: BookListItem?) -> some View {
        modifier(EditingSheets(presenter: presenter, currentCover: currentCover))
    }
}
