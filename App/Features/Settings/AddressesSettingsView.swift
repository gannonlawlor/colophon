import CWAClient
import SwiftUI

/// Settings → Account → Server Addresses: the profile's addresses in order of preference. Add,
/// edit (URL, label, headers), test, reorder and remove; every change is saved and the app
/// chooses again at once.
struct AddressesSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var editing: EditTarget?

    private enum EditTarget: Identifiable {
        case new
        case existing(ServerAddress)
        var id: String {
            switch self {
            case .new: "new"
            case .existing(let address): address.id.uuidString
            }
        }
    }

    private var addresses: [ServerAddress] { app.session?.account.addresses ?? [] }

    var body: some View {
        List {
            Section {
                ForEach(Array(addresses.enumerated()), id: \.element.id) { index, address in
                    Button {
                        editing = .existing(address)
                    } label: {
                        AddressRow(address: address, position: index,
                                   isActive: addresses.count > 1 && app.connection.activeAddress?.id == address.id,
                                   status: app.connection.statuses[address.id])
                    }
                    .tint(.primary)
                    .deleteDisabled(addresses.count == 1)
                }
                .onMove { from, to in
                    var list = addresses
                    list.move(fromOffsets: from, toOffset: to)
                    save(list)
                }
                .onDelete { offsets in
                    var list = addresses
                    list.remove(atOffsets: offsets)
                    save(list)
                }
                Button("Add Address", systemImage: "plus") { editing = .new }
                    .accessibilityIdentifier("addresses.add")
            } footer: {
                Text("Colophon uses the first address that answers, and checks again when the network changes. Put the one that works best first. A new address is used only after Colophon has checked it leads to this library.")
            }
            if addresses.count > 1 {
                Section {
                    Button("Check Addresses Now", systemImage: "arrow.clockwise") {
                        Task { await app.connection.evaluate() }
                    }
                    .accessibilityIdentifier("addresses.check")
                }
            }
        }
        .navigationTitle("Server Addresses")
        .toolbar { EditButton() }
        .sheet(item: $editing) { target in
            switch target {
            case .new:
                AddressEditorSheet(address: nil, title: "New Address", credentials: app.session?.account.credentials,
                                   method: app.session?.account.signIn ?? .password) { address in
                    save(addresses + [address])
                }
            case .existing(let address):
                AddressEditorSheet(address: address, title: address.displayName, credentials: app.session?.account.credentials,
                                   method: app.session?.account.signIn ?? .password) { edited in
                    save(addresses.map { $0.id == edited.id ? edited : $0 })
                }
            }
        }
    }

    private func save(_ list: [ServerAddress]) {
        Task { await app.updateAddresses(list) }
    }
}
