import Foundation

/// Where an uploaded file goes (API_NOTES §7).
public enum UploadTarget: Sendable, Hashable, Codable {
    /// A new book (`btn-upload`); the server reads the metadata from the file.
    case newBook
    /// Another format of an existing book (`btn-upload-format` + `book_id`).
    case addFormat(bookID: Int)

    /// The multipart file field.
    public var fileField: String {
        switch self {
        case .newBook: "btn-upload"
        case .addFormat: "btn-upload-format"
        }
    }

    /// The file field for a server: CWA 5 has one upload route, for new books only.
    public func fileField(jsonAPI: Bool) -> String { jsonAPI ? "file" : fileField }

    /// Text fields sent before the file.
    public var fields: [(String, String)] {
        switch self {
        case .newBook: []
        case .addFormat(let bookID): [("book_id", String(bookID))]
        }
    }
}

/// What the server said about an upload.
public enum UploadAnswer: Sendable, Equatable, Hashable, Codable {
    /// A new book was accepted; the server ingests it in the background (`{"location": "/tasks"}`).
    case accepted
    /// The format was added to this book (`{"location": "/admin/book/<id>"}`).
    case formatAdded(bookID: Int)
    /// The server did not take the file (`{"location": "/"}` with the reason flashed on the next
    /// page, or an error status); the reason when known.
    case refused(String)

    /// Reads the server's answer (status, body). Never throws: anything unexpected is a refusal
    /// with what was seen.
    public static func parse(status: Int, body: Data, redirectLocation: String? = nil) -> UploadAnswer {
        struct APIAnswer: Decodable {
            struct Problem: Decodable { var message: String }
            var status: String?
            var error: Problem?
        }
        let api = try? JSONDecoder().decode(APIAnswer.self, from: body)
        // CWA 5 says why itself ("File extension 'exe' is not allowed…").
        if status >= 400, status != 401, let message = api?.error?.message, !message.isEmpty { return .refused(message) }
        switch status {
        case 200...299:
            break
        case 300...399:
            if let redirectLocation, redirectLocation.contains("/login") {
                return .refused(sessionEnded)
            }
            return .refused("The server answered with a redirect (\(redirectLocation ?? "?")).")
        case 401:
            return .refused(sessionEnded)
        case 400:
            return .refused("The server refused the upload (no file, or an expired security token).")
        case 403:
            return .refused("Your account doesn’t have the upload permission, or uploads are switched off on the server.")
        case 413:
            return .refused("The file is larger than the server accepts.")
        default:
            return .refused("The server answered with HTTP \(status).")
        }
        if status == 202, api?.status != nil { return .accepted }
        struct Location: Decodable { var location: String }
        guard let location = try? JSONDecoder().decode(Location.self, from: body).location else {
            if looksLikeLogin(body) {
                return .refused(sessionEnded)
            }
            return .refused("The server’s answer was not understood.")
        }
        if location.hasSuffix("/tasks") { return .accepted }
        if let range = location.range(of: "/book/"), let id = Int(location[range.upperBound...].prefix { $0.isNumber }) {
            return .formatAdded(bookID: id)
        }
        return .refused(genericRefusal)
    }

    /// The server's sign-in check turned the upload away (with strong session protection, a change
    /// of network ends the session). The file was not taken; nothing was replayed.
    public static let sessionEnded = "The session had ended (for example, the network changed), so the file wasn’t sent. Tap Retry: Colophon will sign in again by itself."

    /// Shown when the server flashed its reason somewhere the app could not read it.
    public static let genericRefusal = "The server didn’t accept the file (its type may not be allowed on this server, or the book no longer exists)."

    private static func looksLikeLogin(_ body: Data) -> Bool {
        let text = String(decoding: body.prefix(4096), as: UTF8.self)
        return text.contains("name=\"username\"") && text.contains("name=\"password\"")
    }
}

extension CWAClient {
    private var uploadPath: String { usesJSONAPI ? "/api/v1/upload" : "/upload" }

    /// CWA 5 has no route that adds a file to an existing book.
    public static let noFormatUploads = "CWA 5 has no way to add a format to an existing book from an app."

    /// A request for `POST /upload` with a fresh CSRF token and the session's identity, for a
    /// body sent from a file by a background `URLSession` (which cannot refresh a stale token or
    /// log in again itself). Checks the session first, logging in again if needed. The body is
    /// written by `MultipartFileWriter` with the same `boundary`.
    public func uploadRequest(boundary: String) async throws -> URLRequest {
        let token = try await session.freshCSRFToken()
        var request = RequestBuilder(configuration: configuration).urlRequest(
            for: HTTPRequest(method: .post, path: uploadPath, expects: .json, headers: Self.xhrHeaders),
            csrfToken: token
        )
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue(token, forHTTPHeaderField: "X-CSRFToken")
        request.timeoutInterval = 600
        return request
    }

    /// Uploads a small file in one request (tests and small in-memory files; the app streams
    /// larger files from disk in the background).
    public func upload(_ data: Data, filename: String, to target: UploadTarget) async throws -> UploadAnswer {
        if usesJSONAPI, target != .newBook { return .refused(Self.noFormatUploads) }
        var form = MultipartForm()
        for (name, value) in target.fields { form.add(name, value) }
        form.addFile(target.fileField(jsonAPI: usesJSONAPI), filename: filename, contentType: "application/octet-stream", data: data)
        do {
            let response = try await session.send(HTTPRequest(method: .post, path: uploadPath, body: .multipart(form),
                                                              expects: .json, headers: Self.xhrHeaders))
            let answer = UploadAnswer.parse(status: response.statusCode, body: response.body)
            // Calibre-Web answers a new book with that book's page, as for an added format.
            if case .formatAdded = answer, target == .newBook { return .accepted }
            return answer
        } catch CWAError.rejected(let message) {
            return .refused(message)
        } catch CWAError.forbidden {
            return UploadAnswer.parse(status: 403, body: Data())
        } catch CWAError.sessionRenewed {
            return .refused(UploadAnswer.sessionEnded)
        }
    }

    /// The danger messages the server flashed for this session (read by loading a page), such as
    /// why it refused an upload ("File extension 'exe' is not allowed to be uploaded to this server").
    public func flashedProblems() async throws -> [String] {
        if usesJSONAPI { return [] } // the answer to the upload says it
        let response = try await session.send(HTTPRequest(path: "/me", expects: .html))
        return try HTMLPageParser().parse(response.bodyText).flashMessages
            .filter { $0.category == .danger }
            .map(\.text)
    }
}
