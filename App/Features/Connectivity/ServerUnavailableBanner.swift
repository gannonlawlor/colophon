import SwiftUI

/// A slim, non-blocking banner while the server is unavailable: what still works, why changes
/// are off, and Retry. Disappears by itself when the server answers again.
struct ServerUnavailableBanner: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        switch app.reachability.availability {
        case .available:
            EmptyView()
        case .checking:
            banner(icon: "arrow.triangle.2.circlepath", title: "Checking the server…", detail: nil, showsRetry: false)
        case .unavailable(let reason, _):
            switch reason {
            case .deviceOffline:
                banner(icon: "wifi.slash", title: "You’re offline",
                       detail: "Browsing the library on this device. Changes are off until you’re back online.", showsRetry: false)
            case .serverUnreachable:
                banner(icon: "exclamationmark.icloud", title: "Server unavailable",
                       detail: "Browsing the library on this device. Changes are off until the server is back.", showsRetry: true)
            }
        }
    }

    private func banner(icon: String, title: String, detail: String?, showsRetry: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if showsRetry {
                Button("Retry") { app.reachability.retry() }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("offline.retry")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("offline.banner")
    }
}

extension View {
    /// Pins the server-unavailable banner below the navigation bar of a tab's screen. It sits
    /// inside the navigation stack (not over the tab view) so an active search field, which
    /// replaces the navigation bar, is never covered.
    func serverStatusBanner() -> some View {
        safeAreaInset(edge: .top, spacing: 0) { ServerUnavailableBanner() }
    }
}
