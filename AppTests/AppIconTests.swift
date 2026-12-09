import Foundation
import Testing
@testable import Colophon

@MainActor
private final class FakeAppIconDriver: AppIconDriver {
    var supportsAlternateIcons = true
    var alternateIconName: String?
    var requestedNames: [String?] = []
    var errorToThrow: Error?

    func setAlternateIconName(_ name: String?) async throws {
        requestedNames.append(name)
        if let errorToThrow {
            throw errorToThrow
        }
        alternateIconName = name
    }
}

private struct IconChangeError: LocalizedError {
    var errorDescription: String? { "Icon change refused." }
}

@MainActor
@Suite("app icon options and switching")
struct AppIconTests {
    @Test func optionMappingRoundTrips() {
        #expect(AppIconOption.paper.alternateIconName == nil)
        #expect(AppIconOption(alternateIconName: nil) == .paper)
        #expect(AppIconOption(alternateIconName: "UnknownIcon") == .paper)

        var seenNames: Set<String> = []
        for option in AppIconOption.allCases {
            #expect(AppIconOption(alternateIconName: option.alternateIconName) == option)
            #expect(seenNames.insert(option.assetCatalogName).inserted)
        }
    }

    @Test func selectsAlternateAndBackToDefault() async {
        let driver = FakeAppIconDriver()
        let manager = AppIconManager(driver: driver)
        #expect(manager.selected == .paper)

        await manager.select(.forest)
        #expect(manager.selected == .forest)
        #expect(manager.errorMessage == nil)
        #expect(driver.requestedNames == ["AppIconForest"])

        // Selecting the active option is a no-op.
        await manager.select(.forest)
        #expect(driver.requestedNames.count == 1)

        await manager.select(.paper)
        #expect(manager.selected == .paper)
        #expect(driver.requestedNames == ["AppIconForest", nil])
    }

    @Test func failurePreservesCurrentSelectionAndShowsMessage() async {
        let driver = FakeAppIconDriver()
        driver.alternateIconName = AppIconOption.midnight.alternateIconName
        driver.errorToThrow = IconChangeError()

        let manager = AppIconManager(driver: driver)
        #expect(manager.selected == .midnight)

        await manager.select(.cobalt)
        #expect(manager.selected == .midnight)
        #expect(manager.errorMessage == "Icon change refused.")
    }

    @Test func unsupportedDeviceReportsErrorWithoutCallingDriver() async {
        let driver = FakeAppIconDriver()
        driver.supportsAlternateIcons = false

        let manager = AppIconManager(driver: driver)
        await manager.select(.oxblood)
        #expect(manager.selected == .paper)
        #expect(driver.requestedNames.isEmpty)
        #expect(manager.errorMessage != nil)
    }

    @Test func bundleRegistersEveryAlternateIcon() {
        let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
        let alternates = icons?["CFBundleAlternateIcons"] as? [String: Any] ?? [:]

        for option in AppIconOption.allCases {
            guard let name = option.alternateIconName else { continue }
            #expect(alternates[name] != nil, "Expected \(name) in CFBundleAlternateIcons")
        }
    }
}
