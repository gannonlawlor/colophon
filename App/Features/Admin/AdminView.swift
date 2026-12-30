import CWAClient
import SafariServices
import SwiftUI

/// Settings › Server Administration (admin accounts only).
struct AdminView: View {
    @Environment(AppModel.self) private var app
    @State private var model: AdminModel
    @State private var webPage: WebPage?

    init(model: AdminModel) {
        _model = State(initialValue: model)
    }

    struct WebPage: Identifiable {
        var title: String
        var url: URL
        var id: String { url.absoluteString }
    }

    var body: some View {
        List {
            serverSection
            librarySection
            Section {
                NavigationLink {
                    ServerTasksView(model: model)
                } label: {
                    LabeledContent {
                        Text(model.tasks.filter { $0.state == .running || $0.state == .waiting }.count.formatted() + " active")
                    } label: {
                        Label("Server Tasks", systemImage: "list.bullet.rectangle")
                    }
                }
                .accessibilityIdentifier("admin.tasks")
                NavigationLink {
                    DuplicatesView(model: model)
                } label: {
                    LabeledContent {
                        Text(duplicateSummary)
                    } label: {
                        Label("Duplicates", systemImage: "square.on.square")
                    }
                }
                .accessibilityIdentifier("admin.duplicates")
            } header: {
                Text("Activity")
            }
            jobsSection
            webSection
            if let error = model.error {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        .accessibilityIdentifier("admin.error")
                }
            }
        }
        .navigationTitle("Server Administration")
        .accessibilityIdentifier("admin.view")
        .refreshable { await model.load() }
        .task { await model.load() }
        .task(id: model.hasActiveWork) {
            // Keeps task and job status current while something is running.
            while model.hasActiveWork, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                await model.loadTasks()
            }
        }
        .sheet(item: $webPage) { page in
            SafariView(url: page.url).ignoresSafeArea()
        }
    }

    private var duplicateSummary: String {
        guard let status = model.duplicateStatus else { return "" }
        if !status.enabled { return "Off" }
        if status.needsFullScan { return "Scan needed" }
        return status.count == 0 ? "None" : "\(status.count) \(status.count == 1 ? "group" : "groups")"
    }

    private var serverSection: some View {
        Section {
            if let info = app.serverInfo {
                LabeledContent("Version") {
                    Text(info.version.displayName) + Text(info.version.compatibility == .tested ? "" : " (untested)")
                }
                .accessibilityIdentifier("admin.version")
                LabeledContent("Your roles", value: info.permissions.roleNames.joined(separator: ", "))
            }
            LabeledContent("Books on the server", value: model.counts.serverBooks.map { $0.formatted() } ?? "…")
                .accessibilityIdentifier("admin.serverBooks")
            LabeledContent("Books on this device", value: model.counts.localBooks.formatted())
            LabeledContent("Authors · Series · Tags",
                           value: "\(model.counts.authors.formatted()) · \(model.counts.series.formatted()) · \(model.counts.tags.formatted())")
            LabeledContent("Shelves", value: model.counts.shelves.formatted())
        } header: {
            Text("Server")
        }
    }

    private var librarySection: some View {
        Section {
            Button {
                Task { await model.refreshLibrary() }
            } label: {
                HStack {
                    Label("Refresh Library", systemImage: "arrow.triangle.2.circlepath")
                    if model.isRefreshingLibrary { Spacer(); ProgressView() }
                }
            }
            .disabled(model.isRefreshingLibrary || app.writeBlockReason != nil)
            .accessibilityIdentifier("admin.refreshLibrary")
            if let result = model.refreshResult {
                Text(result).font(.footnote).accessibilityIdentifier("admin.refreshResult")
            }
            ForEach(Array(model.refreshMessages.suffix(5).enumerated()), id: \.offset) { _, message in
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("Library")
        } footer: {
            Text("Imports books waiting in the server’s ingest folder, as the web interface’s Refresh Library does.")
        }
    }

    private var jobsSection: some View {
        Section {
            JobRow(title: "Library conversion", status: model.convertStatus, failed: model.convertStatusFailed)
            JobRow(title: "EPUB fixer", status: model.fixerStatus, failed: model.fixerStatusFailed)
        } header: {
            Text("Background Jobs")
        } footer: {
            Text("These library-wide jobs are started from the web interface.")
        }
    }

    private var webSection: some View {
        Section {
            ForEach(Self.webPages(jsonAPI: app.serverInfo?.version.usesJSONAPI == true), id: \.path) { page in
                Button {
                    if let base = (app.connection.activeAddress ?? app.session?.account.primary).flatMap({ try? ServerConfiguration.normalise($0.url).absoluteString }), let url = URL(string: base + page.path) {
                        webPage = WebPage(title: page.title, url: url)
                    }
                } label: {
                    Label(page.title, systemImage: page.icon)
                }
            }
        } header: {
            Text("On the Web")
        } footer: {
            Text("Opens the page in a browser view. Sign in there if the server asks; this app’s session is not shared with it.")
        }
    }

    static func webPages(jsonAPI: Bool) -> [(title: String, path: String, icon: String)] {
        [
            ("Statistics", "/cwa-stats-show", "chart.bar"),
            ("Tasks", "/tasks", "list.bullet"),
            ("Duplicates", "/duplicates", "square.on.square"),
            ("CWA Settings", "/cwa-settings", "gearshape.2"),
            // CWA 5 sends the other old addresses to their new pages itself.
            ("Logs", jsonAPI ? "/admin/logs" : "/cwa-check-monitoring", "doc.text.magnifyingglass"),
        ]
    }
}

private struct JobRow: View {
    let title: String
    let status: BackgroundJobStatus?
    var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title) {
                if let status {
                    Text(status.isRunning ? "\(status.current) of \(status.total)" : (status.status.isEmpty ? "Idle" : status.status))
                } else if failed {
                    Text("Not Reported")
                } else {
                    Text("Unknown")
                }
            }
            if let status, status.isRunning {
                ProgressView(value: Double(status.current), total: Double(max(status.total, 1)))
            }
            if status == nil, failed {
                Text("The server did not report this job’s status. The rest of this screen is unaffected.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

/// Every task the server reports (an admin sees all users' tasks), newest first.
struct ServerTasksView: View {
    let model: AdminModel

    var body: some View {
        List {
            if model.tasks.isEmpty {
                ContentUnavailableView("No Tasks", systemImage: "list.bullet.rectangle",
                                       description: Text("Uploads, conversions, e-mails and scans appear here while the server keeps them."))
            }
            ForEach(model.tasks) { task in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(task.message).font(.subheadline)
                        Spacer()
                        Text(stateText(task.state)).font(.caption.weight(.semibold)).foregroundStyle(stateColor(task.state))
                    }
                    if task.state == .running, let progress = task.progress {
                        ProgressView(value: progress)
                    }
                    Text([task.user, task.startTime, task.runtime].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                    if let error = task.error {
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("admin.task")
            }
        }
        .navigationTitle("Server Tasks")
        .refreshable { await model.loadTasks() }
        .task {
            while !Task.isCancelled {
                await model.loadTasks()
                try? await Task.sleep(for: .seconds(model.hasActiveWork ? 2 : 10))
            }
        }
    }

    private func stateText(_ state: ServerTask.State) -> String {
        switch state {
        case .waiting: "Waiting"
        case .running: "Running"
        case .finished: "Finished"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        }
    }

    private func stateColor(_ state: ServerTask.State) -> Color {
        switch state {
        case .failed: .red
        case .finished: .green
        case .cancelled: .secondary
        default: .orange
        }
    }
}

/// `SFSafariViewController` for the server's HTML-only pages.
struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
