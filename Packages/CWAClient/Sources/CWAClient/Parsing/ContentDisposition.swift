import Foundation

/// Reads the file name from a `Content-Disposition` header (RFC 6266), as Werkzeug's `send_file`
/// writes it: `attachment; filename=Pride.epub` or, for non-ASCII names,
/// `attachment; filename=Pride.epub; filename*=UTF-8''Pr%C3%AEde.epub`.
enum ContentDisposition {
    static func filename(_ header: String) -> String? {
        var plain: String?
        var extended: String?
        for part in header.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2 else { continue }
            switch pair[0].lowercased() {
            case "filename*":
                // charset'language'percent-encoded
                let pieces = pair[1].split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
                if pieces.count == 3 { extended = String(pieces[2]).removingPercentEncoding }
            case "filename":
                var value = pair[1]
                if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                    value = String(value.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"")
                }
                plain = value
            default:
                continue
            }
        }
        return (extended ?? plain).flatMap(sanitised)
    }

    /// Only the last path component, without control characters, and short enough for the file
    /// system; `nil` when nothing is left.
    static func sanitised(_ name: String) -> String? {
        let last = name.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        let cleaned = String(last.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.map(Character.init))
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty || cleaned == "." || cleaned == ".." ? nil : capped(cleaned)
    }

    /// APFS allows 255 bytes of UTF-8 per file name: a 120-character Chinese title is 360. Cuts the
    /// name before its extension, at a whole character, to at most `maxBytes`.
    static func capped(_ name: String, maxBytes: Int = 200) -> String {
        guard name.utf8.count > maxBytes else { return name }
        let dot = name.lastIndex(of: ".")
        let ext = dot.map { String(name[$0...]) } ?? ""
        let keepsExtension = !ext.isEmpty && ext.utf8.count <= 16
        var base = keepsExtension ? String(name[..<dot!]) : name
        let budget = maxBytes - (keepsExtension ? ext.utf8.count : 0)
        while base.utf8.count > budget { base.removeLast() }
        base = base.trimmingCharacters(in: .whitespaces)
        return base + (keepsExtension ? ext : "")
    }
}
