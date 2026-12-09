#if SHELFMARK
import AppIntents
import Foundation

/// "Search Shelfmark": opens Colophon on the Shelfmark search with the query filled in.
/// Same effect as the deep link `colophon://shelfmark/search?q=…`.
struct SearchShelfmarkIntent: AppIntent {
    static let title: LocalizedStringResource = "Search Shelfmark"
    static let description = IntentDescription("Opens Colophon's Shelfmark search for a title, author or ISBN.")
    static let openAppWhenRun = true

    @Parameter(title: "Search For") var query: String?

    @MainActor
    func perform() async throws -> some IntentResult {
        let model = try IntentContext.signedIn()
        guard model.shelfmark.isConfigured else {
            throw IntentFailure("Connect a Shelfmark server in Colophon's Settings first.")
        }
        let text = query?.trimmingCharacters(in: .whitespacesAndNewlines)
        model.shelfmark.openSearch(text.flatMap { $0.isEmpty ? nil : ShelfmarkSearchRequest(text: $0) })
        return .result()
    }
}
#endif

#if SHELFMARK
import SwiftUI

/// "Find Missing Books" on a series: only when the server's metadata provider can list a series
/// (the `view_series` capability; Hardcover in v1.8.0). Free-text matching of series names is not
/// reliable enough to offer otherwise.
struct ShelfmarkSeriesButton: View {
    let seriesName: String
    let authors: [String]
    @Environment(AppModel.self) private var app

    var body: some View {
        if let center = app.shelfmark, center.isConfigured, let capability = center.info?.seriesCapability {
            Button {
                center.openSearch(ShelfmarkSearchRequest(
                    text: nil, fields: [capability.fieldKey ?? "series": seriesName], sort: capability.sort,
                    label: "Series: \(seriesName)"))
            } label: {
                Label("Find Missing Books in Shelfmark", systemImage: "magnifyingglass.circle")
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("detail.shelfmarkSeries")
        }
    }
}
#endif
