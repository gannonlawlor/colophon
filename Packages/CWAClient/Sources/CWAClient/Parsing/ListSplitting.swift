import Foundation

/// Splits the joined strings `/ajax/listbooks` returns.
public enum ListSplitting {
    /// Splits an author string joined with `" & "`.
    ///
    /// Each name goes through `authorName(_:)`, so "Du Bois| W. E. B." (as `/ajax/listbooks`
    /// sends it) becomes one author, "Du Bois, W. E. B.".
    public static func splitAuthors(_ text: String) -> [String] {
        text.components(separatedBy: " & ")
            .map { authorName($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// The display form of a stored author name.
    ///
    /// Calibre separates authors with `&` and keeps a comma *inside* a name as `|`
    /// ("Martin Luther King| Jr."). `/ajax/listbooks`, the OPDS feeds and the author list's
    /// `data-name` send the stored form; the HTML pages, the edit form, `/ajax/book` and the
    /// autocomplete route send the display form. CWA turns every `|` back into `,` on output and
    /// every `,` into `|` on input, so a name can never really contain `|` and the mapping is
    /// lossless. Names are always sent back with commas; the edit routes split on `&` only.
    public static func authorName(_ stored: String) -> String {
        stored.replacingOccurrences(of: "|", with: ",")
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
