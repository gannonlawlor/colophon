import LibrarySync
import SwiftUI

/// Shown during the first sync after sign-in, until the listing pass is stored.
struct InitialSyncView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "books.vertical")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
            switch app.syncActivity {
            case .running(let progress):
                VStack(spacing: 8) {
                    Text(progress.map { SyncStatusText.title(for: $0.phase) } ?? "Connecting…")
                        .font(.headline)
                    if let fraction = progress?.fraction {
                        ProgressView(value: fraction)
                    } else {
                        ProgressView()
                    }
                    if let progress {
                        Text(SyncStatusText.detail(for: progress))
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("initialSync.progress")
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle")
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("initialSync.error")
                Button("Try Again") { app.startInitialSync() }
                    .buttonStyle(.borderedProminent)
                Button("Sign Out", role: .destructive) { Task { await app.signOut() } }
            case .idle:
                ProgressView()
            }
        }
        .padding(32)
        .frame(maxWidth: 420)
    }
}
