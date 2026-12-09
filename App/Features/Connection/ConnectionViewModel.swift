import CWAClient
import Foundation
import Observation

/// One editable custom header row.
struct HeaderRow: Identifiable, Equatable {
    let id = UUID()
    var name = ""
    var value = ""
}

/// Validates a server connection: version check, login, one page of books, permissions.
@MainActor
@Observable
final class ConnectionViewModel {
    enum Step: String {
        case checkingServer = "Checking server…"
        case signingIn = "Signing in…"
        case loadingBooks = "Loading books…"
        case readingPermissions = "Reading permissions…"
    }

    /// A successful validation, shown before continuing.
    struct Validated {
        let account: StoredAccount
        let info: ServerInfo
        let bookTotal: Int
    }

    enum State {
        case editing
        case validating(Step)
        case validated(Validated)
        case failed(String)
    }

    var serverURL = ""
    var username = ""
    var password = ""
    var headers: [HeaderRow] = []
    private(set) var state: State = .editing

    var canSubmit: Bool {
        !serverURL.trimmingCharacters(in: .whitespaces).isEmpty
            && !username.trimmingCharacters(in: .whitespaces).isEmpty
            && !password.isEmpty
            && !isBusy
    }

    var isBusy: Bool {
        if case .validating = state { return true }
        return false
    }

    /// Headers with a name, trimmed.
    var customHeaders: [CustomHeader] {
        headers.compactMap { row in
            let name = row.name.trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : CustomHeader(name: name, value: row.value)
        }
    }

    func addHeader() {
        headers.append(HeaderRow())
    }

    func removeHeaders(at offsets: IndexSet) {
        headers.remove(atOffsets: offsets)
    }

    /// Any edit after a result invalidates it.
    func didEdit() {
        if case .validating = state { return }
        state = .editing
    }

    /// Runs the validation against the server.
    func validate(using app: AppModel) async {
        let configuration: ServerConfiguration
        do {
            configuration = try ServerConfiguration(serverURL: serverURL, customHeaders: customHeaders)
        } catch {
            state = .failed("Enter a server address such as https://books.example.ts.net.")
            return
        }
        let account = StoredAccount(
            serverURL: configuration.baseURL.absoluteString,
            username: username.trimmingCharacters(in: .whitespaces),
            password: password,
            customHeaders: customHeaders
        )
        let client = app.makeConnectionClient(configuration: configuration, credentials: account.credentials)
        do {
            state = .validating(.checkingServer)
            let version = try await client.serverVersion()
            guard version.compatibility != .unsupported else {
                throw CWAError.unsupportedServer("version \(version.raw); this app supports CWA 4.x")
            }
            state = .validating(.signingIn)
            try await client.login(account.credentials)
            state = .validating(.loadingBooks)
            let page = try await client.listBooks(offset: 0, limit: 1)
            state = .validating(.readingPermissions)
            let info = try await client.serverInfo(sampleBookID: page.books.first?.id)
            state = .validated(Validated(account: account, info: info, bookTotal: page.totalNotFiltered))
        } catch is CancellationError {
            state = .editing
        } catch {
            state = .failed(AppModel.message(for: error))
        }
    }

    /// Stores the account and starts the first sync.
    func continueToLibrary(using app: AppModel) {
        guard case .validated(let result) = state else { return }
        do {
            try app.completeConnection(account: result.account, serverInfo: result.info)
        } catch {
            state = .failed("Could not save the sign-in: \(error.localizedDescription)")
        }
    }
}
