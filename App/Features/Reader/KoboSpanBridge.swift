import Foundation

/// JavaScript run in the reader's current chapter to find the Kobo sentence span (`<span
/// class="koboSpan" id="kobo.12.3">`, added by kepubify) at the top of the visible page. Kobo
/// readers record exactly that span as their position, so both devices name the same sentence.
enum KoboSpanBridge {
    /// The id of the span the reader should record for the visible page: `preferred` when it is
    /// still on screen (so a position received from the Kobo is not moved to the first sentence
    /// of the page and sent back), otherwise the first span with a visible box in document
    /// order. `null` when the chapter has no Kobo spans (a plain EPUB) or none is visible.
    static func visibleSpanScript(preferred: String?) -> String {
        let preferredLiteral = preferred.map(jsString) ?? "null"
        return """
        (function(preferred) {
          var w = window.innerWidth, h = window.innerHeight;
          function visible(el) {
            var rects = el.getClientRects();
            for (var i = 0; i < rects.length; i++) {
              var r = rects[i];
              if ((r.width > 0 || r.height > 0) && r.right > 0 && r.left < w && r.bottom > 0 && r.top < h) { return true; }
            }
            return false;
          }
          if (preferred) {
            var p = document.getElementById(preferred);
            if (p && visible(p)) { return preferred; }
          }
          var spans = document.querySelectorAll('span.koboSpan[id^="kobo."]');
          if (spans.length === 0) { return null; }
          for (var j = 0; j < spans.length; j++) {
            if (visible(spans[j])) { return spans[j].id; }
          }
          return null;
        })(\(preferredLiteral))
        """
    }

    /// Whether the chapter contains Kobo spans at all.
    static let hasSpansScript = "document.querySelector('span.koboSpan[id^=\"kobo.\"]') !== null"

    /// A JavaScript string literal (JSON quoting is valid JavaScript).
    static func jsString(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
              let array = String(data: data, encoding: .utf8) else { return "null" }
        return String(array.dropFirst().dropLast())
    }
}
