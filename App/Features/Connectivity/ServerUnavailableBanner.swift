import SwiftUI

/// A slim, non-blocking banner while the server is unavailable: what still works, why changes
/// are off, and Retry. Disappears by itself when the server answers again.
struct ServerUnavailableBanner: View {
    @Environment(AppModel.self) private var app

    /// The banner's text for an outage (pure, unit-tested).
    struct Content: Equatable {
        var icon: String
        var title: String
        var detail: String
        var showsRetry: Bool
    }

    static func content(reason: UnavailableReason, localNetwork: LocalNetworkAccess, serverMayBeLocal: Bool) -> Content {
        if localNetwork == .denied {
            // Reported by iOS as "offline" or as no answer; either way the fix is in Settings.
            return Content(icon: "wifi.exclamationmark", title: "Local Network access is off",
                           detail: "Colophon can’t reach your server on this network. Turn on Local Network for Colophon in \(LocalNetworkAccess.settingsPath). Browsing the library on this device meanwhile.",
                           showsRetry: true)
        }
        switch reason {
        case .deviceOffline:
            return Content(icon: "wifi.slash", title: "You’re offline",
                           detail: "Browsing the library on this device. Changes are off until you’re back online.", showsRetry: false)
        case .serverUnreachable:
            let hint = serverMayBeLocal && localNetwork == .unknown
                ? " If the server is on this Wi-Fi network, check that Local Network is on for Colophon in \(LocalNetworkAccess.settingsPath)."
                : ""
            return Content(icon: "exclamationmark.icloud", title: "Server unavailable",
                           detail: "Browsing the library on this device. Changes are off until the server is back." + hint, showsRetry: true)
        }
    }

    var body: some View {
        switch app.reachability.availability {
        case .available:
            EmptyView()
        case .checking:
            banner(icon: "arrow.triangle.2.circlepath", title: "Checking the server…", detail: nil, showsRetry: false)
        case .unavailable(let reason, _):
            let content = Self.content(reason: reason, localNetwork: app.reachability.localNetwork,
                                       serverMayBeLocal: app.reachability.serverMayBeLocal?() ?? false)
            banner(icon: content.icon, title: content.title, detail: content.detail, showsRetry: content.showsRetry)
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
    /// replaces the navigation bar, is never covered. It is stacked above the content, not a
    /// top safe-area inset: under an inset, iOS 27 blurs the screen's large title away.
    func serverStatusBanner() -> some View {
        modifier(ServerStatusBanner())
    }
}

private struct ServerStatusBanner: ViewModifier {
    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            ServerUnavailableBanner()
            content
        }
    }
}
