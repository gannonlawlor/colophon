import CWAClient
import SwiftUI

/// The server's duplicate finder: status, scan, groups side by side, dismiss and restore, and a
/// read-only preview of what a resolution strategy would do.
///
/// Resolution itself is not offered: CWA's execute route resolves every group the account has
/// not dismissed in one go, so the app cannot guarantee that only the groups shown in a
/// confirmed preview would be touched. Resolve on the web, where the server shows the same preview.
struct DuplicatesView: View {
    @Environment(AppModel.self) private var app
    let model: AdminModel
    @State private var strategy: DuplicateStrategy = .newest
    @State private var showsPreview = false

    var body: some View {
        List {
            Section {
                if let status = model.duplicateStatus {
                    LabeledContent("Unresolved groups", value: status.count.formatted())
                        .accessibilityIdentifier("duplicates.count")
                    if status.needsFullScan {
                        Text("The server needs a full scan before it can list duplicates.").font(.footnote)
                    } else if status.isStale {
                        Text("The last scan is older than the library.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Button {
                    Task {
                        await model.scan()
                        await model.followScan()
                    }
                } label: {
                    Label("Scan for Duplicates", systemImage: "magnifyingglass")
                }
                .disabled(app.writeBlockReason != nil)
                .accessibilityIdentifier("duplicates.scan")
                if let message = model.scanMessage {
                    Text(message).font(.footnote).accessibilityIdentifier("duplicates.scanMessage")
                }
            } footer: {
                Text("Books with the same title and author. Scanning runs on the server as a task.")
            }

            Section("Groups") {
                if model.hasLoadedGroups, model.duplicateGroups.isEmpty {
                    Text("No duplicate groups.").foregroundStyle(.secondary)
                }
                ForEach(model.duplicateGroups) { group in
                    NavigationLink {
                        DuplicateGroupView(model: model, group: group)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.title).font(.headline)
                            Text("\(group.author) · \(group.books.count) copies").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("duplicates.group")
                }
            }

            if !model.duplicateGroups.isEmpty {
                Section {
                    Picker("Strategy", selection: $strategy) {
                        ForEach(DuplicateStrategy.allCases) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("duplicates.strategy")
                    Button {
                        Task {
                            await model.previewResolution(strategy)
                            showsPreview = model.preview != nil
                        }
                    } label: {
                        HStack {
                            Label("Preview Resolution", systemImage: "eye")
                            if model.isPreviewing { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(model.isPreviewing)
                    .accessibilityIdentifier("duplicates.preview")
                } header: {
                    Text("Resolution")
                } footer: {
                    Text("Shows what the server would keep and delete. Nothing is deleted from here: the server resolves every group at once, so resolve on the web after checking this preview, or dismiss the groups you want to keep as they are.")
                }
            }

            if !model.dismissed.isEmpty {
                Section {
                    ForEach(model.dismissed) { entry in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.title)
                                Text(entry.author).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Restore") { Task { await model.restore(entry) } }
                                .buttonStyle(.borderless)
                                .disabled(app.writeBlockReason != nil)
                                .accessibilityIdentifier("duplicates.restore")
                        }
                    }
                } header: {
                    Text("Dismissed on This Device")
                } footer: {
                    Text("The server hides dismissed groups for your account.")
                }
            }

            if let error = model.error {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
        }
        .navigationTitle("Duplicates")
        .refreshable {
            await model.loadDuplicateStatus()
            await model.loadDuplicateGroups()
        }
        .task {
            await model.loadDuplicateStatus()
            await model.loadDuplicateGroups()
        }
        .sheet(isPresented: $showsPreview) {
            if let preview = model.preview {
                NavigationStack { DuplicatePreviewView(preview: preview) }
            }
        }
    }
}

/// One group's copies side by side (covers and facts), with Dismiss.
struct DuplicateGroupView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var close
    let model: AdminModel
    let group: DuplicateGroup
    @State private var confirmDismiss = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(group.title).font(.title2.bold())
                    Text(group.author).foregroundStyle(.secondary)
                }
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 16) {
                        ForEach(group.books) { book in
                            DuplicateCopyCard(book: book)
                        }
                    }
                    .padding(.vertical, 4)
                }
                Button {
                    confirmDismiss = true
                } label: {
                    Label("Dismiss This Group", systemImage: "eye.slash")
                }
                .buttonStyle(.bordered)
                .disabled(app.writeBlockReason != nil)
                .accessibilityIdentifier("duplicates.dismiss")
                Text("Dismissing tells the server these copies are intended. Restore it later from the Duplicates screen.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding()
        }
        .navigationTitle("Duplicate Group")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Dismiss “\(group.title)”?", isPresented: $confirmDismiss, titleVisibility: .visible) {
            Button("Dismiss Group") {
                Task {
                    await model.dismiss(group)
                    close()
                }
            }
        }
    }
}

private struct DuplicateCopyCard: View {
    let book: DuplicateGroup.Book

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            BookCoverView(bookID: book.id, title: book.title, authors: book.authors, hasCover: true, lastModified: nil, width: 120)
            Text(book.title).font(.subheadline.weight(.semibold)).lineLimit(3)
            Text(book.authors).font(.caption).foregroundStyle(.secondary)
            LabeledContent("Book ID", value: String(book.id)).font(.caption)
            if let added = book.added { LabeledContent("Added", value: added).font(.caption) }
            LabeledContent("Formats", value: book.formats.isEmpty ? "none" : book.formats.joined(separator: ", ")).font(.caption)
        }
        .frame(width: 160, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("duplicates.copy")
    }
}

/// The server's dry run, read-only.
struct DuplicatePreviewView: View {
    let preview: DuplicatePreviewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                Text(preview.summary).accessibilityIdentifier("duplicates.previewSummary")
                ForEach(preview.errors, id: \.self) { Text($0).foregroundStyle(.red).font(.footnote) }
            } footer: {
                Text("This is the server’s own preview. Nothing has been deleted.")
            }
            ForEach(preview.groups) { group in
                Section {
                    row(group.kept, kept: true)
                    ForEach(group.deleted) { row($0, kept: false) }
                } header: {
                    Text("\(group.title) — \(group.author)")
                }
            }
        }
        .navigationTitle("Preview")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
    }

    private func row(_ copy: DuplicatePreviewModel.Copy, kept: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: kept ? "checkmark.circle.fill" : "trash")
                .foregroundStyle(kept ? .green : .red)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(kept ? "Keep" : "Delete") #\(copy.id)").font(.subheadline.weight(.semibold))
                Text([copy.formats.joined(separator: ", "), copy.added].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(kept ? "duplicates.keep" : "duplicates.delete")
    }
}
