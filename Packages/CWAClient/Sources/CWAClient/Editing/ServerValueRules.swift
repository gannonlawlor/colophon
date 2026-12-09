import Foundation
import SwiftSoup

/// How CWA 4.0.8 treats the values it is sent, as far as it can damage data (read in
/// `cps/editbooks.py`, verified against the test server; API_NOTES §5).
///
/// - Tag and language lists are split on every `,`: a tag containing a comma cannot be written
///   by any route, and re-sending one splits it.
/// - Author lists are split on `&`; a `,` inside a name is stored as `|` and shown as `,`.
/// - A value that matches an existing author, tag, series or publisher *case-insensitively* (SQL
///   `ilike`, so `_` and `%` in the sent value are wildcards) renames that existing value to the
///   sent spelling **on every book**.
/// - Descriptions pass through bleach: tags outside a fixed list become visible escaped text and
///   attributes outside a fixed list are dropped. The full form also HTML-unescapes the
///   description once before cleaning it.
public enum ServerValueRules {
    // MARK: - Separators

    /// Tags (and other comma-split values) that contain a comma.
    public static func commaValues(_ values: [String]) -> [String] {
        values.filter { $0.contains(",") }
    }

    /// Author names the server would split (they contain `&`).
    public static func ampersandValues(_ values: [String]) -> [String] {
        values.filter { $0.contains("&") }
    }

    // MARK: - Case-insensitive renames

    /// Existing values the server would rename (on every book) if `value` were sent as a value to
    /// add: those matching it case-insensitively as a SQL `LIKE` pattern but spelled differently.
    public static func renameVictims(of value: String, among existing: [String]) -> [String] {
        let pattern = value.trimmingCharacters(in: .whitespaces)
        guard !pattern.isEmpty else { return [] }
        return existing.filter { $0 != pattern && likeMatches(pattern: pattern, value: $0) }
    }

    /// SQLite `LIKE` semantics, case-insensitive (`ilike` lower-cases both sides): `%` matches any
    /// run of characters, `_` exactly one; there is no escape character.
    public static func likeMatches(pattern: String, value: String) -> Bool {
        let p = Array(pattern.lowercased())
        let v = Array(value.lowercased())
        // Classic wildcard matching with backtracking on the last `%`.
        var pi = 0, vi = 0
        var starP = -1, starV = 0
        while vi < v.count {
            if pi < p.count, p[pi] == "_" || (p[pi] != "%" && p[pi] == v[vi]) {
                pi += 1
                vi += 1
            } else if pi < p.count, p[pi] == "%" {
                starP = pi
                starV = vi
                pi += 1
            } else if starP >= 0 {
                pi = starP + 1
                starV += 1
                vi = starV
            } else {
                return false
            }
        }
        while pi < p.count, p[pi] == "%" { pi += 1 }
        return pi == p.count
    }

    // MARK: - Descriptions

    /// Tags bleach keeps (bleach 6 defaults plus CWA's additions in `clean_html.py`).
    public static let allowedDescriptionTags: Set<String> = [
        "a", "abbr", "acronym", "b", "blockquote", "code", "em", "i", "li", "ol", "strong", "ul",
        "p", "span", "div", "pre", "br", "h1", "h2", "h3", "h4", "h5", "h6",
    ]

    /// Problems the server's sanitiser would introduce if this description were saved through the
    /// full form (which re-saves the description even when it is unchanged): tags it would turn
    /// into visible text, attributes it would drop, and escaped markup in the text that the
    /// form's unescaping would turn into real markup. Empty when the round trip is safe.
    public static func descriptionHazards(_ html: String?) -> [String] {
        guard let html, html.contains("<") || html.contains("&") else { return [] }
        guard let document = try? SwiftSoup.parseBodyFragment(html), let body = document.body() else {
            return ["the description could not be parsed"]
        }
        var tags = Set<String>()
        var attributes = Set<String>()
        var escapedMarkup = false
        func visit(_ node: Node) {
            for child in node.getChildNodes() {
                if let text = child as? TextNode {
                    let raw = text.getWholeText()
                    if raw.range(of: "<[A-Za-z/!]", options: .regularExpression) != nil { escapedMarkup = true }
                } else if let element = child as? Element {
                    let name = element.tagName().lowercased()
                    if !allowedDescriptionTags.contains(name) {
                        tags.insert(name)
                    } else {
                        for attribute in element.getAttributes()?.asList() ?? [] {
                            let key = attribute.getKey().lowercased()
                            let allowed: Bool
                            switch (name, key) {
                            case ("a", "href"):
                                let value = attribute.getValue().trimmingCharacters(in: .whitespaces).lowercased()
                                allowed = value.hasPrefix("http://") || value.hasPrefix("https://") || value.hasPrefix("mailto:")
                            case ("a", "title"), ("abbr", "title"), ("acronym", "title"):
                                allowed = true
                            default:
                                allowed = false
                            }
                            if !allowed { attributes.insert("\(key) on <\(name)>") }
                        }
                    }
                    visit(element)
                }
            }
        }
        visit(body)
        var hazards: [String] = []
        if !tags.isEmpty {
            hazards.append("formatting the server shows as text (" + tags.sorted().map { "<\($0)>" }.joined(separator: ", ") + ")")
        }
        if !attributes.isEmpty {
            hazards.append("attributes the server removes (" + attributes.sorted().joined(separator: ", ") + ")")
        }
        if escapedMarkup {
            hazards.append("text that looks like markup, which the server would turn into formatting")
        }
        return hazards
    }

    /// A description reduced for comparing what was sent with what was stored: whitespace
    /// between and inside tags collapsed, `<br/>` spelled `<br>`. The sanitiser does not change
    /// anything else for HTML that has no hazards.
    public static func normalisedDescription(_ html: String?) -> String {
        guard var text = html?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return "" }
        text = text.replacingOccurrences(of: "<br\\s*/?>", with: "<br>", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: ">\\s+<", with: "><", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return text
    }
}

extension ServerValueRules {
    /// A description from outside the library (a metadata provider) as HTML the server keeps
    /// exactly as sent: HTML without hazards is kept; anything else is reduced to its text, split
    /// into paragraphs and escaped. `nil` when nothing readable is left.
    public static func safeDescriptionHTML(from text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        let looksLikeHTML = text.range(of: "<[A-Za-z/][^>]*>", options: .regularExpression) != nil
        if looksLikeHTML, descriptionHazards(text).isEmpty {
            return normalisedDescription(text)
        }
        let plain: String
        if looksLikeHTML {
            plain = paragraphText(ofHTML: text)
        } else {
            plain = text
        }
        let paragraphs = plain
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !paragraphs.isEmpty else { return nil }
        let html = paragraphs.map { "<p>\(escape($0))</p>" }.joined()
        // Escaped "<" inside text still reads as markup to the form's unescaping; drop such text.
        return descriptionHazards(html).isEmpty ? html : paragraphs.map { "<p>\(escape($0.replacingOccurrences(of: "<", with: "‹")))</p>" }.joined()
    }

    /// The text of an HTML fragment with a line break after each block element.
    static func paragraphText(ofHTML html: String) -> String {
        guard let document = try? SwiftSoup.parseBodyFragment(html), let body = document.body() else {
            return html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        }
        var out = ""
        let blocks: Set<String> = ["p", "div", "br", "li", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "tr"]
        func visit(_ node: Node) {
            for child in node.getChildNodes() {
                if let text = child as? TextNode {
                    out += text.getWholeText()
                } else if let element = child as? Element {
                    let name = element.tagName().lowercased()
                    if ["script", "style"].contains(name) { continue }
                    if blocks.contains(name) { out += "\n" }
                    visit(element)
                    if blocks.contains(name) { out += "\n" }
                }
            }
        }
        visit(body)
        return out
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
