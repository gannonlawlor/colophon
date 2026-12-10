import CWAClient
import Foundation
import LibraryStore

/// The check run before editing is turned on for a server version Colophon has not been tested
/// with: it proves the verified write path (CSRF-protected single-field write, re-read, verify)
/// works on this server, and leaves the library as it found it.
///
/// What it does, on one book:
/// 1. Reads the book (listing, details, edit form) and checks the edit form has every field the
///    full-form protector needs. Read-only: if the form is not understood, nothing is written.
/// 2. Changes the book's series number by one through `/ajax/editbooks/series_index`.
/// 3. Reads the book back: the number must be the new one, and nothing else may have changed.
/// 4. Sets the number back to exactly what the form showed, and reads the book again: every
///    field must be as in step 1.
///
/// Why the series number: it is a plain number on the book itself (no shared author, tag or
/// rating rows are created or removed), the route stores exactly what it is sent, it does not
/// rename the book's folder (as a title or author change does), and for a book without a series
/// it is not shown anywhere. The book is preferably one without a series.
///
/// What it deliberately does not write, because it cannot be put back exactly:
/// - the full edit form (a no-op post rewrites every field; on 4.0.8 it drops the time-zone
///   suffix of the stored publication date, and a server that mangled identifiers or the
///   publication date could not be repaired). Full-form saves stay guarded by
///   `FullFormProtector`, which refuses forms it does not understand and verifies every save;
/// - read or archived state (the first change creates a per-account read record that a second
///   change does not remove);
/// - shelves, covers, descriptions, uploads.
///
/// Unavoidable: like any edit, the server sets the book's modification time, and CWA's metadata
/// enforcer may rewrite the metadata inside the book's file (same values).
public struct WriteSelfCheck: Sendable {
    /// What will be done, shown to the user before it runs.
    public struct Plan: Sendable, Equatable {
        public var bookID: Int
        public var title: String
        public var hasSeries: Bool

        public init(bookID: Int, title: String, hasSeries: Bool) {
            self.bookID = bookID
            self.title = title
            self.hasSeries = hasSeries
        }

        /// The plain-language explanation shown before the check runs.
        public var explanation: String {
            let visibility = hasSeries
                ? "The number is visible for about a second."
                : "The book has no series, so the number is not shown anywhere."
            return """
            Colophon will make one small change to “\(title)” and undo it: it raises the book’s series number by one, \
            reads the book back to see that exactly that changed, then sets the number back to what it was and checks \
            that the book is exactly as before. \(visibility) Nothing else is written. As after any edit, the server \
            records a new modification time for the book and may rewrite the details stored inside its file.
            """
        }
    }

    public enum Outcome: Sendable, Equatable {
        /// The write arrived, was verified, and the book is back as it was.
        case passed
        /// The check failed; the book is as it was (nothing was changed, or the change was undone).
        case failed(String)
        /// The check failed and the book could not be verified as restored; the message says what
        /// the series number was, so it can be put back by hand.
        case notRestored(String)

        public var passed: Bool { self == .passed }
    }

    let remote: any EditingRemote

    public init(remote: any EditingRemote) {
        self.remote = remote
    }

    /// The book to check with: the oldest book without a series that is not archived, else the
    /// oldest book. `nil` for an empty library.
    public static func chooseBook(in store: LibraryStore) -> Plan? {
        var query = BookQuery()
        query.ascending = true
        guard let ids = try? store.bookIDs(matching: query), !ids.isEmpty,
              let items = try? store.books(ids: Array(ids.prefix(500)))
        else { return nil }
        let pick = items.first { $0.seriesName == nil } ?? items[0]
        return Plan(bookID: pick.id, title: pick.title, hasSeries: pick.seriesName != nil)
    }

    public func run(_ plan: Plan) async -> Outcome {
        let hints = [plan.title]
        // 1. Read, and make sure the form is understood before anything is written.
        let before: BookSnapshot
        do {
            before = try await remote.snapshot(bookID: plan.bookID, titleHints: hints, includeForm: true)
        } catch {
            return .failed("Colophon could not read “\(plan.title)”: \(BookEditor.message(for: error))")
        }
        guard let form = before.form else { return .failed("The server did not show the book’s edit form.") }
        if let missing = FullFormProtector.requiredFields.first(where: { form.value(of: $0) == nil }) {
            return .failed("The server’s edit form has no “\(missing)” field, so Colophon does not understand it. Nothing was changed.")
        }
        guard let originalText = form.value(of: "series_index"),
              let original = Double(originalText.trimmingCharacters(in: .whitespaces)), original.isFinite, original >= 0
        else {
            return .failed("The server’s edit form shows the series number as “\(form.value(of: "series_index") ?? "")”, which Colophon does not understand. Nothing was changed.")
        }
        let temporary = original + 1
        let restoreMessage = "The series number of “\(plan.title)” may still be \(SeriesIndexValue.text(temporary)); it was \(originalText)."

        // 2. The change.
        var note = ""
        do {
            _ = try await remote.editField(.seriesIndex, bookID: plan.bookID, value: SeriesIndexValue.text(temporary), recomputeSort: true)
        } catch {
            note = " (the server answered: \(BookEditor.message(for: error)))"
        }

        // 3. Verify it arrived, and nothing else changed.
        let changed: BookSnapshot
        do {
            changed = try await remote.snapshot(bookID: plan.bookID, titleHints: hints, includeForm: true)
        } catch {
            return await restore(plan, originalText: originalText, before: before,
                                 failure: "Colophon could not read the book back after the change: \(BookEditor.message(for: error)).",
                                 restoreMessage: restoreMessage)
        }
        let arrived = Self.index(in: changed).map { abs($0 - temporary) < 0.000_1 } ?? false
        let collateral = Self.differences(before, changed, ignoringSeriesIndex: true)
        guard arrived, collateral.isEmpty else {
            let failure = !arrived
                ? "The server did not keep the change\(note)."
                : "The change also changed \(collateral.joined(separator: ", "))."
            if Self.index(in: changed).map({ abs($0 - original) < 0.000_1 }) == true, collateral.isEmpty {
                return .failed(failure + " Nothing was changed.")
            }
            return await restore(plan, originalText: originalText, before: before, failure: failure, restoreMessage: restoreMessage)
        }

        // 4. Put it back and verify the book is exactly as before.
        return await restore(plan, originalText: originalText, before: before, failure: nil, restoreMessage: restoreMessage)
    }

    /// Sets the series number back to the text the form showed, and checks the book is as before.
    private func restore(_ plan: Plan, originalText: String, before: BookSnapshot, failure: String?, restoreMessage: String) async -> Outcome {
        var note = ""
        do {
            _ = try await remote.editField(.seriesIndex, bookID: plan.bookID, value: originalText, recomputeSort: true)
        } catch {
            note = " (the server answered: \(BookEditor.message(for: error)))"
        }
        guard let after = try? await remote.snapshot(bookID: plan.bookID, titleHints: [plan.title], includeForm: true) else {
            return .notRestored("\(failure.map { $0 + " " } ?? "")Colophon could not read the book after undoing the change. \(restoreMessage)")
        }
        let remaining = Self.differences(before, after, ignoringSeriesIndex: false)
        guard remaining.isEmpty else {
            return .notRestored("\(failure.map { $0 + " " } ?? "")Undoing the change did not bring back \(remaining.joined(separator: ", "))\(note). \(restoreMessage)")
        }
        if let failure { return .failed(failure + " The change was undone.") }
        return .passed
    }

    static func index(in snapshot: BookSnapshot) -> Double? {
        snapshot.form?.value(of: "series_index").flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    }

    /// The fields that differ between two reads: every metadata field (identifiers and custom
    /// columns included), the series number from the form, and the read and archived states.
    static func differences(_ a: BookSnapshot, _ b: BookSnapshot, ignoringSeriesIndex: Bool) -> [String] {
        var out = MetadataComparison.differences(expected: a.metadata, observed: b.metadata)
            .filter { !ignoringSeriesIndex || $0.field != .seriesIndex }
            .map(\.field.description)
        if !ignoringSeriesIndex {
            let x = index(in: a), y = index(in: b)
            if x == nil || y == nil || abs((x ?? 0) - (y ?? 0)) >= 0.000_1 { out.append("the series number") }
        }
        if a.listing.isRead != b.listing.isRead { out.append("the read state") }
        if a.listing.isArchived != b.listing.isArchived { out.append("the archived state") }
        if a.listing.hasCover != b.listing.hasCover { out.append("the cover") }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }
}
