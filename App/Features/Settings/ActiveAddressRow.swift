import CWAClient
import SwiftUI

/// Settings → Account: the address in use. A profile with several addresses shows which one is
/// active, with a quiet note when it is not the first (the preferred one did not answer).
struct ActiveAddressRow: View {
    @Environment(AppModel.self) private var app
    let account: StoredAccount

    var body: some View {
        let active = app.connection.activeAddress ?? account.primary
        let isPrimary = active.id == account.primary.id
        VStack(alignment: .leading, spacing: 2) {
            LabeledContent("Server") {
                HStack(spacing: 4) {
                    if !isPrimary {
                        Image(systemName: "arrow.triangle.branch")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    Text(account.addresses.count > 1 ? active.displayName : active.url)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            if account.addresses.count > 1 {
                Text(isPrimary ? active.url : "\(active.url) · the first address didn’t answer")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.activeAddress")
    }
}
