import CWAClient
import Foundation
import LibrarySync
import Observation
import UIKit

/// What "Apply and Review" hands to the metadata editor.
struct ReviewedProposal: Sendable {
    var comparison: ProposalComparison
    /// The cover to upload after the editor saves, when chosen.
    var coverURL: String?
    var providerName: String
}

/// One chosen provider result against the book as the server holds it now: loads the book
/// fresh, builds the field-by-field comparison, loads both covers for a side-by-side look, and
/// applies the choices through the save pipeline ("Apply and Save") or hands them to the editor
/// ("Apply and Review").
@MainActor
@Observable
final class ProposalComparisonModel {
    enum LoadState: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    enum ApplyState: Equatable {
        case idle
        case saving
        /// Finished; `allSaved` is false when anything failed or was refused.
        case finished(allSaved: Bool, summary: String)
    }

    struct CoverPreview: Equatable {
        var image: UIImage?
        var pixelSize: CGSize?
        var message: String?
        var isLoading = true
        /// Provider previews are off and this image is not cached: the view offers "Load Preview".
        var awaitsPermission = false
    }

    let subject: MetadataSearchSubject
    let proposal: MetadataProposal
    private(set) var loadState: LoadState = .loading
    var comparison: ProposalComparison?
    private(set) var snapshot: BookSnapshot?
    private(set) var currentCover = CoverPreview()
    private(set) var proposedCover = CoverPreview()
    private(set) var applyState: ApplyState = .idle
    private(set) var fieldStates: [ProposalField: FieldSaveState] = [:]
    /// Fields the server changed that were not chosen (reported, never hidden).
    private(set) var unexpectedChanges: [MetadataDiscrepancy] = []

    private let service: MetadataFetchService
    private let images: ProviderImageGate
    private let vocabulary: LibraryVocabulary
    @ObservationIgnored private var renderedDescriptions: [String: AttributedString] = [:]

    /// A description (HTML) for display, rendered with the same safe renderer as book detail and
    /// cached. Display only: the value that is compared and saved stays the HTML string.
    func renderedDescription(_ html: String) -> AttributedString {
        if let cached = renderedDescriptions[html] { return cached }
        let rendered = DescriptionRenderer.render(html)
        renderedDescriptions[html] = rendered
        return rendered
    }
    private let canEdit: Bool

    init(subject: MetadataSearchSubject, proposal: MetadataProposal, service: MetadataFetchService,
         images: ProviderImageGate, vocabulary: LibraryVocabulary, canEdit: Bool) {
        self.subject = subject
        self.proposal = proposal
        self.service = service
        self.images = images
        self.vocabulary = vocabulary
        self.canEdit = canEdit
    }

    // MARK: - Loading

    func load() async {
        loadState = .loading
        do {
            let snapshot = try await service.loadBook(subject.bookID, [subject.title])
            self.snapshot = snapshot
            comparison = ProposalComparison(current: snapshot.metadata, identifiersKnown: snapshot.identifiersKnown,
                                            hasCover: snapshot.listing.hasCover, proposal: proposal,
                                            vocabulary: vocabulary, canEdit: canEdit)
            loadState = .loaded
            await loadCovers(hasCover: snapshot.listing.hasCover)
        } catch is CancellationError {
        } catch {
            loadState = .failed("The book could not be loaded from the server. \(AppModel.message(for: error))")
        }
    }

    private func loadCovers(hasCover: Bool) async {
        guard comparison?.row(.cover) != nil else { return }
        let service = self.service
        let bookID = subject.bookID
        let none = CoverPreview(message: "No cover", isLoading: false)
        async let current: CoverPreview = hasCover ? Self.preview { try await service.currentCover(bookID) } : none
        currentCover = await current
        await loadProposedCover()
    }

    /// The proposed cover through the provider-image gate: from the cache, or from the
    /// provider's host only when previews are on or the user asked for it.
    private func loadProposedCover() async {
        guard let url = ProviderImageFetcher.address(proposal.coverURL) else {
            proposedCover = CoverPreview(message: "No cover", isLoading: false)
            return
        }
        proposedCover = CoverPreview()
        do {
            let image = try await images.image(for: url)
            let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
            proposedCover = CoverPreview(image: image, pixelSize: size, isLoading: false)
        } catch ProviderImageFetcher.Refusal.notAllowed {
            proposedCover = CoverPreview(message: "Preview not loaded", isLoading: false, awaitsPermission: true)
        } catch {
            proposedCover = CoverPreview(message: "Could not load the image", isLoading: false)
        }
    }

    /// "Load Preview": the user asked for this one image from the provider's host.
    func loadProposedPreview() async {
        guard let url = ProviderImageFetcher.address(proposal.coverURL) else { return }
        images.approve(url)
        await loadProposedCover()
    }

    nonisolated private static func preview(_ load: @Sendable () async throws -> Data) async -> CoverPreview {
        do {
            let data = try await load()
            guard let image = UIImage(data: data) else { return CoverPreview(message: "Not an image", isLoading: false) }
            let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
            return CoverPreview(image: image, pixelSize: size, isLoading: false)
        } catch {
            return CoverPreview(message: "Could not load the image", isLoading: false)
        }
    }

    // MARK: - Choosing

    func set(_ field: ProposalField, on: Bool) { comparison?.set(field, on: on) }
    func set(_ field: ProposalField, item: String, on: Bool) { comparison?.set(field, item: item, on: on) }

    var selectionCount: Int {
        guard let comparison else { return 0 }
        return comparison.selectedFields.reduce(0) { count, field in
            guard field.isItemized else { return count + 1 }
            return count + (comparison.row(field)?.items.filter { $0.isOn && $0.unavailable == nil && $0.change != .same }.count ?? 0)
        }
    }

    var canApply: Bool { loadState == .loaded && (comparison?.hasSelection ?? false) && applyState != .saving }

    var reviewed: ReviewedProposal? {
        guard let comparison, comparison.hasSelection else { return nil }
        return ReviewedProposal(comparison: comparison, coverURL: comparison.coverURL, providerName: proposal.record.providerName)
    }

    // MARK: - Apply and Save

    /// Saves the chosen fields through the pipeline (fresh base, per-field verification), then
    /// the cover through the cover-from-URL path. Never retried.
    func applyAndSave() async {
        guard canApply, let comparison, let snapshot else { return }
        applyState = .saving
        unexpectedChanges = []
        let chosen = comparison.selectedFields
        fieldStates = Dictionary(uniqueKeysWithValues: chosen.map { ($0, FieldSaveState.pending) })
        let base = snapshot.metadata
        let edited = comparison.edited
        var allSaved = true
        var savedCount = 0
        var failedNames: [String] = []

        if chosen.contains(where: { $0 != .cover }) {
            let report = await service.save(subject.bookID, base, edited) { [weak self] field, state in
                Task { @MainActor in self?.record(field, state) }
            }
            for field in chosen where field != .cover {
                let states = field.editableFields.compactMap { report.fields[$0] }
                let state: FieldSaveState = states.first(where: \.isFailure) ?? (states.isEmpty ? .saved : .saved)
                fieldStates[field] = state
                if state.isFailure { allSaved = false; failedNames.append(field.title) } else { savedCount += 1 }
            }
            unexpectedChanges = report.unexpectedChanges
            if let final = report.final { self.snapshot = final }
        }
        if let url = comparison.coverURL {
            fieldStates[.cover] = .saving
            do {
                try await service.replaceCover(subject.bookID, [edited.title, subject.title], url)
                fieldStates[.cover] = .saved
                savedCount += 1
            } catch {
                fieldStates[.cover] = .failed(BookEditor.message(for: error))
                allSaved = false
                failedNames.append("Cover")
            }
        }
        let summary: String
        if allSaved {
            summary = savedCount == 1 ? "Saved 1 change." : "Saved \(savedCount) changes."
        } else {
            summary = "Saved \(savedCount) of \(savedCount + failedNames.count). Not saved: \(failedNames.joined(separator: ", "))."
        }
        applyState = .finished(allSaved: allSaved && unexpectedChanges.isEmpty, summary: summary)
    }

    private func record(_ field: EditableField, _ state: FieldSaveState) {
        guard applyState == .saving,
              let target = ProposalField.allCases.first(where: { $0.editableFields.contains(field) }) else { return }
        if case .failed = fieldStates[target] { return }
        fieldStates[target] = state
    }
}
