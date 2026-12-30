import Foundation

/// Decides whether another address leads to the same library as the profile, before the app
/// uses it. Two Calibre-Web servers can look alike (same version, same titles); book uuids are
/// random per library, so a book the app knows must have the same uuid there.
public enum SameServerCheck {
    public enum Verdict: Sendable, Equatable {
        /// Same version, and the books the app knows have the same uuids there.
        case same
        /// Same library (uuids match) but another version: the server was upgraded since the
        /// version was recorded. Used, and the new version recorded.
        case sameLibraryNewVersion(ServerVersion)
        /// A different library: never used, never mixed into the local copy.
        case differentLibrary(String)
        /// Not CWA, or nothing to compare (an empty library on a different version).
        case undecided(String)

        public var isUsable: Bool {
            switch self {
            case .same, .sameLibraryNewVersion: true
            case .differentLibrary, .undecided: false
            }
        }
    }

    /// - Parameters:
    ///   - expectedVersion: the profile's version (from its first sign-in or last sync); nil when unknown.
    ///   - candidateVersion: what the other address's `/health` reports.
    ///   - known: book id → uuid from the local library (empty before the first sync).
    ///   - listed: (id, uuid) of the first listing page read through the other address.
    ///   - knownUUIDsFound: for uuids the app knows that were not on that page, whether the other
    ///     address knows them (`nil` when not asked).
    public static func decide(
        expectedVersion: ServerVersion?,
        candidateVersion: ServerVersion,
        known: [Int: String],
        listed: [(id: Int, uuid: String)],
        knownUUIDsFound: Bool? = nil
    ) -> Verdict {
        var matches = 0
        for book in listed {
            guard let uuid = known[book.id] else { continue }
            // CWA 5 lists books under a stand-in, which says nothing about a real uuid.
            guard RemoteBook.isPlaceholderUUID(uuid) == RemoteBook.isPlaceholderUUID(book.uuid) else { continue }
            if uuid.lowercased() != book.uuid.lowercased() {
                return .differentLibrary("Book \(book.id) is a different book at this address.")
            }
            matches += 1
        }
        let versionMatches = expectedVersion.map { $0.agrees(with: candidateVersion) } ?? true
        if known.isEmpty {
            // Nothing synced yet: the version is all there is to compare.
            return versionMatches ? .same : .undecided("This address runs \(candidateVersion.displayName), the other \(expectedVersion?.displayName ?? "?").")
        }
        if matches == 0 {
            switch knownUUIDsFound {
            case true?: matches = 1
            case false?: return .differentLibrary("None of the books in your library are at this address.")
            case nil: return .undecided("No book to compare at this address yet.")
            }
        }
        return versionMatches ? .same : .sameLibraryNewVersion(candidateVersion)
    }
}

extension CWAClient {
    /// Reads what `SameServerCheck` needs through this client's (candidate) address: the version
    /// and the first listing page; asks for up to two known uuids when the page shares no book
    /// with the local library. Signs in at that address if needed (one login).
    public func sameServerVerdict(expectedVersion: ServerVersion?, known: [Int: String]) async throws -> SameServerCheck.Verdict {
        let version: ServerVersion
        do {
            version = try await serverVersion()
        } catch CWAError.unsupportedServer(let reason) {
            return .undecided("Not a supported server at this address (\(reason)).")
        }
        let page = try await listBooks(offset: 0, limit: 20)
        var listed = page.books.map { (id: $0.id, uuid: $0.uuid) }
        // CWA 5 tells real uuids in its feeds only. Archived books are not in them, which is fine here.
        if usesJSONAPI, supportsFeeds, let feed = try? await opdsBooks(offset: 0) {
            listed += feed.books.compactMap { book in book.bookID.map { (id: $0, uuid: book.uuid) } }
        }
        var found: Bool?
        let comparable = listed.contains { book in
            known[book.id].map { RemoteBook.isPlaceholderUUID($0) == RemoteBook.isPlaceholderUUID(book.uuid) } ?? false
        }
        if !known.isEmpty, !comparable {
            found = false
            let real = known.values.filter { !RemoteBook.isPlaceholderUUID($0) }
            if real.isEmpty { found = nil }
            for uuid in real.sorted().prefix(2) {
                do {
                    if try await bookDetails(uuid: uuid) != nil { found = true; break }
                } catch {
                    found = nil // e.g. no password for HTTP Basic (a browser sign-in): cannot tell
                    break
                }
            }
        }
        return SameServerCheck.decide(expectedVersion: expectedVersion, candidateVersion: version,
                                      known: known, listed: listed, knownUUIDsFound: found)
    }
}
