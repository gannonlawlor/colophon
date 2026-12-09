import SwiftUI
import UIKit

/// User-selectable colorways for Colophon's Four-Spine Rhythm app icon.
///
/// Each case corresponds to an `.appiconset` in `App/Assets.xcassets` compiled into the bundle
/// via `ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS = YES`.
enum AppIconOption: String, CaseIterable, Identifiable, Sendable {
    case paper
    case midnight
    case forest
    case cobalt
    case oxblood
    case ink

    var id: String { rawValue }

    /// Value passed to `UIApplication.setAlternateIconName(_:)`. `nil` selects the primary `AppIcon`.
    var alternateIconName: String? {
        switch self {
        case .paper: nil
        case .midnight: "AppIconMidnight"
        case .forest: "AppIconForest"
        case .cobalt: "AppIconCobalt"
        case .oxblood: "AppIconOxblood"
        case .ink: "AppIconInk"
        }
    }

    /// Name of the `.appiconset` folder in `Assets.xcassets`.
    var assetCatalogName: String {
        alternateIconName ?? "AppIcon"
    }

    var title: String {
        switch self {
        case .paper: "Paper"
        case .midnight: "Midnight"
        case .forest: "Forest"
        case .cobalt: "Cobalt"
        case .oxblood: "Oxblood"
        case .ink: "Ink"
        }
    }

    var subtitle: String {
        switch self {
        case .paper: "Alabaster, ink & vermilion"
        case .midnight: "Obsidian, ivory & vermilion"
        case .forest: "Library green, cream & ochre"
        case .cobalt: "Royal blue, white & frosted sky"
        case .oxblood: "Burgundy, parchment & gold"
        case .ink: "Graphite, white & slate"
        }
    }

    init(alternateIconName: String?) {
        guard let name = alternateIconName,
              let match = Self.allCases.first(where: { $0.alternateIconName == name }) else {
            self = .paper
            return
        }
        self = match
    }
}

/// Colors used by `AppIconPreview` to draw an exact vector replica of each `.appiconset`.
struct AppIconPreviewPalette: Sendable {
    let backgroundTop: Color
    let backgroundBottom: Color
    let radialGlow: Color?
    let spineTop: Color
    let spineBottom: Color
    let accentTop: Color
    let accentBottom: Color
}

extension AppIconOption {
    var previewPalette: AppIconPreviewPalette {
        switch self {
        case .paper:
            AppIconPreviewPalette(
                backgroundTop: .p3(0xFAF9F6),
                backgroundBottom: .p3(0xF1EFEA),
                radialGlow: nil,
                spineTop: .p3(0x232631),
                spineBottom: .p3(0x14161D),
                accentTop: .p3(0xFA5E3E),
                accentBottom: .p3(0xE64026)
            )
        case .midnight:
            AppIconPreviewPalette(
                backgroundTop: .p3(0x1D202A),
                backgroundBottom: .p3(0x0F1117),
                radialGlow: .p3(0x31384D, opacity: 0.42),
                spineTop: .p3(0xFFFFFF),
                spineBottom: .p3(0xE8E6E1),
                accentTop: .p3(0xFF6B47),
                accentBottom: .p3(0xEB4626)
            )
        case .forest:
            AppIconPreviewPalette(
                backgroundTop: .p3(0x164237),
                backgroundBottom: .p3(0x0B251E),
                radialGlow: .p3(0x246B58, opacity: 0.36),
                spineTop: .p3(0xFCF9F2),
                spineBottom: .p3(0xEDE6D8),
                accentTop: .p3(0xF6C050),
                accentBottom: .p3(0xDF9A22)
            )
        case .cobalt:
            AppIconPreviewPalette(
                backgroundTop: .p3(0x2258FF),
                backgroundBottom: .p3(0x0F32BE),
                radialGlow: .p3(0x5786FF, opacity: 0.36),
                spineTop: .p3(0xFFFFFF),
                spineBottom: .p3(0xEEF3FF),
                accentTop: .p3(0xFFFFFF, opacity: 0.56),
                accentBottom: .p3(0xDCE6FF, opacity: 0.42)
            )
        case .oxblood:
            AppIconPreviewPalette(
                backgroundTop: .p3(0x5E1924),
                backgroundBottom: .p3(0x360C13),
                radialGlow: .p3(0x8C2939, opacity: 0.36),
                spineTop: .p3(0xFCF7EE),
                spineBottom: .p3(0xEFE5D4),
                accentTop: .p3(0xEBC678),
                accentBottom: .p3(0xCFA048)
            )
        case .ink:
            AppIconPreviewPalette(
                backgroundTop: .p3(0x26282E),
                backgroundBottom: .p3(0x141519),
                radialGlow: .p3(0x3D414A, opacity: 0.35),
                spineTop: .p3(0xFAFAFC),
                spineBottom: .p3(0xE2E4E9),
                accentTop: .p3(0x9BA1B0),
                accentBottom: .p3(0x7B8190)
            )
        }
    }
}

private extension Color {
    static func p3(_ hex: UInt32, opacity: Double = 1.0) -> Color {
        Color(
            .displayP3,
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0,
            opacity: opacity
        )
    }
}

/// Abstracts `UIApplication`'s alternate-icon API so `AppIconManager` is unit-testable offline.
@MainActor
protocol AppIconDriver {
    var supportsAlternateIcons: Bool { get }
    var alternateIconName: String? { get }
    func setAlternateIconName(_ name: String?) async throws
}

@MainActor
struct LiveAppIconDriver: AppIconDriver {
    var supportsAlternateIcons: Bool {
        UIApplication.shared.supportsAlternateIcons
    }

    var alternateIconName: String? {
        UIApplication.shared.alternateIconName
    }

    func setAlternateIconName(_ name: String?) async throws {
        try await UIApplication.shared.setAlternateIconName(name)
    }
}

@MainActor
@Observable
final class AppIconManager {
    private let driver: any AppIconDriver

    private(set) var selected: AppIconOption
    private(set) var pendingOption: AppIconOption?
    var errorMessage: String?

    var supportsAlternateIcons: Bool {
        driver.supportsAlternateIcons
    }

    init(driver: any AppIconDriver = LiveAppIconDriver()) {
        self.driver = driver
        self.selected = AppIconOption(alternateIconName: driver.alternateIconName)
    }

    func refresh() {
        selected = AppIconOption(alternateIconName: driver.alternateIconName)
    }

    func select(_ option: AppIconOption) async {
        guard option != selected, pendingOption == nil else { return }
        guard driver.supportsAlternateIcons else {
            errorMessage = "Alternate app icons are not supported on this device."
            return
        }
        errorMessage = nil
        pendingOption = option
        defer { pendingOption = nil }

        do {
            try await driver.setAlternateIconName(option.alternateIconName)
            selected = AppIconOption(alternateIconName: driver.alternateIconName)
        } catch {
            selected = AppIconOption(alternateIconName: driver.alternateIconName)
            errorMessage = error.localizedDescription
        }
    }
}
