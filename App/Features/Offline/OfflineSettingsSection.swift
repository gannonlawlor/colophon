import SwiftUI

/// Settings → Offline & Storage: offline cover cache and downloaded books.
struct OfflineStorageSettingsView: View {
    var body: some View {
        Form {
            OfflineSettingsSection()
            DownloadedBooksSettingsSection()
        }
        .navigationTitle("Offline & Storage")
        .navigationBarTitleDisplayMode(.inline)
    }

    static func summary(covers: OfflineCovers, reading: ReadingCenter) -> String {
        if covers.isRunning { return "Downloading…" }
        let total = covers.usage.bytes + covers.browsingCacheBytes + reading.downloadedSize
        guard total > 0 else { return "None" }
        return OfflineCovers.format(bytes: total)
    }
}

/// Settings → Offline & Storage: Keep Covers Offline (estimate first, progress, cancel), cellular switch,
/// storage used, Clear Caches.
struct OfflineSettingsSection: View {
    @Environment(AppModel.self) private var app
    @State private var confirmStart: (missing: Int, bytes: Int64)?
    @State private var confirmClear = false

    var body: some View {
        let covers = app.offlineCovers
        Section {
            Toggle(isOn: Binding(get: { covers.keepCovers }, set: { on in
                if on {
                    confirmStart = covers.estimate()
                } else {
                    covers.turnOff()
                }
            })) {
                Label("Keep Covers Offline", systemImage: "photo.stack")
            }
            .accessibilityIdentifier("offline.keepCovers")
            if covers.keepCovers || covers.isRunning {
                Toggle("Use Cellular Data", isOn: Binding(get: { covers.allowCellular }, set: { covers.allowCellular = $0 }))
                    .accessibilityIdentifier("offline.cellular")
            }
            if let progress = covers.progress, covers.isRunning || progress.done < progress.total {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1))) {
                        Text("\(progress.done.formatted()) of \(progress.total.formatted()) covers")
                            .font(.subheadline)
                    }
                    .accessibilityIdentifier("offline.progress")
                    if progress.isWaiting {
                        Text(covers.allowCellular ? "Waiting for the server…" : "Waiting for Wi-Fi or the server…")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if progress.failed > 0 {
                        Text("\(progress.failed) couldn’t be downloaded; they are tried again next time.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if covers.isRunning {
                        Button("Stop") { covers.cancel() }
                            .font(.subheadline)
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("offline.stop")
                    } else if covers.keepCovers {
                        Button("Resume") { covers.resumeIfNeeded() }
                            .font(.subheadline)
                            .buttonStyle(.borderless)
                    }
                }
            }
            LabeledContent("Offline covers", value: "\(covers.usage.count.formatted()) · \(OfflineCovers.format(bytes: covers.usage.bytes))")
                .accessibilityIdentifier("offline.usage")
            LabeledContent("Cover cache", value: OfflineCovers.format(bytes: covers.browsingCacheBytes))
            Button("Clear Caches", role: .destructive) { confirmClear = true }
                .accessibilityIdentifier("offline.clear")
        } header: {
            Text("Offline")
        } footer: {
            Text("The library, search, filters and shelves always work offline. Keeping covers offline downloads a small thumbnail of every cover (Wi-Fi only unless you allow cellular); it resumes where it stopped.")
        }
        .onAppear { Task { await covers.refreshUsageInBackground() } }
        .alert("Keep Covers Offline?", isPresented: Binding(get: { confirmStart != nil }, set: { if !$0 { confirmStart = nil } }),
               presenting: confirmStart) { estimate in
            Button(estimate.missing == 0 ? "Turn On" : "Download") { covers.start() }
                .accessibilityIdentifier("offline.confirmStart")
            Button("Cancel", role: .cancel) {}
        } message: { estimate in
            if estimate.missing == 0 {
                Text("Every cover is already stored on this device.")
            } else {
                Text("Downloads \(estimate.missing.formatted()) cover thumbnails, about \(OfflineCovers.format(bytes: estimate.bytes)), \(covers.allowCellular ? "over any network" : "over Wi-Fi only"). You can stop at any time.")
            }
        }
        .confirmationDialog("Clear the cover caches?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear Caches", role: .destructive) { app.clearCoverCaches() }
        } message: {
            Text("Removes downloaded covers, offline thumbnails and cover previews from providers, and turns Keep Covers Offline off. Your library is not affected.")
        }
    }
}
