import SwiftUI

/// Settings → Diagnostics: support export, crash/hang reports, and sign-in renewal diagnostics.
struct DiagnosticsSettingsView: View {
    var body: some View {
        Form {
            DiagnosticsSettingsSection()
            SessionDiagnosticsSection()
        }
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Settings → Diagnostics: export a redacted report for support, and the stored crash and hang
/// reports. Nothing is sent automatically.
struct DiagnosticsSettingsSection: View {
    @Environment(AppModel.self) private var app
    @State private var showsExport = false
    @State private var confirmDelete = false

    var body: some View {
        Section {
            Button {
                showsExport = true
            } label: {
                Label("Export Diagnostics…", systemImage: "stethoscope")
            }
            .accessibilityIdentifier("settings.exportDiagnostics")
            // On the row, not the section: a Form does not present a section's sheet.
            .sheet(isPresented: $showsExport) {
                DiagnosticsExportSheet()
                    .environment(app)
            }
            LabeledContent("Crash and hang reports", value: DiagnosticsText.reportCount(app.diagnosticReports.count))
                .accessibilityIdentifier("settings.crashReportCount")
            if app.diagnosticReports.count > 0 {
                Button("Delete Reports", role: .destructive) { confirmDelete = true }
                    .accessibilityIdentifier("settings.deleteCrashReports")
                    .confirmationDialog("Delete the stored crash and hang reports?", isPresented: $confirmDelete,
                                        titleVisibility: .visible) {
                        Button("Delete Reports", role: .destructive) { app.diagnosticReports.deleteAll() }
                    }
            }
        } header: {
            Text("Diagnostics")
        } footer: {
            Text(DiagnosticsText.footer)
        }
        .onAppear { app.diagnosticReports.refresh() }
    }
}

enum DiagnosticsText {
    static func reportCount(_ count: Int) -> String {
        count == 0 ? "None" : "\(count) stored"
    }

    static let footer = "A file for a support request: app and iOS version, server version, how this device connects "
        + "(addresses replaced by placeholders), library counts, sync and upload state, crash and hang reports, and "
        + "the app's log of the last hour. Names, titles, passwords and tokens are left out. You see the whole file "
        + "before sharing it. Crash and hang reports come from iOS (MetricKit) and stay on this device unless you "
        + "share them."
}

/// Shows exactly what will be shared, then the share sheet.
struct DiagnosticsExportSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var export: DiagnosticsExporter.Export?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Group {
                if let export {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("This is the whole file. Share it only with someone you want to help.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Text(export.text)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityIdentifier("diagnostics.preview")
                        }
                        .padding()
                    }
                } else if let failure {
                    ContentUnavailableView("Could Not Export", systemImage: "exclamationmark.triangle", description: Text(failure))
                } else {
                    ProgressView("Collecting…")
                }
            }
            .navigationTitle("Diagnostics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("diagnostics.done")
                }
                ToolbarItem(placement: .primaryAction) {
                    if let export {
                        ShareLink(item: export.url) {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                        .accessibilityIdentifier("diagnostics.share")
                    }
                }
            }
        }
        .task {
            do {
                export = try await DiagnosticsExporter.export(app: app)
            } catch {
                failure = error.localizedDescription
            }
        }
        .onDisappear {
            if let export { DiagnosticsExporter.discard(export) }
        }
    }
}
