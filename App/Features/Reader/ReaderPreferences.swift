import Foundation
@preconcurrency import ReadiumNavigator
import SwiftUI

/// The reader's look, per device (every book).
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

    var appearance: Appearance = .auto
    /// 1 = the book's size.
    var fontSize: Double = 1.0
    var typeface: Typeface = .original
    var spacing: Spacing = .original
    /// Page margins (Readium's factor, 0.5–2).
    var margins: Double = 1.0
    /// Scroll through a chapter instead of turning pages.
    var scroll: Bool = false

    static let fontSizeRange: ClosedRange<Double> = 0.7...2.5
    static let fontSizeStep = 0.1
    static let marginRange: ClosedRange<Double> = 0.5...2.0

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

    func pdf(for scheme: ColorScheme) -> PDFPreferences {
        PDFPreferences(
            backgroundColor: isDark(for: scheme) ? ReadiumNavigator.Color(hex: "#000000") : nil,
            scroll: scroll
        )
    }

    // MARK: Storage

    static let key = "reader.preferences"

    static func load(from defaults: UserDefaults) -> ReaderPreferences {
        guard let data = defaults.data(forKey: key),
              let value = try? JSONDecoder().decode(ReaderPreferences.self, from: data) else { return ReaderPreferences() }
        return value
    }

    func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}
