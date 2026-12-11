import LibraryStore
import SwiftUI

/// Creates a shelf, or renames one. The public switch is offered only to accounts with the
/// shelf-editing role and the Kobo switch only when the server offers it (CWA shows neither
/// otherwise).
struct ShelfFormSheet: View {
    enum Mode: Equatable {
        case create
        case rename(ShelfSummary)
    }

    let mode: Mode
    var onCreated: (Int) -> Void = { _ in }

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var isPublic = false
    @State private var koboSync = false
    @State private var isSaving = false
    @State private var error: String?
    @FocusState private var nameFocused: Bool

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                        .focused($nameFocused)
                        .submitLabel(.done)
                        .onSubmit(save)
                        .accessibilityIdentifier("shelfForm.name")
                }
                if case .create = mode {
                    if app.shelfOptions?.canEditPublicShelves == true {
                        Section {
                            Toggle("Share with Everyone", isOn: $isPublic)
                                .accessibilityIdentifier("shelfForm.public")
                        } footer: {
                            Text("Public shelves are visible to every account on the server.")
                        }
                    }
                    if app.shelfOptions?.offersKoboSync == true {
                        Section {
                            Toggle("Sync with Kobo", isOn: $koboSync)
                                .accessibilityIdentifier("shelfForm.kobo")
                        } footer: {
                            Text("Books on this shelf go to your Kobo at its next sync, and Send To offers it.")
                        }
                    }
                    if app.unavailableReason(.publicShelves) != nil || app.unavailableReason(.koboShelves) != nil {
                        Section {
                            FeatureUnavailableNote(features: [.publicShelves, .koboShelves], identifier: "shelfForm.unavailable")
                        }
                    }
                }
                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("shelfForm.error")
                    }
                }
            }
            .navigationTitle(mode == .create ? "New Shelf" : "Rename Shelf")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button(mode == .create ? "Create" : "Save", action: save)
                            .disabled(trimmed.isEmpty || isUnchanged)
                            .accessibilityIdentifier("shelfForm.save")
                    }
                }
            }
            .interactiveDismissDisabled(isSaving)
            .task {
                if case .rename(let shelf) = mode, name.isEmpty { name = shelf.name }
                nameFocused = true
                await app.loadShelfOptions()
            }
        }
        .presentationDetents([.medium])
        .presentationSizing(.form)
    }

    private var isUnchanged: Bool {
        if case .rename(let shelf) = mode { return trimmed == shelf.name }
        return false
    }

    private func save() {
        guard !trimmed.isEmpty, !isUnchanged, !isSaving, let editor = app.shelfEditor else { return }
        isSaving = true
        error = nil
        let name = trimmed
        let isPublic = self.isPublic
        let kobo: Bool? = app.shelfOptions?.offersKoboSync == true ? koboSync : nil
        Task {
            do {
                switch mode {
                case .create:
                    let id = try await editor.create(name: name, isPublic: isPublic, koboSync: kobo)
                    app.actions?.show("Created the shelf “\(name)”.")
                    if kobo == true { app.send.koboShelvesChanged() }
                    onCreated(id)
                case .rename(let shelf):
                    try await editor.rename(shelf, to: name)
                    app.actions?.show("Renamed the shelf to “\(name)”.")
                }
                dismiss()
            } catch {
                self.error = LibraryActions.shelfMessage(for: error)
                isSaving = false
            }
        }
    }
}
