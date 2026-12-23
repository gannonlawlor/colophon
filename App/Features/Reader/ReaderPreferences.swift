import Foundation
@preconcurrency import ReadiumNavigator
import SwiftUI
import UIKit

/// The reader's look, per device (every book), plus comic/manga layout preferences.
struct ReaderPreferences: Codable, Equatable {
    enum Appearance: String, Codable, CaseIterable, Identifiable {
        case auto, light, sepia, dark
        var id: String { rawValue }
        var title: String {
            switch self {
            case .auto: "Auto"
            case .light: "Light"
            case .sepia: "Sepia"
            case .dark: "Dark"
            }
        }
    }

    enum Typeface: String, Codable, CaseIterable, Identifiable {
        case original, serif, sans
        var id: String { rawValue }

        /// A typeface this build no longer offers (OpenDyslexic, removed 2026-12-10 because its
        /// licence could not be established) reads as the book's own font, so the rest of the
        /// stored preferences survive.
        init(from decoder: any Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Typeface(rawValue: raw) ?? .original
        }
        var title: String {
            switch self {
            case .original: "Original"
            case .serif: "Serif"
            case .sans: "Sans Serif"
            }
        }
    }

    enum Spacing: String, Codable, CaseIterable, Identifiable {
        case original, tight, normal, loose
        var id: String { rawValue }
        var title: String {
            switch self {
            case .original: "Original"
            case .tight: "Tight"
            case .normal: "Normal"
            case .loose: "Loose"
            }
        }
        var lineHeight: Double? {
            switch self {
            case .original: nil
            case .tight: 1.25
            case .normal: 1.5
            case .loose: 1.8
            }
        }
    }

    /// Per-book comic page turn direction (`auto` honours `ComicInfo.xml` manga metadata).
    enum ComicDirection: String, Codable, CaseIterable, Identifiable {
        case auto, ltr, rtl
        var id: String { rawValue }
        var title: String {
            switch self {
            case .auto: "Auto"
            case .ltr: "Left to Right"
            case .rtl: "Right to Left (Manga)"
            }
        }
        var readium: ReadiumNavigator.ReadingProgression? {
            switch self {
            case .auto: nil
            case .ltr: .ltr
            case .rtl: .rtl
            }
        }
    }

    enum ComicFit: String, Codable, CaseIterable, Identifiable {
        case page, width
        var id: String { rawValue }
        var title: String {
            switch self {
            case .page: "Fit Page"
            case .width: "Fit Width"
            }
        }
        var readium: Fit {
            switch self {
            case .page: .page
            case .width: .width
            }
        }
    }

    enum ComicSpread: String, Codable, CaseIterable, Identifiable {
        case auto, single, double
        var id: String { rawValue }
        var title: String {
            switch self {
            case .auto: "Auto"
            case .single: "Single Page"
            case .double: "Two Pages"
            }
        }
        var readium: Spread {
            switch self {
            case .auto: .auto
            case .single: .never
            case .double: .always
            }
        }
    }

    enum ComicBackground: String, Codable, CaseIterable, Identifiable {
        case black, auto, light, dark
        var id: String { rawValue }
        var title: String {
            switch self {
            case .black: "Black"
            case .auto: "Auto"
            case .light: "Light"
            case .dark: "Dark"
            }
        }
    }

    var appearance: Appearance = .auto
    /// 1 = the book's size.
    var fontSize: Double = 1.0
    var typeface: Typeface = .original
    var spacing: Spacing = .original
    /// Page margins (Readium's factor, 0.5–2).
    var margins: Double = 1.0
    /// Scroll through a chapter instead of turning pages.
    var scroll: Bool = false

    // Comic preferences (decoded with defaults so existing stored preferences survive upgrades).
    var comicFit: ComicFit = .page
    var comicSpread: ComicSpread = .auto
    var comicOffsetFirstPage: Bool = true
    var comicBackground: ComicBackground = .black
    var comicScroll: Bool = false
    /// Whether Guided View also shows each page in full.
    var guidedFullPage: GuidedFullPage = .never

    static let fontSizeRange: ClosedRange<Double> = 0.7...2.5
    static let fontSizeStep = 0.1
    static let marginRange: ClosedRange<Double> = 0.5...2.0

    init(
        appearance: Appearance = .auto,
        fontSize: Double = 1.0,
        typeface: Typeface = .original,
        spacing: Spacing = .original,
        margins: Double = 1.0,
        scroll: Bool = false,
        comicFit: ComicFit = .page,
        comicSpread: ComicSpread = .auto,
        comicOffsetFirstPage: Bool = true,
        comicBackground: ComicBackground = .black,
        comicScroll: Bool = false,
        guidedFullPage: GuidedFullPage = .never
    ) {
        self.appearance = appearance
        self.fontSize = fontSize
        self.typeface = typeface
        self.spacing = spacing
        self.margins = margins
        self.scroll = scroll
        self.comicFit = comicFit
        self.comicSpread = comicSpread
        self.comicOffsetFirstPage = comicOffsetFirstPage
        self.comicBackground = comicBackground
        self.comicScroll = comicScroll
        self.guidedFullPage = guidedFullPage
    }

    private enum CodingKeys: String, CodingKey {
        case appearance, fontSize, typeface, spacing, margins, scroll
        case comicFit, comicSpread, comicOffsetFirstPage, comicBackground, comicScroll, guidedFullPage
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        appearance = try container.decodeIfPresent(Appearance.self, forKey: .appearance) ?? .auto
        fontSize = try container.decodeIfPresent(Double.self, forKey: .fontSize) ?? 1.0
        typeface = try container.decodeIfPresent(Typeface.self, forKey: .typeface) ?? .original
        spacing = try container.decodeIfPresent(Spacing.self, forKey: .spacing) ?? .original
        margins = try container.decodeIfPresent(Double.self, forKey: .margins) ?? 1.0
        scroll = try container.decodeIfPresent(Bool.self, forKey: .scroll) ?? false
        comicFit = try container.decodeIfPresent(ComicFit.self, forKey: .comicFit) ?? .page
        comicSpread = try container.decodeIfPresent(ComicSpread.self, forKey: .comicSpread) ?? .auto
        comicOffsetFirstPage = try container.decodeIfPresent(Bool.self, forKey: .comicOffsetFirstPage) ?? true
        comicBackground = try container.decodeIfPresent(ComicBackground.self, forKey: .comicBackground) ?? .black
        comicScroll = try container.decodeIfPresent(Bool.self, forKey: .comicScroll) ?? false
        guidedFullPage = try container.decodeIfPresent(GuidedFullPage.self, forKey: .guidedFullPage) ?? .never
    }

    /// The Readium theme for the chosen appearance (Auto follows the system).
    func theme(for scheme: ColorScheme) -> Theme {
        switch appearance {
        case .auto: scheme == .dark ? .dark : .light
        case .light: .light
        case .sepia: .sepia
        case .dark: .dark
        }
    }

    /// Whether the reader's own controls should be dark.
    func isDark(for scheme: ColorScheme) -> Bool {
        theme(for: scheme) == .dark
    }

    /// Whether the comic reader's chrome and status bar should be dark.
    func isComicDark(for scheme: ColorScheme) -> Bool {
        switch comicBackground {
        case .black, .dark: true
        case .light: false
        case .auto: scheme == .dark
        }
    }

    func comicBackgroundColor(for scheme: ColorScheme) -> UIColor {
        switch comicBackground {
        case .black: .black
        case .dark: UIColor(red: 0x1C / 255.0, green: 0x1C / 255.0, blue: 0x1E / 255.0, alpha: 1)
        case .light: .white
        case .auto: scheme == .dark ? .black : .white
        }
    }

    private func comicReadiumBackground(for scheme: ColorScheme) -> ReadiumNavigator.Color {
        switch comicBackground {
        case .black: ReadiumNavigator.Color(hex: "#000000")!
        case .dark: ReadiumNavigator.Color(hex: "#1C1C1E")!
        case .light: ReadiumNavigator.Color(hex: "#FFFFFF")!
        case .auto: ReadiumNavigator.Color(hex: scheme == .dark ? "#000000" : "#FFFFFF")!
        }
    }

    func epub(for scheme: ColorScheme) -> EPUBPreferences {
        let family: FontFamily? = switch typeface {
        case .original: nil
        case .serif: .serif
        case .sans: .sansSerif
        }
        // Line height and the font family override the publisher's styles.
        let overridesPublisher = spacing != .original || typeface != .original
        return EPUBPreferences(
            fontFamily: family,
            fontSize: min(Self.fontSizeRange.upperBound, max(Self.fontSizeRange.lowerBound, fontSize)),
            lineHeight: spacing.lineHeight,
            pageMargins: min(Self.marginRange.upperBound, max(Self.marginRange.lowerBound, margins)),
            publisherStyles: overridesPublisher ? false : nil,
            scroll: scroll,
            theme: theme(for: scheme)
        )
    }

    /// Fixed-layout image preferences for CBZ/CBR comics rendered by `EPUBNavigatorViewController`.
    /// Never sets `imageFilter` so dark backgrounds do not invert artwork.
    func comic(for scheme: ColorScheme, direction: ComicDirection) -> EPUBPreferences {
        EPUBPreferences(
            backgroundColor: comicReadiumBackground(for: scheme),
            fit: comicFit.readium,
            imageFilter: nil,
            offsetFirstPage: comicOffsetFirstPage,
            readingProgression: direction.readium,
            scroll: comicScroll,
            spread: comicSpread.readium
        )
    }

    func pdf(for scheme: ColorScheme) -> PDFPreferences {
        PDFPreferences(
            backgroundColor: isDark(for: scheme) ? ReadiumNavigator.Color(hex: "#000000") : nil,
            scroll: scroll
        )
    }

    // MARK: Storage

    static let key = "reader.preferences"
    private static let comicDirectionPrefix = "reader.comicDirection."

    static func load(from defaults: UserDefaults) -> ReaderPreferences {
        guard let data = defaults.data(forKey: key),
              let value = try? JSONDecoder().decode(ReaderPreferences.self, from: data) else { return ReaderPreferences() }
        return value
    }

    func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    static func comicDirection(for bookID: Int, in defaults: UserDefaults) -> ComicDirection {
        guard let raw = defaults.string(forKey: "\(comicDirectionPrefix)\(bookID)"),
              let value = ComicDirection(rawValue: raw) else { return .auto }
        return value
    }

    static func saveComicDirection(_ direction: ComicDirection, for bookID: Int, in defaults: UserDefaults) {
        let key = "\(comicDirectionPrefix)\(bookID)"
        if direction == .auto {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(direction.rawValue, forKey: key)
        }
    }

    // MARK: Guided View

    private static let guidedPrefix = "reader.guided."
    private static let guidedLastChoice = "reader.guidedLastChoice"
    private static let guidedWholePrefix = "reader.guidedWholePages."
    static let guidedHintSeen = "reader.guidedHintSeen"

    /// Whether a comic opens in Guided View: as it was last read, else as the last comic was.
    static func usesGuidedView(for bookID: Int, in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: "\(guidedPrefix)\(bookID)") as? Bool ?? defaults.bool(forKey: guidedLastChoice)
    }

    static func saveUsesGuidedView(_ on: Bool, for bookID: Int, in defaults: UserDefaults) {
        defaults.set(on, forKey: "\(guidedPrefix)\(bookID)")
        defaults.set(on, forKey: guidedLastChoice)
    }

    /// The pages of a comic the reader asked to see whole in Guided View.
    static func guidedWholePages(for bookID: Int, in defaults: UserDefaults) -> Set<Int> {
        Set(defaults.array(forKey: "\(guidedWholePrefix)\(bookID)") as? [Int] ?? [])
    }

    static func saveGuidedWholePages(_ pages: Set<Int>, for bookID: Int, in defaults: UserDefaults) {
        let key = "\(guidedWholePrefix)\(bookID)"
        if pages.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(pages.sorted(), forKey: key) }
    }
}
