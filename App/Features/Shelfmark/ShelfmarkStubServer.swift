#if SHELFMARK && DEBUG
import Foundation

/// A canned Shelfmark server for UI tests and screenshots (launch environment
/// `COLOPHON_UITEST_SHELFMARK=1`). Shelfmark v1.8.0 has no legal release source to queue from,
/// so the release → queue → completion path is exercised against this stub instead. Its books
/// are ones already in the CWA test library, so the hand-off finds them after a real sync.
///
/// Shapes follow the recorded and source-derived fixtures in `Fixtures/shelfmark-1.8.0`.
/// Nothing here downloads anything: queued "downloads" advance one step per status poll.
final class ShelfmarkStubServer: ShelfmarkTransport, @unchecked Sendable {
    static let environmentKey = "COLOPHON_UITEST_SHELFMARK"
    static let serverURL = "https://shelfmark.stub.invalid"

    /// `1` (admin, may download) or `requester` (must request books). Also as a launch argument
    /// (`-ColophonShelfmarkStub 1`), for screenshots on a simulator driven without XCTest.
    static var mode: String? {
        ProcessInfo.processInfo.environment[environmentKey] ?? UserDefaults.standard.string(forKey: "ColophonShelfmarkStub")
    }
    static var isActive: Bool { mode != nil }

    static func fromLaunchEnvironment() -> ShelfmarkStubServer? {
        guard let mode else { return nil }
        return ShelfmarkStubServer(requester: mode == "requester")
    }

    let requester: Bool
    /// Simulated network latency per request (unit tests use none).
    let latency: Duration
    private let lock = NSLock()
    /// Queued task id → number of status polls seen since queueing.
    private var queued: [String: Int] = [:]
    private var queuedOrder: [String] = []
    private var cancelled: Set<String> = []
    private var requests: [[String: Any]] = []

    init(requester: Bool, latency: Duration = .milliseconds(150)) {
        self.requester = requester
        self.latency = latency
    }

    var connection: StoredShelfmarkConnection {
        StoredShelfmarkConnection(serverURL: Self.serverURL, method: .apiKey, apiKey: "stub-key", apiKeyHeader: .bearer,
                                  username: "", password: "", customHeaders: [])
    }

    func clearCookies() async {}

    func send(_ request: URLRequest) async throws -> ShelfmarkHTTPResponse {
        if latency > .zero { try? await Task.sleep(for: latency) }
        guard let url = request.url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return Self.json(404, ["error": "Not found"])
        }
        let method = request.httpMethod ?? "GET"
        let query = Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
        return lock.withLock { route(method: method, path: components.path, query: query, body: body) }
    }

    // MARK: Routing

    private func route(method: String, path: String, query: [String: String], body: [String: Any]) -> ShelfmarkHTTPResponse {
        switch (method, path) {
        case ("GET", "/api/health"):
            return Self.json(200, ["status": "ok", "coordinator": "running"])
        case ("GET", "/api/auth/check"):
            return Self.json(200, ["auth_mode": "builtin", "auth_required": true, "authenticated": false, "is_admin": false])
        case ("GET", "/api/users/me/edit-context"):
            return Self.json(200, ["user": ["id": requester ? 3 : 1, "username": requester ? "requester" : "stubadmin",
                                            "display_name": requester ? "Requester" : "Stub Admin",
                                            "role": requester ? "user" : "admin"]])
        case ("GET", "/api/config"):
            return Self.json(200, [
                "release_version": "v1.8.0", "search_mode": "universal", "default_content_type": "ebook",
                "supported_formats": ["epub", "mobi", "azw3", "pdf"], "release_search_timeout": 300.0,
                "book_languages": [["code": "en", "language": "English"]], "default_language": ["en"],
            ])
        case ("GET", "/api/metadata/providers"):
            return Self.json(200, ["providers": [["name": "openlibrary", "display_name": "Open Library", "enabled": true,
                                                  "available": true, "requires_auth": false]],
                                   "configured_provider": "openlibrary"])
        case ("GET", "/api/metadata/config"):
            return Self.json(200, ["provider": "openlibrary", "display_name": "Open Library", "enabled": true, "available": true,
                                   "capabilities": [], "default_sort": "relevance",
                                   "search_fields": [["key": "author", "label": "Author", "type": "TextSearchField"],
                                                     ["key": "title", "label": "Title", "type": "TextSearchField"]],
                                   "sort_options": [["label": "Most relevant", "value": "relevance"]]])
        case ("GET", "/api/release-sources"):
            return Self.json(200, [["name": "direct_download", "display_name": "Direct Download", "enabled": true,
                                    "supported_content_types": ["ebook"], "browse_results_are_releases": true]])
        case ("GET", "/api/request-policy"):
            let mode = requester ? "request_book" : "download"
            return Self.json(200, ["is_admin": !requester, "requests_enabled": true, "allow_notes": true,
                                   "defaults": ["ebook": mode, "audiobook": mode],
                                   "source_modes": [["source": "direct_download", "modes": ["ebook": mode],
                                                     "supported_content_types": ["ebook"], "browse_results_are_releases": true]]])
        case ("GET", "/api/metadata/search"):
            let text = (query["query"] ?? query["title"] ?? query["isbn"] ?? "").lowercased()
            let books = Self.books.filter { book in
                text.isEmpty || text.split(separator: " ").allSatisfy { word in
                    Self.searchText(book).contains(word)
                }
            }
            return Self.json(200, ["books": books, "page": 1, "total_found": books.count, "has_more": false, "provider": "openlibrary"])
        case ("GET", _) where path.hasPrefix("/api/metadata/book/"):
            let id = path.split(separator: "/").last.map(String.init) ?? ""
            guard let book = Self.books.first(where: { $0["provider_id"] as? String == id }) else {
                return Self.json(404, ["error": "Book not found"])
            }
            return Self.json(200, book)
        case ("GET", _) where path.hasPrefix("/api/covers/"):
            return ShelfmarkHTTPResponse(statusCode: 404)
        case ("GET", "/api/releases"):
            let id = query["book_id"] ?? ""
            guard let book = Self.books.first(where: { $0["provider_id"] as? String == id }) else {
                return Self.json(200, ["releases": [], "sources_searched": ["direct_download"]])
            }
            return Self.json(200, ["book": book, "releases": Self.releases(for: book), "sources_searched": ["direct_download"]])
        case ("POST", "/api/releases/download"):
            if requester {
                return Self.json(403, ["error": "Download not allowed by policy", "code": "policy_requires_request",
                                       "required_mode": "request_book"])
            }
            guard let id = body["source_id"] as? String else { return Self.json(400, ["error": "source_id is required"]) }
            queued[id] = 0
            queuedOrder.removeAll { $0 == id }
            queuedOrder.append(id)
            cancelled.remove(id)
            return Self.json(200, ["status": "queued", "priority": 0])
        case ("GET", "/api/status"):
            return Self.json(200, statusBuckets(advance: true))
        case ("GET", "/api/activity/snapshot"):
            return Self.json(200, ["status": statusBuckets(advance: true), "requests": requests, "dismissed": []])
        case ("GET", "/api/downloads/active"):
            return Self.json(200, ["active_downloads": queued.filter { $0.value < 3 && !cancelled.contains($0.key) }.map(\.key)])
        case ("POST", "/api/activity/dismiss"), ("POST", "/api/activity/dismiss-many"):
            return Self.json(200, ["status": "dismissed"])
        case ("DELETE", "/api/activity/history"):
            for id in queued.keys where queued[id]! >= 3 || cancelled.contains(id) { queued[id] = nil; queuedOrder.removeAll { $0 == id } }
            return Self.json(200, ["status": "cleared", "deleted_count": 1])
        case ("DELETE", _) where path.hasSuffix("/cancel"):
            let id = path.split(separator: "/").dropLast().last.map(String.init) ?? ""
            cancelled.insert(id)
            return Self.json(200, ["status": "cancelled", "book_id": id])
        case ("POST", "/api/requests"):
            let bookData = body["book_data"] as? [String: Any] ?? [:]
            let record: [String: Any] = [
                "id": requests.count + 1, "user_id": 3, "username": "requester", "status": "pending",
                "request_level": body["context"].flatMap { ($0 as? [String: Any])?["request_level"] } ?? "book",
                "content_type": "ebook", "book_data": bookData, "note": body["note"] ?? NSNull(),
                "created_at": "2026-12-09T09:00:00Z", "updated_at": "2026-12-09T09:00:00Z",
            ]
            requests.append(record)
            return Self.json(201, record)
        case ("GET", "/api/requests"):
            return Self.json(200, requests)
        case ("GET", "/api/admin/requests"):
            return Self.json(200, requests.filter { $0["status"] as? String == "pending" })
        default:
            return Self.json(404, ["error": "Not found in the stub: \(method) \(path)"])
        }
    }

    /// Each poll moves every queued download one step: queued → downloading 40% → 80% → complete.
    private func statusBuckets(advance: Bool) -> [String: Any] {
        var buckets: [String: [String: Any]] = ["queued": [:], "resolving": [:], "locating": [:], "downloading": [:],
                                                "complete": [:], "error": [:], "cancelled": [:]]
        for id in queuedOrder {
            guard let step = queued[id], let release = Self.allReleases.first(where: { $0.release["source_id"] as? String == id }) else { continue }
            let bucket: String
            var task: [String: Any] = [
                "id": id, "title": release.book["title"] ?? "", "author": (release.book["authors"] as? [String])?.joined(separator: ", ") ?? "",
                "format": release.release["format"] ?? "", "size": release.release["size"] ?? "", "source": "direct_download",
                "source_display_name": "Direct Download", "content_type": "ebook", "added_time": 1797000000.0,
                "priority": 0, "retry_available": false, "user_id": 1, "username": "stubadmin",
            ]
            if cancelled.contains(id) {
                bucket = "cancelled"
                task["status_message"] = "Cancelled"
            } else {
                switch step {
                case 0:
                    bucket = "queued"; task["progress"] = 0.0; task["status_message"] = "Waiting in queue"
                case 1:
                    bucket = "downloading"; task["progress"] = 40.0; task["status_message"] = "Downloading 1.2 MB/s, 3s left"
                case 2:
                    bucket = "downloading"; task["progress"] = 80.0; task["status_message"] = "Downloading 1.2 MB/s, 1s left"
                default:
                    bucket = "complete"; task["progress"] = 100.0; task["status_message"] = "Complete"
                    task["finished_at"] = 1797000060.0
                }
                if advance { queued[id] = step + 1 }
            }
            task["status"] = bucket
            buckets[bucket]?[id] = task
        }
        return buckets
    }

    // MARK: Canned data (books from the CWA test library)

    nonisolated(unsafe) private static let books: [[String: Any]] = [
        [
            "provider": "openlibrary", "provider_id": "OL450063W", "provider_display_name": "Open Library",
            "title": "Frankenstein", "authors": ["Mary Wollstonecraft Shelley"], "publish_year": 1818,
            "isbn_13": NSNull(), "language": "eng", "cover_url": "/api/covers/openlibrary_OL450063W",
            "description": "A scientist builds a creature and then abandons it.", "library": ["ebook": NSNull()],
            "display_fields": [["icon": "star", "label": "Rating", "value": "4.0 (812)"]],
        ],
        [
            "provider": "openlibrary", "provider_id": "OL66554W", "provider_display_name": "Open Library",
            "title": "Pride and Prejudice", "authors": ["Jane Austen"], "publish_year": 1813,
            "isbn_13": "9780141439518", "language": "eng", "cover_url": "/api/covers/openlibrary_OL66554W",
            "publisher": "T. Egerton, Whitehall", "library": ["ebook": NSNull()],
            "display_fields": [["icon": "star", "label": "Rating", "value": "4.2 (432)"]],
        ],
        [
            "provider": "openlibrary", "provider_id": "OL1STUBW", "provider_display_name": "Open Library",
            "title": "The Stub Server Companion", "authors": ["Ada Placeholder"], "publish_year": 2026,
            "isbn_13": "9780000000002", "language": "eng", "cover_url": "/api/covers/openlibrary_OL1STUBW",
            "library": ["ebook": NSNull()],
        ],
    ]

    private static func searchText(_ book: [String: Any]) -> String {
        ([book["title"] as? String ?? "", book["isbn_13"] as? String ?? ""] + (book["authors"] as? [String] ?? []))
            .joined(separator: " ").lowercased()
    }

    private static func releases(for book: [String: Any]) -> [[String: Any]] {
        allReleases.filter { $0.book["provider_id"] as? String == book["provider_id"] as? String }.map(\.release)
    }

    nonisolated(unsafe) private static let allReleases: [(book: [String: Any], release: [String: Any])] = books.flatMap { book -> [(book: [String: Any], release: [String: Any])] in
        let id = book["provider_id"] as? String ?? ""
        let title = book["title"] as? String ?? ""
        func release(_ suffix: String, _ format: String, _ size: String, _ bytes: Int) -> [String: Any] {
            ["source": "direct_download", "source_id": "stub-\(id)-\(suffix)", "title": "\(title) (\(format.uppercased()))",
             "format": format, "language": "en", "size": size, "size_bytes": bytes, "content_type": "ebook", "extra": [:]]
        }
        return [
            (book, release("epub", "epub", "512.0 KB", 524_288)),
            (book, release("epub-images", "epub", "1.4 MB", 1_468_006)),
            (book, release("mobi", "mobi", "780.0 KB", 798_720)),
            (book, release("pdf", "pdf", "2.1 MB", 2_202_009)),
        ]
    }

    private static func json(_ status: Int, _ value: Any) -> ShelfmarkHTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: value)) ?? Data()
        return ShelfmarkHTTPResponse(statusCode: status, headers: ["Content-Type": "application/json"], body: data)
    }
}
#endif
