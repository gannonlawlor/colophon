import CWAClient
import Foundation
import Testing
@testable import UploadKit

/// Uploads against the live local test server, as the editor (upload role), and deletes the
/// uploaded book again as the admin (the editor has no delete role), so the library ends as it
/// started. Opt-in: needs CWA_CONTRACT_URL, the editor and the admin account (scripts/test-contract.sh).
/// Sessions are reused from `.cache` like the CWAClient contract suite (the editor shares its cookies).
@Suite(
    "uploads (live local test server)",
    .serialized,
    .enabled(if: UploadContractEnvironment.isAvailable, "set CWA_CONTRACT_* with the admin account and start colophon-cwa-test")
)
struct UploadContractTests {
    @Test func uploadAddFormatRefusalAndDelete() async throws {
        let editor = try await UploadContractEnvironment.client(.editor)
        let admin = try await UploadContractEnvironment.client(.admin)
        let title = "Colophon UI Test Upload contract \(Int(Date().timeIntervalSince1970))"
        let epub = MinimalEPUB.make(title: title, author: "Colophon Test")

        // A new book: accepted, then ingested in the background.
        #expect(try await editor.upload(epub, filename: "contract.epub", to: .newBook) == .accepted)
        var bookID: Int?
        for _ in 0..<40 where bookID == nil {
            try await Task.sleep(for: .milliseconds(500))
            bookID = try await editor.listBooks(offset: 0, limit: 50, search: title).books.first { $0.title == title }?.id
        }
        let id = try #require(bookID, "the upload appears in the library")
        do {
            // Another format for it. CWA 5 has no route for that: refused before anything is sent.
            let added = try await editor.upload(Data("Plain text edition.".utf8), filename: "contract.txt", to: .addFormat(bookID: id))
            #expect(added == (editor.usesJSONAPI ? .refused(CWAClient.noFormatUploads) : .formatAdded(bookID: id)))
            // A file type the server does not take: refused, the reason flashed on the next page.
            let refused = try await editor.upload(Data("MZ".utf8), filename: "contract.exe", to: .newBook)
            if editor.usesJSONAPI {
                guard case .refused(let reason) = refused, reason.contains("exe") else {
                    throw CWAError.rejected("expected the reason in the answer, got \(refused)")
                }
            } else {
                #expect(refused == .refused(UploadAnswer.genericRefusal))
                let problems = try await editor.flashedProblems()
                #expect(problems.contains { $0.contains("exe") }, "\(problems)")
            }
            // The streamed body the background session sends is what the server accepts too.
            let boundary = MultipartFileWriter.newBoundary()
            let request = try await editor.uploadRequest(boundary: boundary)
            #expect(request.value(forHTTPHeaderField: "X-CSRFToken")?.isEmpty == false)
            #expect(request.url?.path().hasSuffix("/upload") == true)
        } catch {
            try await UploadContractEnvironment.delete(id, admin: admin)
            throw error
        }
        try await UploadContractEnvironment.delete(id, admin: admin)
        let gone = try await editor.listBooks(offset: 0, limit: 50, search: title).books
        #expect(gone.isEmpty, "deleted again")
        await UploadContractEnvironment.saveCookies()
    }
}

enum UploadContractEnvironment {
    enum Account: String {
        case editor, admin
    }

    static let repoRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    /// `CWA_CONTRACT_CACHE_DIR` gives a version-matrix run its own sessions (test-server/matrix.sh).
    static let cacheDirectory = ProcessInfo.processInfo.environment["CWA_CONTRACT_CACHE_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        ?? repoRoot.appendingPathComponent(".cache")

    static var url: String? {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["CWA_CONTRACT_URL"], let host = URL(string: url)?.host,
              ["127.0.0.1", "localhost"].contains(host) else { return nil }
        return url
    }

    static func credentials(_ account: Account) -> Credentials? {
        let env = ProcessInfo.processInfo.environment
        let (user, password) = account == .editor
            ? (env["CWA_CONTRACT_USER"], env["CWA_CONTRACT_PASSWORD"])
            : (env["CWA_CONTRACT_ADMIN_USER"], env["CWA_CONTRACT_ADMIN_PASSWORD"])
        guard let user, let password, !user.isEmpty else { return nil }
        return Credentials(username: user, password: password)
    }

    /// Stock Calibre-Web has no `/health`: it answers 404 (docs/API_NOTES.md §17).
    static let isCalibreWeb = ProcessInfo.processInfo.environment["CWA_CONTRACT_VERSION"]?.hasPrefix("Calibre-Web/") == true

    static let isAvailable: Bool = {
        guard let url, credentials(.editor) != nil, credentials(.admin) != nil,
              let health = URL(string: url + "/health") else { return false }
        var request = URLRequest(url: health)
        request.timeoutInterval = 3
        let semaphore = DispatchSemaphore(value: 0)
        let box = Box()
        URLSession(configuration: .ephemeral).dataTask(with: request) { data, response, _ in
            // 503 with CWA's status JSON is a "degraded" CWA: 3.1.4 always answers so (docs/COMPATIBILITY.md).
            let status = (response as? HTTPURLResponse)?.statusCode
            box.ok = status == 200 || (status == 404 && isCalibreWeb) || (status == 503 && data.map { String(decoding: $0, as: UTF8.self).contains("\"version\"") } == true)
            semaphore.signal()
        }.resume()
        _ = semaphore.wait(timeout: .now() + 5)
        return box.ok
    }()

    private final class Box: @unchecked Sendable {
        var ok = false
    }

    /// The editor shares the CWAClient contract suite's cookies and login budget.
    static func files(_ account: Account) -> (cookies: URL, attempts: URL) {
        switch account {
        case .editor: (cacheDirectory.appendingPathComponent("contract-cookies.plist"),
                       cacheDirectory.appendingPathComponent("contract-login-attempts.json"))
        case .admin: (cacheDirectory.appendingPathComponent("contract-admin-cookies.plist"),
                      cacheDirectory.appendingPathComponent("contract-admin-login-attempts.json"))
        }
    }

    @MainActor static var storages: [Account: HTTPCookieStorage] = [:]

    @MainActor
    static func client(_ account: Account) async throws -> CWAClient {
        let client = try makeClient(account)
        _ = try await client.serverVersion() // as the app does when it connects
        return client
    }

    @MainActor
    private static func makeClient(_ account: Account) throws -> CWAClient {
        guard let url, let credentials = credentials(account) else { throw CWAError.unauthorized(.noCredentials) }
        let storage = storages[account] ?? {
            let storage = URLSessionConfiguration.ephemeral.httpCookieStorage ?? HTTPCookieStorage()
            if let data = try? Data(contentsOf: files(account).cookies),
               let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]] {
                for entry in list {
                    let properties = Dictionary(uniqueKeysWithValues: entry.map { (HTTPCookiePropertyKey($0.key), $0.value) })
                    if let cookie = HTTPCookie(properties: properties) { storage.setCookie(cookie) }
                }
            }
            return storage
        }()
        storages[account] = storage
        return CWAClient(
            configuration: try ServerConfiguration(serverURL: url, userAgent: "Colophon-ContractTests/1"),
            credentialProvider: StaticCredentialProvider(credentials),
            rateLimiter: LoginRateLimiter(store: FileLoginAttemptStore(url: files(account).attempts)),
            cookieStorage: storage
        )
    }

    @MainActor
    static func saveCookies() {
        for (account, storage) in storages {
            let properties = (storage.cookies ?? []).compactMap { cookie -> [String: Any]? in
                cookie.properties.map { Dictionary(uniqueKeysWithValues: $0.map { ($0.key.rawValue, $0.value) }) }
            }
            guard let data = try? PropertyListSerialization.data(fromPropertyList: properties, format: .binary, options: 0) else { continue }
            try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            try? data.write(to: files(account).cookies, options: .atomic)
        }
    }

    /// `POST /ajax/delete/<id>` as the admin (API_NOTES §5: reports success even for unknown ids,
    /// so the caller checks the listing afterwards).
    static func delete(_ id: Int, admin: CWAClient) async throws {
        if admin.usesJSONAPI {
            _ = try await admin.session.send(HTTPRequest(method: .delete, path: "/api/v1/books/\(id)", expects: .json))
            return
        }
        if isCalibreWeb {
            _ = try await admin.session.send(HTTPRequest(method: .post, path: "/ajax/deletebook", body: .json(Data(#"{"bookid":[\#(id)]}"#.utf8)),
                                                         expects: .json, headers: ["X-Requested-With": "XMLHttpRequest"]))
            return
        }
        let response = try await admin.session.send(HTTPRequest(method: .post, path: "/ajax/delete/\(id)", expects: .json,
                                                                headers: ["X-Requested-With": "XMLHttpRequest"]))
        let text = String(decoding: response.body, as: UTF8.self)
        guard text.contains("Successfully") else { throw CWAError.rejected("delete \(id): \(text)") }
    }
}
