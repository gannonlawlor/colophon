import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import CWAClient

/// Every write route against the live local test server, as the `editor` account. Each test
/// restores exactly what it changed, verified by re-reading; `test-server/snapshot.py` checks
/// the whole library afterwards. Books: The Great Gatsby (half-star rating), Metamorphosis (no
/// description), The Hound of the Baskervilles (a tag containing a comma).
@Suite(
    "CWA write contract (live local test server)",
    .serialized,
    .enabled(if: ContractEnvironment.isAvailable, "set CWA_CONTRACT_* (scripts/test-contract.sh) and start colophon-cwa-test")
)
struct CWAWriteContractTests {
    func client() async throws -> CWAClient {
        try await ContractContext.shared.client()
    }

    func finish() async {
        await ContractContext.shared.saveCookies()
    }

    /// The server's name for a language in the account's locale: the system's name for the code
    /// in that locale, confirmed by `/get_languages_json` (the only names a write accepts).
    static func serverLanguageName(code: String, client: CWAClient) async throws -> String {
        let locale = try await client.accountLocale()
        let candidate = try #require(Locale(identifier: locale).localizedString(forLanguageCode: code))
        let names = try await client.languageNames(matching: candidate)
        return try #require(names.first { $0.lowercased() == candidate.lowercased() },
                            "“\(candidate)” is not a server language name in \(locale): \(names)")
    }

    /// Finds a seeded book by exact title.
    func bookID(_ title: String, client: CWAClient) async throws -> Int {
        let page = try await client.listBooks(offset: 0, limit: 100, search: title)
        return try #require(page.books.first { $0.title == title }, "seed book “\(title)” is missing").id
    }

    func snapshot(_ id: Int, _ client: CWAClient, hints: [String] = []) async throws -> BookSnapshot {
        try await client.snapshot(bookID: id, titleHints: hints, includeForm: true)
    }

    /// Runs `body`, then `restore` whatever happened, then rethrows the body's error.
    func restoring(_ body: () async throws -> Void, restore: () async throws -> Void) async throws {
        var failure: (any Error)?
        do { try await body() } catch { failure = error }
        try await restore()
        if let failure { throw failure }
    }

    /// The edit form without its per-request token.
    func stableFields(_ form: BookEditForm?) -> [FormField] {
        (form?.fields ?? []).filter { $0.name != "csrf_token" }
    }

    // MARK: - Single-field routes

    @Test func everySingleFieldRouteRoundTrips() async throws {
        let client = try await client()
        let id = try await bookID("The Great Gatsby", client: client)
        let original = try await snapshot(id, client)
        let base = original.metadata
        #expect(base.rating == 7, "the seed rates Gatsby 3.5 stars")

        try await restoring {
            func edit(_ field: BookField, _ value: String, recompute: Bool = true) async throws -> BookMetadata {
                do {
                    _ = try await client.editField(field, bookID: id, value: value, recomputeSort: recompute)
                } catch CWAError.server {
                    // CWA answers some saved edits with 500; the re-read decides.
                }
                return try await client.snapshot(bookID: id, titleHints: [base.title, "Contract"], includeForm: false).metadata
            }

            var now = try await edit(.title, "The Great Gatsby Contract", recompute: false)
            #expect(now.title == "The Great Gatsby Contract")
            #expect(now.titleSort == base.titleSort, "checkT=false keeps the sort")
            now = try await edit(.title, base.title, recompute: false)
            #expect(now.title == base.title)

            now = try await edit(.titleSort, "Contract Sort")
            #expect(now.titleSort == "Contract Sort")
            now = try await edit(.titleSort, base.titleSort)
            #expect(now.titleSort == base.titleSort)

            now = try await edit(.authors, "F. Scott Fitzgerald & Contract Coauthor")
            #expect(now.authors == ["F. Scott Fitzgerald", "Contract Coauthor"])
            #expect(now.authorSort == "Fitzgerald, F. Scott & Coauthor, Contract")
            now = try await edit(.authors, base.authors.joined(separator: " & "))
            #expect(now.authors == base.authors)
            now = try await edit(.authorSort, "Contract, Sort")
            #expect(now.authorSort == "Contract, Sort")
            now = try await edit(.authorSort, base.authorSort)
            #expect(now.authorSort == base.authorSort)

            now = try await edit(.series, "Contract Series")
            #expect(now.series == "Contract Series")
            now = try await edit(.seriesIndex, "1.5")
            #expect(now.seriesIndex == 1.5)
            now = try await edit(.series, "")
            #expect(now.series == nil)
            now = try await edit(.seriesIndex, SeriesIndexValue.text(original.listing.seriesIndex ?? 1))

            now = try await edit(.tags, (base.tags + ["Contract Tag"]).joined(separator: ","))
            #expect(Set(now.tags) == Set(base.tags + ["Contract Tag"]))
            now = try await edit(.tags, base.tags.joined(separator: ","))
            #expect(Set(now.tags) == Set(base.tags))

            now = try await edit(.publishers, "Contract, Publisher & Sons")
            #expect(now.publisher == "Contract, Publisher & Sons", "one publisher, commas kept")
            now = try await edit(.publishers, base.publisher ?? "")
            #expect(now.publisher == base.publisher)

            // Language names are written in the account's locale ("Französisch" for German).
            let french = try await Self.serverLanguageName(code: "fr", client: client)
            now = try await edit(.languages, french)
            #expect(now.languages.map { $0.lowercased() } == [french.lowercased()])
            let invalid = await #expect(throws: CWAError.self) {
                _ = try await client.editField(.languages, bookID: id, value: "Klingonese")
            }
            if case .rejected(let message) = invalid {
                #expect(message.hasPrefix("Invalid languages in request") || ContractEnvironment.usesJSONAPI && message.contains("Klingonese"), "\(message)")
            } else {
                Issue.record("expected a rejection, got \(String(describing: invalid))")
            }
            now = try await edit(.languages, base.languages.joined(separator: ", "))
            #expect(now.languages == base.languages)

            now = try await edit(.comments, "<p>Contract <b>bold</b> and <i>italic</i>.</p>")
            #expect(now.comments == "<p>Contract <b>bold</b> and <i>italic</i>.</p>")
            now = try await edit(.comments, base.comments ?? "")
            #expect(now.comments == base.comments)

            _ = try await client.editField(.rating, bookID: id, value: "4.5")
            var details = try #require(try await client.bookDetails(uuid: original.listing.uuid))
            #expect(details.rating == 9)
            _ = try await client.editField(.rating, bookID: id, value: RatingValue.stars(base.rating))
            details = try #require(try await client.bookDetails(uuid: original.listing.uuid))
            #expect(details.rating == 7)
        } restore: {
            try await restoreMetadata(id: id, to: original, client: client)
        }
        let final = try await snapshot(id, client)
        #expect(final.listing == original.listing, "every listing field is back")
        #expect(MetadataComparison.differences(expected: base, observed: final.metadata).isEmpty)
        #expect(stableFields(final.form) == stableFields(original.form))
        await finish()
    }

    /// A first description goes through the full form. The single-field route answers 500 for a
    /// book with no description (IndexError before the commit): the text then sits in the
    /// server's open database session, shown by the edit form and by some listings but not on
    /// disk until a later write commits it. The form commits it and every read agrees.
    @Test func aFirstDescriptionIsSavedThroughTheForm() async throws {
        let client = try await client()
        let id = try await bookID("Through the Looking-Glass", client: client)
        let original = try await snapshot(id, client)
        #expect((original.metadata.comments ?? "").isEmpty, "the seed gives Through the Looking-Glass no description")
        let text = "<p>\"Contract\" description.</p>"
        try await restoring {
            let now = try await post(FullFormChange(comments: text), bookID: id, client: client)
            #expect(now.metadata.comments == text, "the listing")
            #expect(now.form?.value(of: "comments") == text, "the edit form")
            let again = try await snapshot(id, client)
            #expect(again.metadata.comments == text, "and on the next read")
        } restore: {
            // The book has a description now, so the single-field route answers normally.
            _ = try await client.editField(.comments, bookID: id, value: "")
            try await restoreMetadata(id: id, to: original, client: client)
        }
        let final = try await snapshot(id, client)
        #expect((final.metadata.comments ?? "").isEmpty)
        #expect(final.listing == original.listing, "every listing field is back")
        await finish()
    }

    // MARK: - Comma authors (Phase 7)

    /// "Comma Author Anthology" (seeded): Calibre stores "Martin Luther King, Jr." as
    /// "Martin Luther King| Jr."; listbooks and OPDS send that, the form and /ajax/book send commas.
    @Test func commaAuthorsStayOneAuthorThroughEveryRoute() async throws {
        let client = try await client()
        let id = try await bookID("Comma Author Anthology", client: client)
        let original = try await snapshot(id, client)
        let expected = ["Martin Luther King, Jr.", "Mark Twain", "Du Bois, W. E. B."]
        #expect(original.listing.authors == expected, "listbooks, parsed")
        #expect(Set(original.details?.authors ?? []) == Set(expected), "/ajax/book")
        #expect(original.form?.value(of: "authors") == expected.joined(separator: " & "), "the edit form")
        #expect(original.metadata.authors == expected)

        try await restoring {
            let reordered = ["Du Bois, W. E. B.", "Martin Luther King, Jr.", "Mark Twain"]
            _ = try await client.editField(.authors, bookID: id, value: reordered.joined(separator: " & "))
            var now = try await snapshot(id, client)
            #expect(now.listing.authors == reordered)
            #expect(now.listing.authorSort == "Du Bois, W. E. B. & Martin Luther King, Jr. & Twain, Mark")
            #expect(now.form?.value(of: "authors") == reordered.joined(separator: " & "))

            _ = try await client.editField(.authors, bookID: id, value: expected.joined(separator: " & "))
            now = try await snapshot(id, client)
            #expect(now.listing.authors == expected)

            // A no-op full-form save leaves the authors alone (the form round-trips the display form).
            let plan = try FullFormProtector.plan(form: try #require(now.form), current: now.metadata, change: FullFormChange()).get()
            let response = try await client.submitEditForm(plan.submission)
            #expect(response.errors.isEmpty, "\(response.errors)")
            now = try await snapshot(id, client)
            let (repairs, unrepairable) = FullFormProtector.reconcile(expected: plan.expected, observed: now.metadata)
            #expect(unrepairable.isEmpty, "\(unrepairable)")
            #expect(!repairs.contains { $0.target == .field(.authors) }, "authors unchanged by the form")
            #expect(now.listing.authors == expected)

            // Only one "Du Bois" author exists on the server: the other seeded book shares it.
            let souls = try await client.listBooks(offset: 0, limit: 10, search: "Souls of Black Folk")
            #expect(souls.books.first?.authors == ["Du Bois, W. E. B."])
        } restore: {
            try await restoreMetadata(id: id, to: original, client: client)
        }
        let final = try await snapshot(id, client)
        #expect(final.listing.authors == original.listing.authors)
        #expect(final.listing.authorSort == original.listing.authorSort)
        await finish()
    }

    // MARK: - Full form

    @Test func aNoOpFullFormLeavesEveryFieldIdentical() async throws {
        let client = try await client()
        let id = try await bookID("The Great Gatsby", client: client)
        let before = try await snapshot(id, client)
        let form = try #require(before.form)
        #expect(form.value(of: "rating") == (ContractEnvironment.usesJSONAPI ? "3.5" : "3"), "the template shows 3.5 stars as 3")
        let plan = try FullFormProtector.plan(form: form, current: before.metadata, change: FullFormChange()).get()
        #expect(plan.submission.value(of: "rating") == "3.5")

        let response = try await client.submitEditForm(plan.submission)
        #expect(response.errors.isEmpty, "\(response.errors)")
        var after = try await snapshot(id, client)
        let (repairs, unrepairable) = FullFormProtector.reconcile(expected: plan.expected, observed: after.metadata)
        #expect(unrepairable.isEmpty, "\(unrepairable)")
        for repair in repairs {
            guard case .field(let field) = repair.target else { continue }
            _ = try await client.editField(field, bookID: id, value: repair.value, recomputeSort: repair.recomputeSort)
        }
        after = try await snapshot(id, client)
        #expect(after.listing == before.listing)
        #expect(after.details?.rating == 7, "half star kept")
        #expect(after.details?.tags == before.details?.tags)
        #expect(after.details?.pubdate == before.details?.pubdate)
        #expect(stableFields(after.form) == stableFields(before.form))
        await finish()
    }

    @Test func theProtectorRefusesABookWithACommaTag() async throws {
        let client = try await client()
        let id = try await bookID("The Hound of the Baskervilles", client: client)
        let before = try await snapshot(id, client)
        #expect(before.metadata.tags.contains("Holmes, Sherlock"))
        let result = FullFormProtector.plan(form: try #require(before.form), current: before.metadata,
                                            change: FullFormChange(pubdate: .some(PublicationDate(year: 1902, month: 4, day: 2))))
        if ContractEnvironment.usesJSONAPI {
            // CWA 5 changes only what differs, so the tag is safe.
            _ = try result.get()
            _ = try await post(FullFormChange(pubdate: .some(PublicationDate(year: 1902, month: 4, day: 2))), bookID: id, client: client)
            #expect(try await snapshot(id, client).metadata.tags == before.metadata.tags)
            _ = try await post(FullFormChange(pubdate: .some(before.metadata.pubdate)), bookID: id, client: client)
            #expect(try await snapshot(id, client).metadata == before.metadata)
        } else {
            #expect(throws: FullFormRefusal.self) { try result.get() }
        }
        await finish()
    }

    /// Plans and posts one full-form change, repairs collateral changes, returns the result.
    func post(_ change: FullFormChange, bookID id: Int, client: CWAClient) async throws -> BookSnapshot {
        let fresh = try await snapshot(id, client)
        let plan = try FullFormProtector.plan(form: try #require(fresh.form), current: fresh.metadata, change: change).get()
        let response = try await client.submitEditForm(plan.submission)
        #expect(response.errors.isEmpty, "\(response.errors)")
        let after = try await snapshot(id, client)
        let (repairs, unrepairable) = FullFormProtector.reconcile(expected: plan.expected, observed: after.metadata)
        #expect(unrepairable.isEmpty, "\(unrepairable)")
        for repair in repairs {
            guard case .field(let field) = repair.target else { continue }
            _ = try await client.editField(field, bookID: id, value: repair.value, recomputeSort: repair.recomputeSort)
        }
        let repaired = try await snapshot(id, client)
        #expect(MetadataComparison.differences(expected: plan.expected, observed: repaired.metadata).isEmpty)
        return repaired
    }

    @Test func publicationDateAndIdentifiers() async throws {
        let client = try await client()
        let id = try await bookID("The Great Gatsby", client: client)
        let original = try await snapshot(id, client)
        let base = original.metadata
        try await restoring {
            var now = try await post(FullFormChange(pubdate: .some(PublicationDate(year: 1925, month: 4, day: 11))), bookID: id, client: client)
            #expect(now.metadata.pubdate == PublicationDate(year: 1925, month: 4, day: 11))
            now = try await post(FullFormChange(pubdate: .some(nil)), bookID: id, client: client)
            #expect(now.metadata.pubdate == nil, "an empty date clears it")
            #expect(now.details?.pubdate == nil)

            now = try await post(FullFormChange(identifiers: base.identifiers + [BookIdentifier(type: "goodreads", value: "4671")]), bookID: id, client: client)
            #expect(now.metadata.identifiers.contains(BookIdentifier(type: "goodreads", value: "4671")))
            now = try await post(FullFormChange(identifiers: base.identifiers + [BookIdentifier(type: "goodreads", value: "4672")]), bookID: id, client: client)
            #expect(now.metadata.identifiers.contains(BookIdentifier(type: "goodreads", value: "4672")))
            now = try await post(FullFormChange(identifiers: base.identifiers), bookID: id, client: client)
            #expect(MetadataComparison.identifierMap(now.metadata.identifiers) == MetadataComparison.identifierMap(base.identifiers))
        } restore: {
            _ = try await post(FullFormChange(pubdate: .some(base.pubdate), identifiers: base.identifiers), bookID: id, client: client)
        }
        let final = try await snapshot(id, client)
        #expect(final.listing == original.listing)
        #expect(final.metadata == base)
        await finish()
    }

    // MARK: - Covers

    @Test func coverUploadAndURL() async throws {
        let client = try await client()
        let id = try await bookID("The Great Gatsby", client: client)
        let originalCover = try await client.coverData(bookID: id, resolution: .original)
        let original = try await snapshot(id, client)
        let jpeg = try Self.testJPEG()
        // Calibre-Web stores every upload through ImageMagick, so the bytes change.
        let storesAsSent = ContractEnvironment.expectedVersion.product != .calibreWeb
        try await restoring {
            let uploaded = try await post(FullFormChange(coverImage: CoverImage(data: jpeg)), bookID: id, client: client)
            #expect(uploaded.listing.hasCover)
            #expect(uploaded.details?.lastModified != original.details?.lastModified)
            let stored = try await client.coverData(bookID: id, resolution: .original)
            #expect(storesAsSent ? stored == jpeg : (stored != originalCover && stored.starts(with: [0xFF, 0xD8])), "a JPEG is stored as sent")

            // The server downloads it itself; it may have no internet access.
            let url = "https://www.gutenberg.org/cache/epub/64317/pg64317.cover.medium.jpg"
            let fresh = try await snapshot(id, client)
            let plan = try FullFormProtector.plan(form: try #require(fresh.form), current: fresh.metadata, change: FullFormChange(coverURL: url)).get()
            let response = try await client.submitEditForm(plan.submission)
            let fetched = try await client.coverData(bookID: id, resolution: .original)
            if response.errors.isEmpty {
                #expect(fetched != stored, "the cover came from the URL")
            } else {
                print("Cover from URL not verified: the server reported \(response.errors) (no internet access from the container?)")
                #expect(fetched == stored, "a failed download leaves the cover alone")
            }
            await #expect(throws: (any Error).self, "the server refuses local addresses") {
                let local = try await snapshot(id, client)
                let plan = try FullFormProtector.plan(form: try #require(local.form), current: local.metadata,
                                                      change: FullFormChange(coverURL: "http://127.0.0.1:8083/static/favicon.ico")).get()
                let answer = try await client.submitEditForm(plan.submission)
                if !answer.errors.isEmpty { throw CWAError.rejected(answer.errors[0]) }
            }
        } restore: {
            _ = try await post(FullFormChange(coverImage: CoverImage(data: originalCover)), bookID: id, client: client)
        }
        let restoredCover = try await client.coverData(bookID: id, resolution: .original)
        #expect(storesAsSent ? restoredCover == originalCover : restoredCover.count > jpeg.count, "the original picture is back")
        let final = try await snapshot(id, client)
        #expect(final.listing == original.listing)
        await finish()
    }

    /// A small JPEG made on the spot (no fixture: the bytes must differ from every seed cover).
    static func testJPEG() throws -> Data {
        let width = 200, height = 300
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: CGFloat.random(in: 0...1), alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    // MARK: - Read and archived

    @Test func readAndArchivedTogglesFromEveryState() async throws {
        let client = try await client()
        let id = try await bookID("Metamorphosis", client: client)
        let original = try #require(try await client.book(id: id, titleHints: ["Metamorphosis"]))

        func state() async throws -> RemoteBook {
            try #require(try await client.book(id: id, titleHints: ["Metamorphosis"]))
        }
        func set(read: Bool? = nil, archived: Bool? = nil) async throws {
            let now = try await state()
            if let read, now.isRead != read { try await client.toggleRead(bookID: id) }
            if let archived, now.isArchived != archived { try await client.toggleArchived(bookID: id) }
        }

        try await restoring {
            for start in [false, true] {
                for target in [false, true] {
                    try await set(read: start)
                    #expect(try await state().isRead == start)
                    try await set(read: target)
                    #expect(try await state().isRead == target, "read \(start) → \(target)")
                }
            }
            for start in [false, true] {
                for target in [false, true] {
                    try await set(archived: start)
                    #expect(try await state().isArchived == start)
                    try await set(archived: target)
                    #expect(try await state().isArchived == target, "archived \(start) → \(target)")
                }
            }
        } restore: {
            try await set(read: original.isRead, archived: original.isArchived)
        }
        let final = try await state()
        #expect(final.isRead == original.isRead && final.isArchived == original.isArchived)
        await finish()
    }

    // MARK: - Shelves

    @Test func shelfLifecycle() async throws {
        let client = try await client()
        let bookID = try await bookID("Metamorphosis", client: client)
        let uuid = try #require(try await client.book(id: bookID, titleHints: ["Metamorphosis"])).uuid
        let options = try await client.shelfFormOptions()
        // NextGen has a role of its own for sharing one's shelves, which the seeded editor lacks.
        #expect(options.canEditPublicShelves == (ContractEnvironment.expectedVersion.product != .nextGen),
                "the editor account has the edit-shelves role")
        #expect(options.offersKoboSync, "Kobo sync is on and the editor syncs selected shelves (Phase 7 seed)")

        let name = "Contract Shelf \(UUID().uuidString.prefix(6))"
        let shelfID = try await client.createShelf(ShelfSettings(name: name, isPublic: false, koboSync: nil))
        // Regular and magic shelves number separately: on a fresh server a magic shelf can have the same id.
        try await restoring {
            var shelves = try await client.shelves()
            let created = try #require(shelves.first { $0.kind == .regular && $0.id == shelfID })
            #expect(created.name == name && !created.isPublic)
            #expect(try await client.shelfSettings(shelfID: shelfID).koboSync == false, "created without the Kobo flag")

            #expect(try await client.addBook(bookID, toShelf: shelfID) == .changed)
            #expect(try await client.addBook(bookID, toShelf: shelfID) == .alreadyInState)
            let onShelf = try await client.shelfBooks(created)
            #expect(onShelf.map(\.uuid) == [uuid], "\(onShelf.map(\.title))")
            #expect(try await client.removeBook(bookID, fromShelf: shelfID) == .changed)
            #expect(try await client.removeBook(bookID, fromShelf: shelfID) == .alreadyInState)
            let emptied = try await client.shelfBooks(created)
            #expect(emptied.isEmpty)

            var settings = try await client.shelfSettings(shelfID: shelfID)
            #expect(settings.name == name)
            settings.name = name + " Renamed"
            try await client.updateShelf(shelfID, settings: settings)
            shelves = try await client.shelves()
            #expect(shelves.first { $0.kind == .regular && $0.id == shelfID }?.name == name + " Renamed")
            #expect(shelves.first { $0.kind == .regular && $0.id == shelfID }?.isPublic == false, "settings kept")

            await #expect(throws: CWAError.self, "a duplicate name is refused") {
                _ = try await client.createShelf(ShelfSettings(name: name + " Renamed", isPublic: false, koboSync: nil))
            }
        } restore: {
            if try await client.shelves().contains(where: { $0.kind == .regular && $0.id == shelfID }) {
                try await client.deleteShelf(shelfID)
            }
        }
        #expect(try await !client.shelves().contains { $0.kind == .regular && $0.id == shelfID })
        await #expect(throws: CWAError.self, "deleting a missing shelf is reported") {
            try await client.deleteShelf(shelfID)
        }
        await finish()
    }

    // MARK: - Kobo (Phase 7)

    /// The seed turns Kobo sync on and the editor syncs selected shelves only, with one private
    /// "Kobo Reading" shelf (Emma), as on the owner's server.
    @Test func koboShelvesAreDiscoveredAndAKoboShelfCanBeCreated() async throws {
        let client = try await client()
        let settings = try await client.accountSendSettings()
        #expect(settings.kobo == .selectedShelves)
        let shelves = try await client.shelves().filter { $0.kind == .regular }
        var syncing: [String] = []
        for shelf in shelves {
            if try await client.shelfSettings(shelfID: shelf.id).koboSync == true { syncing.append(shelf.name) }
        }
        #expect(syncing == ["Kobo Reading"], "only the seeded Kobo shelf syncs; public shelves of others have no Kobo flag for this user")

        // "Send to Kobo" = add to the Kobo shelf; the book syncs at the device's next sync.
        let koboShelf = try #require(shelves.first { $0.name == "Kobo Reading" })
        let bookID = try await bookID("Metamorphosis", client: client)
        try await restoring {
            #expect(try await client.addBook(bookID, toShelf: koboShelf.id) == .changed)
            let onShelf = try await client.shelfBooks(koboShelf)
            #expect(onShelf.map(\.title).contains("Metamorphosis"))
        } restore: {
            _ = try await client.removeBook(bookID, fromShelf: koboShelf.id)
        }
        let restored = try await client.shelfBooks(koboShelf)
        #expect(restored.map(\.title) == ["Emma"])

        // Creating a shelf with the Kobo flag.
        let name = "Contract Kobo \(UUID().uuidString.prefix(6))"
        let shelfID = try await client.createShelf(ShelfSettings(name: name, isPublic: false, koboSync: true))
        try await restoring {
            let created = try await client.shelfSettings(shelfID: shelfID)
            #expect(created.koboSync == true)
            var off = created
            off.koboSync = false
            try await client.updateShelf(shelfID, settings: off)
            #expect(try await client.shelfSettings(shelfID: shelfID).koboSync == false)
        } restore: {
            try await client.deleteShelf(shelfID)
        }
        await finish()
    }

    @Test(.enabled(if: ContractEnvironment.hasProbe, "set CWA_PROBE_USER in .env.test"))
    func theProbeSyncsTheWholeLibraryToKobo() async throws {
        let probe = try await ContractContext.probe.client()
        let settings = try await probe.accountSendSettings()
        #expect(settings.kobo == .wholeLibrary, "CWA's default once Kobo sync is on")
        #expect(settings.ereaderAddresses.isEmpty, "the probe has no e-reader address, like the owner's account")
        await ContractContext.probe.saveCookies()
    }

    // MARK: - Refusals

    @Test(.enabled(if: ContractEnvironment.hasProbe, "set CWA_PROBE_USER in .env.test"))
    func theProbeAccountIsRefused() async throws {
        let editor = try await client()
        let gatsbyID = try await bookID("The Great Gatsby", client: editor)
        let before = try await snapshot(gatsbyID, editor)
        let probe = try await ContractContext.probe.client()

        await #expect(throws: CWAError.forbidden) {
            _ = try await probe.editField(.title, bookID: gatsbyID, value: "Probe Title")
        }
        let change = FullFormChange(pubdate: .some(PublicationDate(year: 1902, month: 4, day: 2)))
        let plan = try FullFormProtector.plan(form: try #require(before.form), current: before.metadata, change: change).get()
        await #expect(throws: CWAError.forbidden) {
            _ = try await probe.submitEditForm(plan.submission)
        }
        // A public shelf of another account, without the edit-shelves role.
        let publicShelf = try #require(try await editor.shelves().first { $0.isPublic && $0.kind == .regular })
        await #expect(throws: CWAError.forbidden) {
            _ = try await probe.addBook(gatsbyID, toShelf: publicShelf.id)
        }
        let options = try await probe.shelfFormOptions()
        #expect(!options.canEditPublicShelves)

        let after = try await snapshot(gatsbyID, editor)
        #expect(after.listing == before.listing)
        await ContractContext.probe.saveCookies()
        await finish()
    }

    // MARK: - Restore helper

    /// Puts every single-field value back (only fields that differ), verified by the caller.
    func restoreMetadata(id: Int, to original: BookSnapshot, client: CWAClient) async throws {
        let base = original.metadata
        let now = try await client.snapshot(bookID: id, titleHints: [base.title, "Contract"], includeForm: false)
        let current = now.metadata
        if current.title != base.title { _ = try? await client.editField(.title, bookID: id, value: base.title, recomputeSort: false) }
        if current.authors != base.authors { _ = try? await client.editField(.authors, bookID: id, value: base.authors.joined(separator: " & ")) }
        if current.authorSort != base.authorSort || current.authors != base.authors {
            _ = try? await client.editField(.authorSort, bookID: id, value: base.authorSort)
        }
        if current.titleSort != base.titleSort { _ = try? await client.editField(.titleSort, bookID: id, value: base.titleSort) }
        if current.series != base.series { _ = try? await client.editField(.series, bookID: id, value: base.series ?? "") }
        if now.listing.seriesIndex != original.listing.seriesIndex {
            _ = try? await client.editField(.seriesIndex, bookID: id, value: SeriesIndexValue.text(original.listing.seriesIndex ?? 1))
        }
        if Set(current.tags) != Set(base.tags) { _ = try? await client.editField(.tags, bookID: id, value: base.tags.joined(separator: ",")) }
        if current.publisher != base.publisher { _ = try? await client.editField(.publishers, bookID: id, value: base.publisher ?? "") }
        if current.languages != base.languages { _ = try? await client.editField(.languages, bookID: id, value: base.languages.joined(separator: ", ")) }
        if current.comments != base.comments { _ = try? await client.editField(.comments, bookID: id, value: base.comments ?? "") }
        if current.rating != base.rating { _ = try? await client.editField(.rating, bookID: id, value: RatingValue.stars(base.rating)) }
    }
}
