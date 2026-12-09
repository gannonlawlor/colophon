import CWAClient
import SwiftUI

/// Edits one address: URL, label and the headers sent only to it; tests it on the spot.
struct AddressEditorSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    let title: String
    /// What to sign in with when testing (`nil`: test reachability and version only).
    let credentials: Credentials?
    /// How the profile signs in (a header-only profile tests its headers; a browser one its session).
    let method: SignInMethod
    let onSave: (ServerAddress) -> Void

    @State private var url: String
    @State private var label: String
    @State private var headers: [HeaderRow]
    @State private var report: AddressTestReport?
    @State private var isTesting = false
    private let id: UUID

    init(address: ServerAddress?, title: String, credentials: Credentials?, method: SignInMethod = .password,
         onSave: @escaping (ServerAddress) -> Void) {
        self.title = title
        self.credentials = method == .password ? credentials : nil
        self.method = method
        self.onSave = onSave
        id = address?.id ?? UUID()
        _url = State(initialValue: address?.url ?? "")
        _label = State(initialValue: address?.label ?? "")
        _headers = State(initialValue: (address?.headers ?? []).map { HeaderRow(name: $0.name, value: $0.value) })
    }

    private var address: ServerAddress {
        ServerAddress(id: id, url: url.trimmingCharacters(in: .whitespacesAndNewlines),
                      label: label.trimmingCharacters(in: .whitespaces),
                      headers: headers.compactMap { row in
                          let name = row.name.trimmingCharacters(in: .whitespaces)
                          return name.isEmpty ? nil : CustomHeader(name: name, value: row.value)
                      })
    }

    private var isValid: Bool { (try? ServerConfiguration.normalise(url)) != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://books.example.ts.net", text: $url)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("address.url")
                    TextField("Label (optional), e.g. Home", text: $label)
                        .accessibilityIdentifier("address.label")
                } footer: {
                    Text("Include the port and any path CWA runs below, for example http://192.168.1.20:8083 or https://host/calibre.")
                }
                HeaderRowsSection(headers: $headers,
                                  footer: "Sent only to this address, for a proxy or gateway in front of it.")
                Section {
                    Button {
                        Task { await test() }
                    } label: {
                        if isTesting {
                            HStack { ProgressView(); Text("Testing…").foregroundStyle(.secondary) }
                        } else {
                            Label("Test This Address", systemImage: "stethoscope")
                        }
                    }
                    .disabled(!isValid || isTesting)
                    .accessibilityIdentifier("address.test")
                    if let report {
                        AddressTestReportView(report: report)
                    }
                } footer: {
                    Text(credentials == nil && method == .password
                         ? "Checks that the address answers, its security and the CWA version."
                         : "Checks that the address answers, its security, the CWA version and signing in (an existing session there is reused; otherwise one sign-in is used).")
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: url) { report = nil }
            .onChange(of: headers) { report = nil }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onSave(address)
                        dismiss()
                    }
                    .disabled(!isValid)
                    .accessibilityIdentifier("address.done")
                }
            }
        }
    }

    private func test() async {
        isTesting = true
        report = await AddressTester.run(address, credentials: credentials, method: method, app: app)
        isTesting = false
    }
}

/// The report's lines, each with its symbol and explanation.
struct AddressTestReportView: View {
    let report: AddressTestReport

    var body: some View {
        ForEach(report.lines) { line in
            VStack(alignment: .leading, spacing: 2) {
                Label {
                    Text(line.title)
                } icon: {
                    Image(systemName: line.systemImage)
                        .foregroundStyle(line.kind == .ok ? .green : line.kind == .warning ? .orange : .red)
                }
                if let detail = line.detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        }
        .accessibilityIdentifier("address.report")
        if let suggestion = report.suggestion {
            VStack(alignment: .leading, spacing: 2) {
                Label("Suggested sign-in: \(suggestion.method.title)", systemImage: "lightbulb")
                Text(suggestion.reason)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("address.suggestion")
        }
    }
}

/// Header name/value rows with add and delete.
struct HeaderRowsSection: View {
    @Binding var headers: [HeaderRow]
    var footer: String

    var body: some View {
        Section {
            ForEach($headers) { $row in
                VStack(alignment: .leading) {
                    TextField("Header name", text: $row.name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Value", text: $row.value)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .onDelete { headers.remove(atOffsets: $0) }
            Button("Add Header", systemImage: "plus") { headers.append(HeaderRow()) }
        } header: {
            Text("Custom headers")
        } footer: {
            Text(footer)
        }
    }
}

/// One address in a list: label or host, the URL, and what the last round found.
struct AddressRow: View {
    let address: ServerAddress
    var position: Int
    var isActive = false
    var status: AddressFailover.Status?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(address.displayName)
                if isActive {
                    Text("In use")
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.tint.opacity(0.15), in: Capsule())
                }
            }
            Text(address.url)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if let note = Self.note(for: status) {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !address.headers.isEmpty {
                Text(address.headers.count == 1 ? "1 header" : "\(address.headers.count) headers")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("address.row.\(position)")
    }

    static func note(for status: AddressFailover.Status?) -> String? {
        switch status {
        case .usable(let latency)?: "Answers (\(Int((latency * 1000).rounded())) ms)"
        case .unusable(let problem)?:
            switch problem {
            case .nameNotFound?: "Name not found on this network"
            case .offline?: "Offline"
            case .tls?: "Certificate not accepted"
            case .redirectedElsewhere(let host)?: "Sent to sign in at \(host)"
            case .gatewayRefused(let status)?: "Gateway refused (HTTP \(status))"
            case .notCWA?: "Not CWA at this address"
            case .noAnswer?, nil: "Doesn’t answer on this network"
            }
        case .differentLibrary?: "Leads to a different library: not used"
        case .unchecked(let reason)?: "Not checked yet: \(reason)"
        case .unknown?, nil: nil
        }
    }
}
