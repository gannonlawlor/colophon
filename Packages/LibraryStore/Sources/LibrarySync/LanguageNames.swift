import Foundation

/// Language names in the account's locale.
///
/// CWA lists and accepts language names only in the signed-in account's locale ("Englisch" for a
/// German account, "anglais" for a French one); writes match them without regard to case
/// (API_NOTES §14). The names here come from the system's language names for that locale, which
/// agree with CWA's for most languages but not all ("Latein" where CWA says "Lateinisch"): they
/// are suggestions only. Every name is confirmed with the server before it is written
/// (`BookEditor.checkLanguages`), so a name the server does not know is refused, never sent.
public enum LanguageNames {
    /// Languages offered in pickers before the library has any (ISO 639-1, or 639-3 when there is none).
    public static let commonCodes = ["en", "fr", "de", "es", "it", "pt", "nl", "ru", "ja", "zh", "la", "grc",
                                     "sv", "da", "no", "fi", "pl", "cs"]

    /// ISO 639-2 bibliographic codes that the system knows by their terminology code.
    static let bibliographic = ["ger": "deu", "fre": "fra", "dut": "nld", "chi": "zho", "cze": "ces", "gre": "ell",
                                "per": "fas", "rum": "ron", "arm": "hye", "baq": "eus", "bur": "mya", "geo": "kat",
                                "ice": "isl", "mac": "mkd", "mao": "mri", "may": "msa", "slo": "slk", "tib": "bod",
                                "wel": "cym", "alb": "sqi"]

    /// The language code in `raw` ("en", "eng", "en-GB", "fre"), or `nil` when it is not a code.
    public static func code(in raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        let code = text.replacingOccurrences(of: "_", with: "-").split(separator: "-").first.map(String.init) ?? text
        guard (2...3).contains(code.count), code.allSatisfy(\.isLetter), code.allSatisfy(\.isASCII) else { return nil }
        let lowered = code.lowercased()
        return bibliographic[lowered] ?? lowered
    }

    /// The name of `code` in `locale` (a CWA locale such as "de" or "pt_BR"); `nil` when unknown.
    public static func name(forCode code: String, locale: String) -> String? {
        let fixed = bibliographic[code.lowercased()] ?? code.lowercased()
        guard let name = Locale(identifier: locale).localizedString(forLanguageCode: fixed),
              name.lowercased() != fixed
        else { return nil }
        return name
    }

    /// The code of a language name in `locale` or in English ("English", "Englisch"), so names
    /// providers return in English can be offered in the account's language.
    public static func code(forName name: String, locale: String) -> String? {
        let lowered = name.trimmingCharacters(in: .whitespaces).lowercased()
        guard !lowered.isEmpty else { return nil }
        let locales = locale.lowercased().hasPrefix("en") ? [Locale(identifier: locale)] : [Locale(identifier: locale), Locale(identifier: "en")]
        for candidate in locales {
            for code in Locale.LanguageCode.isoLanguageCodes {
                if candidate.localizedString(forLanguageCode: code.identifier)?.lowercased() == lowered { return code.identifier }
            }
        }
        return nil
    }

    /// A language name for `raw` (a code or a name) in `locale`, preferring a spelling from
    /// `known` (the library's names, which are the server's). `nil` when unrecognised.
    public static func displayName(_ raw: String, locale: String, known: [String] = []) -> String? {
        let text = raw.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        func reuse(_ name: String) -> String { known.first { $0.lowercased() == name.lowercased() } ?? name }
        if let match = known.first(where: { $0.lowercased() == text.lowercased() }) { return match }
        if let code = code(in: text) {
            return name(forCode: code, locale: locale).map(reuse)
        }
        if let code = code(forName: text, locale: locale), let name = name(forCode: code, locale: locale) {
            return reuse(name)
        }
        // An unrecognised name is kept as written; the server check decides.
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// Choices for a language picker: the library's names (most used first), then the common
    /// languages in `locale` that the library does not have yet.
    public static func choices(known: [(name: String, count: Int)], locale: String?) -> [String] {
        let library = known.sorted { $0.count > $1.count }.map(\.name)
        let common = commonCodes.compactMap { name(forCode: $0, locale: locale ?? "en") }
        return library + common.filter { name in !library.contains { $0.lowercased() == name.lowercased() } }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}
