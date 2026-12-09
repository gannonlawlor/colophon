import CWAClient
import Foundation
import SwiftSoup

/// Edits a book description as lightweight text instead of HTML, without ever losing formatting
/// the user did not touch.
///
/// The markup covers what descriptions usually contain and what the server's sanitiser keeps:
///
/// - paragraphs separated by a blank line (`<p>`); a single line break is `<br>`
/// - `**bold**` (`<b>`), `*italic*` (`<i>`), `[text](https://…)` (`<a href>`)
/// - `## Heading` (`<h2>`), `### Heading` (`<h3>`)
/// - `- item` lists (`<ul>`), `1. item` lists (`<ol>`), `> quote` (`<blockquote>`)
/// - a backslash escapes a markup character (`\*`)
///
/// A description is edited as markup only when converting it to markup and back reproduces the
/// stored HTML exactly (ignoring whitespace between tags). Anything else (other tags, attributes,
/// `<strong>` instead of `<b>`, nested lists) is edited as HTML source, so it survives as is.
enum DescriptionMarkup {
    /// The markup for `html`, or `nil` when the round trip would change it.
    static func markup(fromHTML html: String?) -> String? {
        let trimmed = html?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty { return "" }
        guard let markup = try? convert(trimmed) else { return nil }
        let back = self.html(fromMarkup: markup)
        guard ServerValueRules.normalisedDescription(back) == ServerValueRules.normalisedDescription(trimmed) else { return nil }
        return markup
    }

    /// The HTML for `markup`; `nil` for empty text (no description).
    static func html(fromMarkup markup: String) -> String? {
        let text = markup.replacingOccurrences(of: "\r\n", with: "\n")
        let blocks = text.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .newlines) }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !blocks.isEmpty else { return nil }
        return blocks.map(block).joined()
    }

    // MARK: - Markup → HTML

    private static func block(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        if lines.count == 1, text.hasPrefix("### ") { return "<h3>\(inline(String(text.dropFirst(4))))</h3>" }
        if lines.count == 1, text.hasPrefix("## ") { return "<h2>\(inline(String(text.dropFirst(3))))</h2>" }
        if lines.allSatisfy({ $0.hasPrefix("- ") }) {
            return "<ul>" + lines.map { "<li>\(inline(String($0.dropFirst(2))))</li>" }.joined() + "</ul>"
        }
        if lines.allSatisfy({ orderedItem($0) != nil }) {
            return "<ol>" + lines.compactMap(orderedItem).map { "<li>\(inline($0))</li>" }.joined() + "</ol>"
        }
        if lines.allSatisfy({ $0.hasPrefix("> ") || $0 == ">" }) {
            return "<blockquote>" + lines.map { inline(String($0.dropFirst(min(2, $0.count)))) }.joined(separator: "<br>") + "</blockquote>"
        }
        return "<p>" + lines.map(inline).joined(separator: "<br>") + "</p>"
    }

    private static func orderedItem(_ line: String) -> String? {
        guard let dot = line.firstIndex(of: "."), line[line.startIndex..<dot].allSatisfy(\.isNumber),
              dot > line.startIndex, line[line.index(after: dot)...].hasPrefix(" ") else { return nil }
        return String(line[line.index(dot, offsetBy: 2)...])
    }

    /// Inline markup to HTML: escapes, then bold, italic and links.
    static func inline(_ text: String) -> String {
        var out = ""
        var index = text.startIndex
        var bold = false
        var italic = false
        while index < text.endIndex {
            let character = text[index]
            let rest = text[index...]
            if character == "\\", text.index(after: index) < text.endIndex {
                out += escape(String(text[text.index(after: index)]))
                index = text.index(index, offsetBy: 2)
                continue
            }
            if rest.hasPrefix("**") {
                out += bold ? "</b>" : "<b>"
                bold.toggle()
                index = text.index(index, offsetBy: 2)
                continue
            }
            if character == "*" {
                out += italic ? "</i>" : "<i>"
                italic.toggle()
                index = text.index(after: index)
                continue
            }
            if character == "[", let link = link(in: rest) {
                out += "<a href=\"\(escapeAttribute(link.url))\">\(inline(link.text))</a>"
                index = text.index(index, offsetBy: link.length)
                continue
            }
            out += escape(String(character))
            index = text.index(after: index)
        }
        if italic { out += "</i>" }
        if bold { out += "</b>" }
        return out
    }

    private static func link(in text: Substring) -> (text: String, url: String, length: Int)? {
        guard let close = text.firstIndex(of: "]"), text[text.index(after: close)...].hasPrefix("("),
              let end = text[close...].firstIndex(of: ")") else { return nil }
        let label = String(text[text.index(after: text.startIndex)..<close])
        let url = String(text[text.index(close, offsetBy: 2)..<end])
        guard !url.isEmpty, !url.contains(" ") else { return nil }
        return (label, url, text.distance(from: text.startIndex, to: end) + 1)
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func escapeAttribute(_ text: String) -> String {
        escape(text).replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: - HTML → markup

    private struct Unsupported: Error {}

    private static func convert(_ html: String) throws -> String {
        let body = try SwiftSoup.parseBodyFragment(html).body()
        guard let body else { throw Unsupported() }
        var blocks: [String] = []
        for node in body.getChildNodes() {
            if let text = node as? TextNode {
                guard text.text().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Unsupported() }
                continue
            }
            guard let element = node as? Element, element.getAttributes()?.size() ?? 0 == 0 else { throw Unsupported() }
            switch element.tagName() {
            case "p": blocks.append(try inlineMarkup(element.getChildNodes(), lineBreaks: true))
            case "h2": blocks.append("## " + (try inlineMarkup(element.getChildNodes(), lineBreaks: false)))
            case "h3": blocks.append("### " + (try inlineMarkup(element.getChildNodes(), lineBreaks: false)))
            case "ul", "ol":
                var items: [String] = []
                for child in element.getChildNodes() {
                    if let text = child as? TextNode, text.text().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                    guard let item = child as? Element, item.tagName() == "li", item.getAttributes()?.size() ?? 0 == 0 else { throw Unsupported() }
                    let content = try inlineMarkup(item.getChildNodes(), lineBreaks: false)
                    items.append(element.tagName() == "ul" ? "- \(content)" : "\(items.count + 1). \(content)")
                }
                guard !items.isEmpty else { throw Unsupported() }
                blocks.append(items.joined(separator: "\n"))
            case "blockquote":
                let content = try inlineMarkup(element.getChildNodes(), lineBreaks: true)
                blocks.append(content.components(separatedBy: "\n").map { "> \($0)" }.joined(separator: "\n"))
            default:
                throw Unsupported()
            }
        }
        return blocks.joined(separator: "\n\n")
    }

    private static func inlineMarkup(_ nodes: [Node], lineBreaks: Bool) throws -> String {
        var out = ""
        for node in nodes {
            if let text = node as? TextNode {
                out += escapeMarkup(text.getWholeText())
                continue
            }
            guard let element = node as? Element else { throw Unsupported() }
            switch element.tagName() {
            case "b" where element.getAttributes()?.size() ?? 0 == 0:
                out += "**" + (try inlineMarkup(element.getChildNodes(), lineBreaks: false)) + "**"
            case "i" where element.getAttributes()?.size() ?? 0 == 0:
                out += "*" + (try inlineMarkup(element.getChildNodes(), lineBreaks: false)) + "*"
            case "br" where lineBreaks:
                out += "\n"
            case "a":
                guard let attributes = element.getAttributes(), attributes.size() == 1, attributes.hasKey(key: "href") else { throw Unsupported() }
                out += "[" + (try inlineMarkup(element.getChildNodes(), lineBreaks: false)) + "](" + (try element.attr("href")) + ")"
            default:
                throw Unsupported()
            }
        }
        return out
    }

    /// Escapes characters that would read as markup, and collapses source whitespace.
    private static func escapeMarkup(_ text: String) -> String {
        var out = ""
        for character in text.replacingOccurrences(of: "\n", with: " ") {
            if "\\*[]".contains(character) { out.append("\\") }
            out.append(character)
        }
        return out
    }
}
