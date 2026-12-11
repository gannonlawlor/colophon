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
    /// How to sign in: password form, a web page, or the headers alone (B3).
    var method: SignInMethod = .password
    var username = ""
    var password = ""
    var headers: [HeaderRow] = []
    /// The user accepted plain HTTP for the main address (needed for `http://` to another machine).
    var plainHTTPAccepted = false
    /// More ways to reach the same server, after the main address in order of preference.
    var alternates: [ServerAddress] = []
    /// The last test of the main address (Test button).
    private(set) var report: AddressTestReport?
    private(set) var isTesting = false
    private(set) var state: State = .editing
    private let primaryID = UUID()

    /// The main address as typed.
    var primaryAddress: ServerAddress {
        ServerAddress(id: primaryID, url: serverURL.trimmingCharacters(in: .whitespacesAndNewlines), headers: customHeaders,
                      plainHTTPAcknowledged: plainHTTPAccepted)
    }

    /// Tests the main address (reachability, security, version, and signing in when a username
    /// and password are typed).
    func testPrimary(using app: AppModel) async {
        isTesting = true
        let credentials = username.isEmpty || password.isEmpty ? nil
            : Credentials(username: username.trimmingCharacters(in: .whitespaces), password: password)
        report = await AddressTester.run(primaryAddress, credentials: method == .password ? credentials : nil,
                                         method: method, app: app)
        isTesting = false
    }

    /// Trusts the certificate the test reported and tests again.
    func trustCertificate(_ certificate: CertificateInfo, using app: AppModel) async {
        app.dependencies.trust?.trust(certificate)
        await testPrimary(using: app)
    }

    /// Switches to the method the last test suggested.
    func acceptSuggestion() {
        guard let suggestion = report?.suggestion else { return }
        method = suggestion.method
        if method == .headers, headers.isEmpty { headers.append(HeaderRow()) }
    }

    /// The configuration of the main address, or `nil` when it is not a valid address.
    var primaryConfiguration: ServerConfiguration? {
        try? ServerConfiguration(serverURL: serverURL, customHeaders: customHeaders)
    }

    static let headersRefusedMessage = "The server did not sign in with these headers. Check the header name and value, and that the gateway (or CWA’s “Allow Reverse Proxy Authentication” setting) uses the same header."

    /// Moves an alternate to the front: it becomes the main address, the main one the first alternate.
    func makePrimary(_ address: ServerAddress) {
        guard let index = alternates.firstIndex(of: address) else { return }
        let old = primaryAddress
        alternates.remove(at: index)
        if !old.url.isEmpty {
            alternates.insert(ServerAddress(url: old.url, label: "", headers: old.headers,
                                            plainHTTPAcknowledged: old.plainHTTPAcknowledged), at: 0)
        }
        serverURL = address.url
        plainHTTPAccepted = address.plainHTTPAcknowledged && address.isPlainHTTPToAnotherMachine
        headers = address.headers.map { HeaderRow(name: $0.name, value: $0.value) }
        didEdit()
    }

    var canSubmit: Bool {
        guard !serverURL.trimmingCharacters(in: .whitespaces).isEmpty, !isBusy, primaryAddress.isAllowed else { return false }
        switch method {
        case .password: return !username.trimmingCharacters(in: .whitespaces).isEmpty && !password.isEmpty
        case .browser: return true
        case .headers: return !customHeaders.isEmpty
        }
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
        report = nil
        if case .validating = state { return }
        state = .editing
    }

    /// Example addresses: one with a public name, one on a home network.
    static let addressPlaceholder = "https://books.example.com"
    static let addressExamples = "Your server’s address with its port and any path, for example https://books.example.com or http://192.168.1.20:8083."
    static let plainHTTPNotAcceptedMessage = "This address uses plain HTTP. Turn on Use Plain HTTP to connect over it, or use https://."
    static let invalidAddressMessage = "Enter a server address such as https://books.example.com or http://192.168.1.20:8083."

    /// Runs the validation against the server. For a web-page sign-in, `browser` is what the
    /// sign-in sheet produced (its cookies are already in the app's storage).
    func validate(using app: AppModel, browser: BrowserSignInResult? = nil) async {
        let configuration: ServerConfiguration
        do {
            configuration = try ServerConfiguration(serverURL: serverURL, customHeaders: customHeaders)
        } catch {
            state = .failed(Self.invalidAddressMessage)
            return
        }
        // The app's own gate for plain HTTP (iOS allows it to any host): nothing is sent first.
        guard primaryAddress.isAllowed else {
            state = .failed(Self.plainHTTPNotAcceptedMessage)
            return
        }
        let addresses = [ServerAddress(id: primaryID, url: configuration.baseURL.absoluteString, headers: customHeaders,
                                       plainHTTPAcknowledged: plainHTTPAccepted)] + alternates
        var account = StoredAccount(addresses: addresses, username: username.trimmingCharacters(in: .whitespaces),
                                    password: method == .password ? password : "")
        account.signIn = method
        let client: CWAClient
        switch method {
        case .password:
            client = app.makeConnectionClient(configuration: configuration, credentials: account.credentials)
        case .browser, .headers:
            client = app.dependencies.makeClient(configuration: configuration, credentials: nil, signIn: method)
        }
        do {
            switch method {
            case .password:
                state = .validating(.checkingServer)
                try await Self.checkVersion(client)
                state = .validating(.signingIn)
                try await client.login(account.credentials)
            case .headers:
                state = .validating(.checkingServer)
                try await Self.checkVersion(client)
                state = .validating(.signingIn)
                do {
                    account.username = try await client.accountName()
                } catch CWAError.unauthorized {
                    throw HeadersRefused()
                }
            case .browser:
                guard let browser else { return }
                state = .validating(.signingIn)
                account.username = try await client.accountName()
                account.browserCookies = browser.cookies.map(StoredCookie.init)
                state = .validating(.checkingServer)
                try await Self.checkVersion(client)
            }
            state = .validating(.loadingBooks)
            let page = try await client.listBooks(offset: 0, limit: 1)
            state = .validating(.readingPermissions)
            let info = try await client.serverInfo(sampleBookID: page.books.first?.id)
            state = .validated(Validated(account: account, info: info, bookTotal: page.totalNotFiltered))
        } catch is CancellationError {
            state = .editing
        } catch is HeadersRefused {
            state = .failed(Self.headersRefusedMessage)
        } catch let notSupported as NotSupported {
            state = .failed(notSupported.message)
        } catch {
            state = .failed(AppModel.message(for: error))
        }
    }

    private struct HeadersRefused: Error {}

    /// A server Colophon does not support, in plain words (`ServerSupport`).
    struct NotSupported: Error, Equatable {
        let message: String
    }

    private static func checkVersion(_ client: CWAClient) async throws {
        let version: ServerVersion
        do {
            version = try await client.serverVersion()
        } catch {
            if let message = ServerSupport.connectionMessage(for: error) { throw NotSupported(message: message) }
            // An answer at /health that is not CWA's status (decoding) is another server too.
            if case CWAError.decoding = error { throw NotSupported(message: ServerSupport.notCWA) }
            throw error
        }
        guard version.compatibility != .unsupported else {
            throw NotSupported(message: ServerSupport.unsupported(version))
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
