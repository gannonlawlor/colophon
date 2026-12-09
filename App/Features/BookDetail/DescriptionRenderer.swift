import Foundation
import SwiftSoup
import SwiftUI

/// Renders a book description (HTML as CWA stores it) into attributed text for `Text`.
///
/// Safe by construction: the HTML is parsed into a tree (SwiftSoup) and only text is copied
/// out, with a small set of styles. Nothing is fetched or executed: no web view, no images,
/// no scripts or styles (their content is dropped), and links are kept only for http(s) URLs.
/// Unknown elements contribute their text. Input size and nesting depth are capped.
enum DescriptionRenderer {
    /// Longer input is cut before parsing.
    static let maximumInputLength = 200_000
    /// Deeper nesting is flattened to text.
    static let maximumDepth = 64

    static func render(_ html: String) -> AttributedString {
        let input = String(html.prefix(maximumInputLength))
        guard input.contains("<") || input.contains("&") else {
            return plain(input)
        }
        guard let document = try? SwiftSoup.parseBodyFragment(input), let body = document.body() else {
            // SwiftSoup refuses some pathological input (e.g. thousands of nested elements).
            // Never show raw markup: strip tags and decode the common entities instead.
            return plain(strippingTags(input))
        }
        var builder = Builder()
        builder.walk(body, style: Style(), depth: 0)
        return builder.finish()
    }

    /// Plain text (no markup): newlines are kept as paragraph breaks, other runs of
    /// whitespace collapse to one space.
    private static func plain(_ text: String) -> AttributedString {
        let paragraphs = text.components(separatedBy: .newlines)
            .map { $0.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }
            .filter { !$0.isEmpty }
        return AttributedString(paragraphs.joined(separator: "\n\n"))
    }

    /// Last-resort tag removal for input the parser rejects. Script and style bodies are
    /// removed with their tags; `&amp;` is decoded last so `&amp;lt;` stays literal.
    static func strippingTags(_ html: String) -> String {
        var text = html.replacingOccurrences(
            of: "(?s)<(script|style)\\b[^>]*>.*?</\\1\\s*>", with: " ",
            options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "<[^>]*>?", with: " ", options: .regularExpression)
        for (entity, character) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " "), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        return text
    }

    // MARK: - Tree walk

    private struct Style {
        var bold = false
        var italic = false
        var code = false
        var quote = false
        var heading = false
        var link: URL?
    }

    /// Elements whose content is never shown.
    private static let dropped: Set<String> = [
        "script", "style", "img", "picture", "source", "iframe", "frame", "frameset", "object", "embed", "applet",
        "video", "audio", "track", "svg", "math", "canvas", "head", "title", "meta", "link", "base", "noscript",
        "template", "form", "input", "button", "select", "option", "textarea", "map", "area", "param",
    ]
    private static let blocks: Set<String> = [
        "p", "div", "section", "article", "header", "footer", "aside", "main", "nav", "blockquote", "pre",
        "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "dl", "dt", "dd", "table", "tr", "figure", "figcaption", "address", "center",
    ]

    private struct Builder {
        var output = AttributedString()
        /// Line breaks owed before the next text (0, 1 or 2).
        var pendingBreaks = 0
        /// Whether the last appended character was whitespace (for collapsing).
        var lastWasSpace = true
        var listCounters: [Int?] = []

        mutating func walk(_ node: Node, style: Style, depth: Int) {
            for child in node.getChildNodes() {
                if let text = child as? TextNode {
                    append(text.getWholeText(), style: style)
                } else if let element = child as? Element {
                    visit(element, style: style, depth: depth + 1)
                }
                // Comments, doctype and data nodes are ignored.
            }
        }

        mutating func visit(_ element: Element, style: Style, depth: Int) {
            let tag = element.tagName().lowercased()
            if DescriptionRenderer.dropped.contains(tag) { return }
            if depth > DescriptionRenderer.maximumDepth {
                append((try? element.text()) ?? "", style: style)
                return
            }
            var style = style
            switch tag {
            case "br":
                requestBreak(1, force: true)
                return
            case "hr":
                requestBreak(2)
                return
            case "b", "strong":
                style.bold = true
            case "i", "em", "cite", "var", "dfn":
                style.italic = true
            case "code", "kbd", "samp", "tt", "pre":
                style.code = true
            case "blockquote", "q":
                style.quote = true
                style.italic = true
            case "h1", "h2", "h3", "h4", "h5", "h6":
                style.heading = true
            case "a":
                style.link = DescriptionRenderer.safeLink((try? element.attr("href")) ?? "")
            default:
                break
            }

            switch tag {
            case "ul":
                listCounters.append(nil)
                requestBreak(2)
                walk(element, style: style, depth: depth)
                listCounters.removeLast()
                requestBreak(2)
            case "ol":
                listCounters.append(0)
                requestBreak(2)
                walk(element, style: style, depth: depth)
                listCounters.removeLast()
                requestBreak(2)
            case "li":
                requestBreak(1)
                var bullet = "• "
                if let last = listCounters.last, let counter = last {
                    listCounters[listCounters.count - 1] = counter + 1
                    bullet = "\(counter + 1). "
                }
                let indent = String(repeating: "    ", count: max(0, listCounters.count - 1))
                appendRaw(indent + bullet, style: Style())
                walk(element, style: style, depth: depth)
                requestBreak(1)
            case "td", "th":
                walk(element, style: style, depth: depth)
                appendRaw(" ", style: style)
            default:
                let isBlock = DescriptionRenderer.blocks.contains(tag)
                if isBlock { requestBreak(2) }
                walk(element, style: style, depth: depth)
                if isBlock { requestBreak(2) }
            }
        }

        mutating func requestBreak(_ count: Int, force: Bool = false) {
            if force {
                pendingBreaks += count
                pendingBreaks = min(pendingBreaks, 2)
            } else {
                pendingBreaks = max(pendingBreaks, count)
            }
        }

        /// Appends text with HTML whitespace collapsing.
        mutating func append(_ raw: String, style: Style) {
            var collapsed = ""
            collapsed.reserveCapacity(raw.count)
            var previousSpace = false
            for character in raw {
                if character.isWhitespace {
                    if !previousSpace { collapsed.append(" ") }
                    previousSpace = true
                } else {
                    collapsed.append(character)
                    previousSpace = false
                }
            }
            guard !collapsed.isEmpty else { return }
            if collapsed == " " {
                if !lastWasSpace, pendingBreaks == 0, !output.characters.isEmpty { appendRaw(" ", style: style) }
                return
            }
            if pendingBreaks > 0 || lastWasSpace {
                collapsed = String(collapsed.drop(while: { $0 == " " }))
            }
            appendRaw(collapsed, style: style)
        }

        mutating func appendRaw(_ text: String, style: Style) {
            guard !text.isEmpty else { return }
            if pendingBreaks > 0 {
                if !output.characters.isEmpty {
                    trimTrailingSpaces()
                    output.append(AttributedString(String(repeating: "\n", count: pendingBreaks)))
                }
                pendingBreaks = 0
            }
            var piece = AttributedString(text)
            var intent: InlinePresentationIntent = []
            if style.bold || style.heading { intent.insert(.stronglyEmphasized) }
            if style.italic { intent.insert(.emphasized) }
            if style.code { intent.insert(.code) }
            if !intent.isEmpty { piece.inlinePresentationIntent = intent }
            if style.heading { piece.font = .headline }
            if style.quote { piece.foregroundColor = .secondary }
            if let link = style.link { piece.link = link }
            output.append(piece)
            lastWasSpace = text.last?.isWhitespace ?? false
        }

        mutating func trimTrailingSpaces() {
            while let last = output.characters.last, last == " " {
                output.characters.removeLast()
            }
        }

        mutating func finish() -> AttributedString {
            trimTrailingSpaces()
            while let first = output.characters.first, first.isWhitespace {
                output.characters.removeFirst()
            }
            return output
        }
    }

    /// The link target when it is an absolute http(s) URL with a host; otherwise `nil`
    /// (`javascript:`, `data:`, `file:`, relative and malformed links lose their link).
    static func safeLink(_ href: String) -> URL? {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(), !host.isEmpty
        else { return nil }
        return url
    }
}
