import CWAClient
import SwiftUI

/// Rank the metadata providers and choose which ones Fetch Metadata asks. One choice for every
/// book, kept on this device. Reached from the Fetch Metadata screen and from Settings.
struct MetadataProvidersScreen: View {
    /// The server's providers (empty until they have been loaded once).
    let providers: [MetadataProvider]
    /// Why the list could not be refreshed, when it could not.
    var loadProblem: String?
    /// Called with every change.
    var onChange: (ProviderChoice) -> Void = { _ in }
    /// Called once when the screen goes away, with the final choice.
    var onDone: (ProviderChoice) -> Void = { _ in }
    @State private var choice: ProviderChoice

    init(providers: [MetadataProvider], initial: ProviderChoice, loadProblem: String? = nil,
         onChange: @escaping (ProviderChoice) -> Void = { _ in }, onDone: @escaping (ProviderChoice) -> Void = { _ in }) {
        self.providers = providers
        self.loadProblem = loadProblem
        self.onChange = onChange
        self.onDone = onDone
        _choice = State(initialValue: initial)
    }

    /// Providers the server searches, in the user's order.
    private var ranked: [MetadataProvider] { choice.arranged(providers.filter(\.isSearchable)) }
    private var switchedOff: [MetadataProvider] { providers.filter { !$0.isSearchable } }

    var body: some View {
        List {
            if providers.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("No Providers Yet", systemImage: "list.number")
                    } description: {
                        Text(loadProblem.map { "The server’s providers could not be loaded. \($0)" }
                            ?? "Colophon lists the server’s providers here once it has loaded them.")
                    }
                }
            } else {
                Section {
                    ForEach(ranked) { provider in
                        row(provider)
                    }
                    .onMove { source, destination in
                        choice.move(providers.filter(\.isSearchable), from: source, to: destination)
                    }
                } header: {
                    Text("Ask in This Order")
                } footer: {
                    Text(explanation)
                }
                if choice.hasOrder {
                    Section {
                        Button("Reset Order") { choice.order = [] }
                            .accessibilityIdentifier("providers.resetOrder")
                    } footer: {
                        Text("Lists the providers as the server does and shows results best match first, whichever provider they come from.")
                    }
                }
                if !switchedOff.isEmpty {
                    Section {
                        ForEach(switchedOff) { provider in
                            Text(provider.name).foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("Switched Off on the Server")
                    } footer: {
                        Text("Calibre-Web Automated does not search these for your account. Colophon never changes that setting; turn them on in the server’s own Fetch Metadata window.")
                    }
                }
            }
        }
        // Always in edit mode, for the drag handles; the switches stay usable.
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Metadata Providers")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: choice) { _, new in onChange(new) }
        .onDisappear { onDone(choice) }
    }

    private var explanation: String {
        var text = "Switch off the providers you never want asked. Drag to rank the rest: "
            + "results from a higher provider are listed first, best match first within each provider. "
            + "This applies to every book."
        if !choice.hasOrder {
            text += " Until you change the order, results are listed best match first, whichever provider they come from."
        }
        return text
    }

    private func row(_ provider: MetadataProvider) -> some View {
        let isAsked = !choice.skipped.contains(provider.id)
        let rank = choice.hasOrder && isAsked
            ? ranked.filter { !choice.skipped.contains($0.id) }.firstIndex(of: provider).map { $0 + 1 } : nil
        return Toggle(isOn: Binding(get: { isAsked }, set: { choice.setAsked(provider.id, $0) })) {
            HStack(spacing: 10) {
                if choice.hasOrder {
                    Text(rank.map(String.init) ?? "–")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 20, alignment: .trailing)
                        .accessibilityHidden(true)
                }
                Text(provider.name).foregroundStyle(isAsked ? .primary : .secondary)
            }
        }
        .accessibilityLabel(provider.name)
        .accessibilityValue(isAsked ? (rank.map { "Asked, number \($0)" } ?? "Asked") : "Not asked")
        .accessibilityIdentifier("providers.toggle.\(provider.id)")
    }
}

/// Settings → Library → Metadata Providers: the same screen, with the server's list refreshed
/// when there is a connection and the last known list otherwise.
struct MetadataProvidersSettingsScreen: View {
    @Environment(AppModel.self) private var app
    @State private var providers: [MetadataProvider] = []
    @State private var loadProblem: String?

    var body: some View {
        let preferences = app.metadataProviders
        MetadataProvidersScreen(providers: providers, initial: preferences.choice, loadProblem: loadProblem,
                                onChange: { preferences.choice = $0 })
            .task {
                providers = preferences.known
                guard let fetch = app.metadataFetch else { return }
                do {
                    let list = try await fetch.providers()
                    providers = list
                    preferences.known = list
                } catch is CancellationError {
                } catch {
                    if providers.isEmpty { loadProblem = AppModel.message(for: error) }
                }
            }
    }
}
