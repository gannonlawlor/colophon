import Foundation

/// What a session remembers about books on a CWA 5 server, for the two things its lists lack: the
/// real uuids (only the OPDS feeds have them), and, for an account without the edit role, the
/// fields that take a request per book. In memory only.
public final class APIBookCache: @unchecked Sendable {
    private let lock = NSLock()
    private var uuids: [Int: String] = [:]
    private var books: [Int: (lastModified: String, book: RemoteBook)] = [:]

    func uuid(ofBook id: Int) -> String? { lock.withLock { uuids[id] } }

    func note(uuid: String, ofBook id: Int) { lock.withLock { uuids[id] = uuid } }

    /// The book as read before, if it was not modified since.
    func book(_ id: Int, lastModified: String?) -> RemoteBook? {
        lock.withLock {
            guard let lastModified, let known = books[id], known.lastModified == lastModified else { return nil }
            return known.book
        }
    }

    func note(_ book: RemoteBook, lastModified: String?) {
        guard let lastModified else { return }
        lock.withLock { books[book.id] = (lastModified, book) }
    }
}

/// Lets one edit at a time through to a CWA 5 server. It handles requests in parallel, and two edits
/// that create the same tag (or author, series…) at once make one of them fail with a database
/// error, as a bulk edit would ("UNIQUE constraint failed: tags.name", seen on 5.0.0).
actor APIWriteGate {
    private var isBusy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        if !isBusy {
            isBusy = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func leave() {
        if waiting.isEmpty { isBusy = false } else { waiting.removeFirst().resume() }
    }
}
