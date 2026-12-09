import Foundation

/// Splits the joined strings `/ajax/listbooks` returns.
public enum ListSplitting {
    /// Splits an author string joined with `" & "`.
    public static func splitAuthors(_ text: String) -> [String] {
        text.components(separatedBy: " & ")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Splits a tag, publisher or language list joined with `","` (no space).
    ///
    /// Calibre strips surrounding whitespace from every item, so an item never starts with a
    /// space. A piece that does start with one is therefore the continuation of an item that
    /// contained `", "` ("Holmes, Sherlock"), and is glued back onto the previous piece. An item
    /// containing a comma *without* a following space cannot be recovered; the per-book
    /// `/ajax/book` data carries exact tag lists for that case.
    public static func splitCalibreList(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var items: [String] = []
        for piece in text.split(separator: ",", omittingEmptySubsequences: false) {
            if piece.first == " ", let last = items.popLast() {
                items.append(last + "," + piece)
            } else {
                items.append(String(piece))
            }
        }
        return items.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}
