import Foundation

/// Text that has been through `DiagnosticsRedactor`. Its initialiser is private to this file, so
/// every piece of runtime text in a diagnostics export provably passed the redactor: the export's
/// model (`DiagnosticsReport`) holds free text only as `Scrubbed`.
struct Scrubbed: Encodable, Equatable, Sendable, CustomStringConvertible {
    let text: String

    fileprivate init(_ text: String) {
        self.text = text
    }

    /// Fixed text written by the app itself (never user or server content).
    static func constant(_ text: StaticString) -> Scrubbed {
        Scrubbed("\(text)")
    }

    var description: String { text }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }
}

/// Removes everything identifying from text that goes into a diagnostics export. Pure (no I/O) and
/// deterministic: the same host gets the same placeholder throughout one export.
///
/// What it replaces:
/// - **Known secrets** (username, password, tokens, cookie and header values, e-mail addresses
///   the app knows) → `‹secret›`, case-insensitively, wherever they occur.
/// - **Known user text** (titles, file names, shelf or tag names the caller has at hand) → `‹text›`.
/// - **Host names and IP addresses** → `host-1`, `host-2`, … in order of first appearance; the
///   profile's addresses are registered first, so `host-1` is the first address.
/// - E-mail addresses, URLs (scheme and port kept), file-system paths, query strings,
///   `key=value` credentials, UUIDs and long token-like strings.
/// - **Quoted text** (“…”, "…", ‘…’, '…'): the app and the server quote titles, names and
///   queries in messages, so whatever is quoted is dropped.
///
/// Secrets shorter than `minimumSecretLength` are not searched for (a one-letter password would
/// otherwise erase that letter everywhere); they still never enter an export, because the export
/// has no field for them.
struct DiagnosticsRedactor: Sendable {
    static let minimumSecretLength = 3

    private(set) var hostPlaceholders: [String: String] = [:]
    private var secrets: [String] = []
    private var userText = PhraseMatcher()

    init(hosts: [String] = [], secrets: [String] = [], userText: [String] = []) {
        for host in hosts { _ = placeholder(forHost: host) }
        addSecrets(secrets)
        addUserText(userText)
    }

    /// Strings that must never appear (credentials, tokens, header values, e-mail addresses).
    mutating func addSecrets(_ values: [String]) {
        secrets = Self.merged(secrets, values)
    }

    /// Strings that identify the user's library (titles, authors, series, file names, queries),
    /// matched as whole words, case-insensitively. Thousands are fine: the matcher looks up each
    /// word of a text instead of searching the text for every phrase.
    mutating func addUserText(_ values: [String]) {
        for value in values { userText.add(value) }
    }

    /// Longest first, so a secret containing another is replaced whole.
    private static func merged(_ existing: [String], _ values: [String]) -> [String] {
        let cleaned = values
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= minimumSecretLength }
        return Array(Set(existing + cleaned)).sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }
    }

    /// The stable placeholder for a host name or IP address ("host-1").
    mutating func placeholder(forHost raw: String) -> Scrubbed {
        let host = Self.normalisedHost(raw)
        guard !host.isEmpty else { return Scrubbed("‹none›") }
        if hostPlaceholders.values.contains(host) { return Scrubbed(host) }
        if let known = hostPlaceholders[host] { return Scrubbed(known) }
        let name = "host-\(hostPlaceholders.count + 1)"
        hostPlaceholders[host] = name
        return Scrubbed(name)
    }

    private static func normalisedHost(_ raw: String) -> String {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host.hasSuffix(".") { host.removeLast() }
        return host
    }

    /// Redacts free text (an error message, a log argument, a server's answer).
    mutating func redact(_ text: String) -> Scrubbed {
        Scrubbed(scrub(text))
    }

    /// Redacts optional free text.
    mutating func redact(_ text: String?) -> Scrubbed? {
        text.map { redact($0) }
    }

    /// A log line: the app's own prefix (time, level, category: no runtime content) and a message.
    mutating func logLine(prefix: String, message: String) -> Scrubbed {
        Scrubbed(prefix + scrub(message))
    }

    private mutating func scrub(_ input: String) -> String {
        var text = input
        for secret in secrets {
            text = text.replacingOccurrences(of: secret, with: "‹secret›", options: [.caseInsensitive])
        }
        text = userText.replace(in: text, with: "‹text›")
        // Known hosts (any case) before the patterns, so they keep their registered numbers.
        for (host, name) in hostPlaceholders.sorted(by: { $0.key.count > $1.key.count }) {
            text = text.replacingOccurrences(of: host, with: name, options: [.caseInsensitive])
        }
        text = Self.replace(Self.email, in: text) { _ in "‹email›" }
        text = Self.replace(Self.credential, in: text) { match in "\(match[1])=‹secret›" }
        text = replaceURLs(in: text)
        text = Self.replace(Self.filePath, in: text) { _ in "‹path›" }
        text = Self.replace(Self.query, in: text) { _ in "?‹query›" }
        text = Self.replace(Self.quoted, in: text) { match in "\(match[1])‹quoted›" }
        text = Self.replace(Self.uuid, in: text) { _ in "‹uuid›" }
        text = Self.replace(Self.token, in: text) { _ in "‹token›" }
        text = replaceIPs(in: text)
        text = replaceHostNames(in: text)
        return text
    }

    // MARK: - Patterns

    private static func regex(_ pattern: String, caseInsensitive: Bool = true) -> NSRegularExpression {
        // The patterns are constants; a typo is a programming error caught by the tests.
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
    }

    private static let email = regex(#"[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}"#)
    private static let credential = regex(
        #"\b(password|passwd|pwd|token|auth_token|access_token|api[_-]?key|secret|cookie|session|csrf_token|authorization|remember_token)\s*[=:]\s*("[^"]*"|'[^']*'|[^\s,;&]+)"#
    )
    private static let url = regex(#"\b([a-z][a-z0-9+.\-]*)://(\[[0-9a-f:.]+\]|[^\s/:?#'"“”‘’<>\]]+)(:\d{1,5})?([^\s'"“”‘’<>]*)"#)
    private static let filePath = regex(
        #"(?:file:/+|(?<![\w.])/(?:Users|private|var|tmp|Library|System|Applications|Volumes|home|root|opt|dev)/)[^\s'"“”‘’<>,;]*"#
    )
    private static let query = regex(#"\?[^\s'"“”‘’<>]+"#)
    private static let quoted = regex(#"(^|[\s(\[:=,])(?:“[^”\n]*”|"[^"\n]*"|‘[^’\n]*’|'[^'\n]*')"#)
    private static let uuid = regex(#"\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b"#)
    private static let token = regex(#"\b(?=[A-Za-z0-9_\-]*\d)(?=[A-Za-z0-9_\-]*[A-Za-z])[A-Za-z0-9_\-]{24,}\b"#, caseInsensitive: false)
    private static let ipv4 = regex(#"(?<![\d.])(?:\d{1,3}\.){3}\d{1,3}(?![\d.])"#)
    private static let ipv6 = regex(#"(?<![0-9a-f:])\[?(?:[0-9a-f]{0,4}:){2,7}[0-9a-f]{0,4}\]?(?![0-9a-f:])"#)
    /// Lower-case dotted names with an alphabetic last label: host names as people type them.
    /// Mixed-case names (`CWAClient.CWAError`) are code, not hosts, and are kept.
    private static let hostName = regex(#"(?<![\w.\-])(?:[a-z0-9](?:[a-z0-9\-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9\-]{0,61}[a-z0-9](?![\w\-]|\.\w)"#, caseInsensitive: false)

    /// Dotted names that are file names or the app's own identifiers, not hosts.
    private static let notHostSuffixes: Set<String> = [
        "epub", "kepub", "pdf", "mobi", "azw", "azw3", "cbz", "cbr", "fb2", "txt", "rtf", "docx", "zip",
        "json", "plist", "sqlite", "db", "jpg", "jpeg", "png", "webp", "gif", "heic", "svg", "html", "xhtml",
        "xml", "css", "js", "swift", "log", "ips", "tmp",
    ]
    private static let notHostPrefixes = ["com.apple.", "com.jackabee.", "group.com.jackabee."]

    private static func replace(_ expression: NSRegularExpression, in text: String,
                                with make: ([String]) -> String) -> String {
        let source = text as NSString
        let matches = expression.matches(in: text, range: NSRange(location: 0, length: source.length))
        guard !matches.isEmpty else { return text }
        var result = ""
        var cursor = 0
        for match in matches {
            result += source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let groups = (0..<match.numberOfRanges).map { index -> String in
                let range = match.range(at: index)
                return range.location == NSNotFound ? "" : source.substring(with: range)
            }
            result += make(groups)
            cursor = match.range.location + match.range.length
        }
        result += source.substring(from: cursor)
        return result
    }

    private mutating func replaceURLs(in text: String) -> String {
        var redactor = self
        let result = Self.replace(Self.url, in: text) { groups in
            let scheme = groups[1].lowercased()
            let host = redactor.placeholder(forHost: groups[2]).text
            let port = groups[3]
            let rest = groups[4]
            return "\(scheme)://\(host)\(port)\(rest.isEmpty || rest == "/" ? rest : "/‹path›")"
        }
        self = redactor
        return result
    }

    private mutating func replaceIPs(in text: String) -> String {
        var redactor = self
        var result = Self.replace(Self.ipv4, in: text) { groups in
            let parts = groups[0].split(separator: ".").compactMap { Int($0) }
            guard parts.count == 4, parts.allSatisfy({ $0 <= 255 }) else { return groups[0] }
            return redactor.placeholder(forHost: groups[0]).text
        }
        result = Self.replace(Self.ipv6, in: result) { groups in
            let candidate = groups[0]
            let bare = candidate.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            let groupCount = bare.split(separator: ":", omittingEmptySubsequences: false).count
            // Times ("12:30:45") are not addresses: require "::", a hex letter or many groups.
            let looksLikeAddress = bare.contains("::") || groupCount >= 5
                || bare.rangeOfCharacter(from: CharacterSet(charactersIn: "abcdefABCDEF")) != nil
            guard looksLikeAddress, bare.count >= 3 else { return candidate }
            return redactor.placeholder(forHost: bare).text
        }
        self = redactor
        return result
    }

    private mutating func replaceHostNames(in text: String) -> String {
        var redactor = self
        let result = Self.replace(Self.hostName, in: text) { groups in
            let name = groups[0]
            if Self.notHostPrefixes.contains(where: name.hasPrefix) { return name }
            if let last = name.split(separator: ".").last, Self.notHostSuffixes.contains(String(last)) { return name }
            // Already a placeholder ("host-1") or a redaction mark.
            if name.hasPrefix("host-") { return name }
            return redactor.placeholder(forHost: name).text
        }
        self = redactor
        return result
    }
}

/// Finds known phrases (titles, names) in text as whole words, case-insensitively. Phrases are
/// kept in a trie of lower-cased words, so a text is matched in one pass over its words however
/// many phrases there are (many titles start with "The").
struct PhraseMatcher: Sendable {
    private final class Node: @unchecked Sendable {
        var next: [String: Node] = [:]
        var isEnd = false

        func copy() -> Node {
            let node = Node()
            node.isEnd = isEnd
            node.next = next.mapValues { $0.copy() }
            return node
        }
    }

    /// Built once by `add` before any matching; never mutated while shared.
    private var root = Node()
    private(set) var isEmpty = true

    mutating func add(_ raw: String) {
        let words = Self.words(in: raw).map { $0.word }
        guard raw.trimmingCharacters(in: CharacterSet.alphanumerics.inverted).count >= DiagnosticsRedactor.minimumSecretLength,
              !words.isEmpty else { return }
        if !isKnownUniquelyReferenced(&root) { root = root.copy() }
        var node = root
        for word in words {
            if let child = node.next[word] {
                node = child
            } else {
                let child = Node()
                node.next[word] = child
                node = child
            }
        }
        node.isEnd = true
        isEmpty = false
    }

    func replace(in text: String, with mark: String) -> String {
        guard !isEmpty else { return text }
        let words = Self.words(in: text)
        guard !words.isEmpty else { return text }
        var result = ""
        var cursor = text.startIndex
        var index = 0
        while index < words.count {
            var node = root
            var matchEnd: Int?
            var probe = index
            while probe < words.count, let child = node.next[words[probe].word] {
                node = child
                if node.isEnd { matchEnd = probe }
                probe += 1
            }
            if let last = matchEnd {
                result += text[cursor..<words[index].range.lowerBound]
                result += mark
                cursor = words[last].range.upperBound
                index = last + 1
            } else {
                index += 1
            }
        }
        result += text[cursor...]
        return result
    }

    /// Runs of letters and digits, lower-cased, with their ranges in `text`.
    private static func words(in text: String) -> [(word: String, range: Range<String.Index>)] {
        var words: [(String, Range<String.Index>)] = []
        var start: String.Index?
        var index = text.startIndex
        while index < text.endIndex {
            let isWord = text[index].isLetter || text[index].isNumber
            if isWord, start == nil { start = index }
            if !isWord, let begin = start {
                words.append((text[begin..<index].lowercased(), begin..<index))
                start = nil
            }
            index = text.index(after: index)
        }
        if let begin = start { words.append((text[begin...].lowercased(), begin..<text.endIndex)) }
        return words
    }
}
