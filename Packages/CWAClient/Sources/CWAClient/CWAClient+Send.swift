import Foundation
import SwiftSoup

/// One way the server offers to e-mail a book to the account's e-reader (API_NOTES §9).
public struct EReaderSendOption: Sendable, Equatable, Hashable {
    /// Lower-case format the route takes (`epub`, `pdf`).
    public var format: String
    /// 0 = send the file as is; 1 = convert the book's MOBI into `format` first; 2 = convert its AZW3.
    public var convert: Int
    /// The server's own wording ("Send Epub to eReader").
    public var label: String

    public init(format: String, convert: Int, label: String) {
        self.format = format.lowercased()
        self.convert = convert
        self.label = label
    }
}

/// What a book's page says about sending it to an e-reader: the formats an e-reader takes. CWA
/// 4.0.8 shows the send dialog whether or not the server's SMTP settings are configured, so only
/// a send attempt tells (it is refused at once, nothing queued, when SMTP is not set up).
public struct EReaderSendPage: Sendable, Equatable {
    public var options: [EReaderSendOption]
    /// The account's saved e-reader addresses, as the send dialog lists them.
    public var addresses: [String]

    public init(options: [EReaderSendOption], addresses: [String]) {
        self.options = options
        self.addresses = addresses
    }
}

/// How the account's Kobo sync works (from the profile page, `/me`).
public enum KoboSyncMode: Sendable, Equatable {
    /// Kobo sync is off on the server (the profile has no Kobo settings).
    case unavailable
    /// Every book syncs to the account's Kobo.
    case wholeLibrary
    /// Only shelves with "Sync this shelf with Kobo" sync.
    case selectedShelves
}

/// The send-related settings on the account's profile page.
public struct AccountSendSettings: Sendable, Equatable {
    /// E-reader addresses (`kindle_mail`, comma-separated on the server).
    public var ereaderAddresses: [String]
    public var kobo: KoboSyncMode

    public init(ereaderAddresses: [String], kobo: KoboSyncMode) {
        self.ereaderAddresses = ereaderAddresses
        self.kobo = kobo
    }
}

/// The server's answer to a send request: it queues the e-mail as a background task, or refuses
/// with a reason ("Please configure the SMTP mail settings first...").
public enum EReaderSendResponse: Sendable, Equatable {
    case queued(String)
    case refused(String)
}

/// A background task on the server (`/ajax/emailstat`, API_NOTES §10).
public struct ServerTask: Sendable, Equatable, Identifiable {
    public enum State: Sendable, Equatable {
        case waiting
        case running
        case finished
        case failed
        case cancelled
    }

    public var id: String
    public var user: String
    /// Plain text of the task's message ("E-mail: Pride and Prejudice send to eReader").
    public var message: String
    /// The book the message links to (`/book/<id>`), if any.
    public var bookID: Int?
    public var state: State
    public var error: String?
    /// As the server prints it, minute precision ("2026-12-09 02:04").
    public var startTime: String?
    /// 0…1, from "45 %".
    public var progress: Double?
    /// As the server prints it ("1:02s").
    public var runtime: String?

    public init(id: String, user: String, message: String, bookID: Int?, state: State, error: String?, startTime: String?,
                progress: Double? = nil, runtime: String? = nil) {
        self.id = id
        self.user = user
        self.message = message
        self.bookID = bookID
        self.state = state
        self.error = error
        self.startTime = startTime
        self.progress = progress
        self.runtime = runtime
    }

    /// An e-mail task (send to e-reader), as opposed to uploads and conversions.
    ///
    /// The task's name is translated ("E-mail", "E-Mail", "Courriel"), so it is told apart by its
    /// shape (`cps/tasks_status.py`, `cps/helper.py`): an e-mail task's message links the book
    /// (`/book/<id>`); a new-book upload links nothing; a conversion names the format pair
    /// ("EPUB -> MOBI: <a …>"), whatever the language. A format added to an existing book also
    /// links it and cannot be told from an e-mail without the words; callers only consider tasks
    /// for the book just sent, by the same user, that appeared after the send.
    public var isEmail: Bool {
        guard bookID != nil else { return false }
        return !Self.isConversion(message)
    }

    /// "Convert: EPUB -> MOBI: Title" (any language): two upper-case formats around "->".
    static func isConversion(_ message: String) -> Bool {
        message.range(of: #"\b[A-Z0-9]{2,8} -> [A-Z0-9]{2,8}\b"#, options: .regularExpression) != nil
    }
}

/// Why the server refused a send, told apart without reading its words (which are in the
/// account's language).
public enum EReaderRefusalReason: Sendable, Equatable {
    /// The server's mail (SMTP) settings are not set up: the refusal applies to every book.
    case mailNotConfigured
    /// Something else (no e-reader address, a missing file, a conversion error…).
    case other
}

extension CWAClient {
    /// The send options on a book's page (`GET /book/<id>`).
    public func ereaderSendPage(bookID: Int) async throws -> EReaderSendPage {
        if usesJSONAPI { return try await apiEReaderSendPage(bookID: bookID) }
        let response = try await session.send(HTTPRequest(path: "/book/\(bookID)", expects: .html))
        return try EReaderSendParser().parseBookPage(response.bodyText, bookID: bookID)
    }

    /// The account's e-reader addresses and Kobo sync mode (`GET /me`).
    public func accountSendSettings() async throws -> AccountSendSettings {
        if usesJSONAPI { return try await apiAccountSendSettings() }
        let response = try await session.send(HTTPRequest(path: "/me", expects: .html))
        return try EReaderSendParser().parseProfile(response.bodyText)
    }

    public static func sendToEReaderRequest(bookID: Int, format: String, convert: Int) -> HTTPRequest {
        HTTPRequest(method: .post, path: "/send/\(bookID)/\(format.lowercased())/\(convert)", expects: .json, headers: xhrHeaders)
    }

    /// Asks the server to e-mail a book to the account's e-reader address(es)
    /// (`POST /send/<id>/<format>/<convert>`). Never retried: a second request sends a second e-mail.
    public func sendToEReader(bookID: Int, format: String, convert: Int) async throws -> EReaderSendResponse {
        if usesJSONAPI { return try await apiSendToEReader(bookID: bookID, format: format, convert: convert) }
        let response = try await session.send(Self.sendToEReaderRequest(bookID: bookID, format: format, convert: convert))
        return try EReaderSendParser().parseSendResponse(response.body)
    }

    /// Classifies a refusal from `sendToEReader` without reading its (localized) words.
    ///
    /// `POST /send/...` checks the mail settings first, and `POST /send_selected/<id>` makes the
    /// same check first with the same message; with mail set up, `/send_selected` without any
    /// address refuses with a different one ("No email addresses selected") before it could send
    /// anything (`cps/web.py`). So the refusal is "mail not configured" exactly when an empty
    /// `/send_selected` answers with the same message. Sends nothing in either case.
    ///
    /// Calibre-Web has no `/send_selected`; its login page tells whether mail is set up.
    /// `nil` when the probe itself failed (then the caller keeps the server's message as it is).
    public func classifySendRefusal(bookID: Int, message: String) async -> EReaderRefusalReason? {
        if usesJSONAPI { return await apiClassifySendRefusal() }
        if session.capabilityBox.product == .calibreWeb {
            guard let info = try? await loginPageInfo() else { return nil }
            switch info.mailServer {
            case .configured: return .other
            case .probablyNotConfigured: return .mailNotConfigured
            default: return nil
            }
        }
        let probe = HTTPRequest(
            method: .post, path: "/send_selected/\(bookID)",
            body: .form([FormField("book_format", "epub"), FormField("convert", "0")]),
            expects: .json, headers: Self.xhrHeaders
        )
        guard let response = try? await session.send(probe),
              let answer = try? EReaderSendParser().parseSendResponse(response.body),
              case .refused(let probeMessage) = answer
        else { return nil }
        return probeMessage == message ? .mailNotConfigured : .other
    }

    /// The server's task list as this account sees it (`GET /ajax/emailstat`).
    public func serverTasks() async throws -> [ServerTask] {
        if usesJSONAPI { return try await apiServerTasks() }
        let response = try await session.send(HTTPRequest(path: "/ajax/emailstat", expects: .json))
        return try EReaderSendParser().parseTasks(response.body)
    }
}

/// Parsers for the send pages and answers; pure, fixture-tested.
public struct EReaderSendParser: Sendable {
    public init() {}

    public func parseBookPage(_ html: String, bookID: Int) throws -> EReaderSendPage {
        let document = try Self.document(html)
        var options: [EReaderSendOption] = []
        // CWA 4: a dialog with a format menu (`<option value="Epub" data-convert="0">`).
        for option in (try? document.select("select#format_selection option").array()) ?? [] {
            let value = (try? option.attr("value")) ?? ""
            guard !value.isEmpty else { continue }
            let convert = Int((try? option.attr("data-convert")) ?? "") ?? 0
            options.append(EReaderSendOption(format: value, convert: convert, label: Self.text(option)))
        }
        // CWA 4 and NextGen, for an account that may not send to other addresses: no dialog, one
        // button that sends the first format at once.
        let direct = try? document.select("#sendToEReaderBtn[data-direct-send]").first()
        if options.isEmpty, let direct, let format = try? direct.attr("data-book-format"), !format.isEmpty {
            options.append(EReaderSendOption(format: format, convert: Int((try? direct.attr("data-convert")) ?? "") ?? 0,
                                             label: (try? direct.attr("title")) ?? ""))
        }
        // Calibre-Web: buttons or menu items with `data-href="/send/<id>/<format>/<convert>"`.
        if options.isEmpty {
            for link in (try? document.select("[data-href*=/send/]").array()) ?? [] {
                let href = (try? link.attr("data-href")) ?? ""
                let parts = href.split(separator: "/").map(String.init)
                guard let sendIndex = parts.lastIndex(of: "send"), parts.count >= sendIndex + 4,
                      Int(parts[sendIndex + 1]) == bookID, let convert = Int(parts[sendIndex + 3]) else { continue }
                options.append(EReaderSendOption(format: parts[sendIndex + 2], convert: convert, label: Self.text(link)))
            }
        }
        var addresses = ((try? document.select("#emailSelectForm input[name=selected_emails]").array()) ?? [])
            .compactMap { try? $0.attr("value") }
            .filter { !$0.isEmpty }
        if addresses.isEmpty, let direct {
            addresses = ((try? direct.attr("data-selected-emails")) ?? "").split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        var seen = Set<EReaderSendOption>()
        return EReaderSendPage(options: options.filter { seen.insert($0).inserted }, addresses: addresses)
    }

    public func parseProfile(_ html: String) throws -> AccountSendSettings {
        let document = try Self.document(html)
        guard let mail = try? document.select("input[name=kindle_mail]").first() else {
            throw CWAError.unsupportedServer("profile page without the e-reader address field")
        }
        let addresses = ((try? mail.attr("value")) ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let kobo: KoboSyncMode
        if let box = try? document.select("input[name=kobo_only_shelves_sync]").first() {
            kobo = box.hasAttr("checked") ? .selectedShelves : .wholeLibrary
        } else {
            kobo = .unavailable
        }
        return AccountSendSettings(ereaderAddresses: addresses, kobo: kobo)
    }

    public func parseSendResponse(_ data: Data) throws -> EReaderSendResponse {
        struct Message: Decodable {
            var type: String
            var message: String
        }
        let messages: [Message]
        do {
            // Calibre-Web answers some refusals (no mail server) with one message outside a list.
            if let single = try? JSONDecoder().decode(Message.self, from: data) {
                messages = [single]
            } else {
                messages = try JSONDecoder().decode([Message].self, from: data)
            }
        } catch {
            throw CWAError.decoding("send answer: \(error)")
        }
        guard let first = messages.first else {
            throw CWAError.unsupportedServer("send answered with no message")
        }
        if let refusal = messages.first(where: { $0.type != "success" }) {
            return .refused(refusal.message)
        }
        return .queued(first.message)
    }

    public func parseTasks(_ data: Data) throws -> [ServerTask] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw CWAError.decoding("task list is not a JSON list")
        }
        return list.compactMap { entry in
            guard let id = entry["task_id"] as? String else { return nil }
            let html = entry["taskMessage"] as? String ?? ""
            var message = html
            var bookID: Int?
            if let fragment = try? SwiftSoup.parseBodyFragment(html) {
                message = (try? fragment.text()) ?? html
                if let href = try? fragment.select("a[href*=/book/]").first()?.attr("href"),
                   let last = href.split(separator: "/").last {
                    bookID = Int(last)
                }
            }
            let stat = (entry["stat"] as? Int) ?? Int(entry["stat"] as? String ?? "") ?? -1
            let error = (entry["error"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return ServerTask(
                id: id, user: entry["user"] as? String ?? "", message: message, bookID: bookID,
                state: Self.state(stat), error: error, startTime: entry["starttime"] as? String,
                progress: (entry["progress"] as? String).flatMap(Self.percent),
                runtime: (entry["runtime"] as? String).map { $0.trimmingCharacters(in: .whitespaces) }
            )
        }
    }

    /// "45 %" → 0.45.
    static func percent(_ text: String) -> Double? {
        Double(text.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)).map { min(max($0 / 100, 0), 1) }
    }

    /// Calibre-Web's task states: 0 waiting, 1 failed, 2 started, 3 finished, 4 ending, 5 cancelled.
    static func state(_ stat: Int) -> ServerTask.State {
        switch stat {
        case 0: .waiting
        case 1: .failed
        case 3: .finished
        case 5: .cancelled
        default: .running
        }
    }

    private static func document(_ html: String) throws -> Document {
        do {
            return try SwiftSoup.parse(html)
        } catch {
            throw CWAError.decoding("HTML: \(error)")
        }
    }

    private static func text(_ element: Element) -> String {
        ((try? element.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
