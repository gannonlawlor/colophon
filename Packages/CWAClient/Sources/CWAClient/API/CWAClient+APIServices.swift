import Foundation

// Sending to e-readers, Kobo, uploads, metadata search and administration on CWA 5.

extension CWAClient {
    // MARK: - Send to e-reader

    func apiKoboMode(_ account: JSONObject? = nil) async throws -> KoboSyncMode {
        let account = if let account { account } else { try await apiAccount() }
        guard account.object("features")?.bool("kobo_sync") == true else { return .unavailable }
        return try await apiProfile().profile.bool("kobo_only_shelves_sync") == true ? .selectedShelves : .wholeLibrary
    }

    func apiAccountSendSettings() async throws -> AccountSendSettings {
        let profile = try await apiProfile().profile
        return AccountSendSettings(ereaderAddresses: Self.apiAddresses(profile), kobo: try await apiKoboMode())
    }

    func apiEReaderSendPage(bookID: Int) async throws -> EReaderSendPage {
        let answer = try await apiGet("/ereaders", query: [("book_id", String(bookID))])
        let options = (answer.objects("formats") ?? []).compactMap { item in
            item.string("format").map { EReaderSendOption(format: $0, convert: item.int("convert") ?? 0, label: item.string("text") ?? "") }
        }
        return EReaderSendPage(options: options, addresses: answer.strings("emails"))
    }

    func apiSendToEReader(bookID: Int, format: String, convert: Int) async throws -> EReaderSendResponse {
        do {
            let answer = try await api(try Self.apiRequest(.post, "/books/\(bookID)/send", json: ["format": format.lowercased(), "convert": convert]))
            return .queued(answer.string("message") ?? "The server is sending the book.")
        } catch CWAError.rejected(let message) {
            return .refused(message)
        }
    }

    func apiClassifySendRefusal() async -> EReaderRefusalReason? {
        guard let configured = try? await apiGet("/ereaders").bool("mail_configured") else { return nil }
        return configured ? .other : .mailNotConfigured
    }

    func apiServerTasks() async throws -> [ServerTask] {
        let items = try Self.apiItems(try await apiGet("/tasks"), "/tasks").map(\.raw)
        return try EReaderSendParser().parseTasks(try JSONSerialization.data(withJSONObject: items))
    }

    // MARK: - Kobo

    func apiKoboAuthToken() async throws -> String {
        do {
            // Creates a token only for an account that has none.
            guard let token = try await api(try Self.apiRequest(.post, "/auth/me/kobo-token", json: [:])).string("token"), !token.isEmpty else {
                throw CWAError.decoding("no Kobo token in the answer")
            }
            return token
        } catch CWAError.server(status: 409, message: _) {
            throw KoboSyncError.syncDisabled
        }
    }

    // MARK: - Metadata search

    func apiMetadataProviders() async throws -> [MetadataProvider] {
        guard let providers = try await apiGet("/metadata/providers").raw["providers"] as? [Any] else {
            throw CWAError.unsupportedServer("/metadata/providers has no providers")
        }
        return try MetadataProviderParser().parse(try JSONSerialization.data(withJSONObject: providers))
    }

    func apiSetMetadataProvider(_ providerID: String, active: Bool) async throws {
        _ = try await api(try Self.apiRequest(.patch, "/metadata/providers/\(Self.pathComponent(providerID))", json: ["active": active]))
    }

    func apiSearchMetadata(query: String, providerID: String?) async throws -> [ProviderRecord] {
        var body: [String: Any] = ["query": query]
        if let providerID { body["providers"] = [providerID] }
        let answer = try await api(try Self.apiRequest(.post, "/metadata/search", json: body,
                                                       timeout: providerID == nil ? Self.metadataSearchTimeout : Self.providerSearchTimeout,
                                                       replays: true))
        guard let results = answer.raw["results"] as? [Any] else { throw CWAError.unsupportedServer("/metadata/search has no results") }
        let failed = (answer.raw["failed"] as? [Any] ?? []) + (answer.raw["blocked"] as? [Any] ?? []) + (answer.raw["timed_out"] as? [Any] ?? [])
        // One provider that failed is a failure to report, not "nothing found".
        if results.isEmpty, providerID != nil, !failed.isEmpty { throw CWAError.server(status: 502, message: "The provider did not answer the server.") }
        let records = results.compactMap { item -> [String: Any]? in
            guard var record = item as? [String: Any] else { return nil }
            record["cover"] = record["cover_url"] ?? record["cover"]
            if var source = record["source"] as? [String: Any] {
                source["description"] = source["description"] ?? source["name"]
                record["source"] = source
            }
            return record
        }
        return try ProviderRecordParser().parse(try JSONSerialization.data(withJSONObject: records))
    }

    // MARK: - Administration

    func apiRefreshLibrary() async throws -> String {
        try await api(try Self.apiRequest(.post, "/cwa/library-refresh", json: [:])).string("message") ?? ""
    }

    func apiJobStatus(_ path: String) async throws -> BackgroundJobStatus {
        let answer = try await apiGet(path)
        let progress = answer.object("progress")
        let state = answer.string("state") ?? ""
        return BackgroundJobStatus(status: state == "idle" ? "" : state, current: progress?.int("current") ?? 0, total: progress?.int("total") ?? 0)
    }

    func apiDuplicateStatus() async throws -> DuplicateStatus {
        let answer = try await apiGet("/duplicates", query: [("per_page", "3")])
        let groups = try Self.apiItems(answer, "/duplicates")
        return DuplicateStatus(
            enabled: true, count: answer.int("total") ?? groups.count, needsFullScan: answer.bool("needs_full_scan") ?? false, isStale: false,
            samples: groups.compactMap { group in
                group.string("group_hash").map {
                    DuplicateStatus.Sample(hash: $0, title: group.string("title") ?? "", author: group.string("author") ?? "", count: group.int("count") ?? 0)
                }
            }
        )
    }

    func apiDuplicateGroups() async throws -> [DuplicateGroup] {
        try await apiAllItems("/duplicates").compactMap { group in
            guard let hash = group.string("group_hash") else { return nil }
            let books = (group.objects("books") ?? []).compactMap { book -> DuplicateGroup.Book? in
                guard let id = book.int("id") else { return nil }
                // "2026-12-09T08:29:11.5+00:00" as the other servers print it: "2026-12-09 08:29".
                let added = book.string("date_added").map { String($0.replacingOccurrences(of: "T", with: " ").prefix(16)) }
                return DuplicateGroup.Book(id: id, title: book.string("title") ?? "", authors: book.strings("authors").joined(separator: " & "),
                                           added: added, formats: book.strings("formats"))
            }
            return DuplicateGroup(hash: hash, title: group.string("title") ?? "", author: group.string("author") ?? "", books: books)
        }
    }

    func apiTriggerDuplicateScan() async throws -> DuplicateScanResult {
        do {
            let answer = try await api(try Self.apiRequest(.post, "/duplicates/scan", json: [:]))
            // A scan that already runs is as good as one queued now.
            return .queued(taskID: answer.string("task_id"))
        } catch CWAError.server(status: 409, message: let message) {
            return .blocked(message.flatMap { $0.isEmpty ? nil : $0 } ?? "An import is in progress. Scan again when it has finished.")
        }
    }

    func apiSetDuplicateGroup(_ hash: String, dismissed: Bool) async throws -> Int? {
        try await api(try Self.apiRequest(dismissed ? .post : .delete, "/duplicates/\(hash)/dismiss")).int("count")
    }

    /// Always a dry run: the same route deletes books when told otherwise.
    func apiPreviewDuplicateResolution(_ strategy: DuplicateStrategy) async throws -> DuplicateResolutionPreview {
        let answer = try await api(try Self.apiRequest(.post, "/duplicates/resolve", json: ["strategy": strategy.rawValue, "dry_run": true], replays: true))
        return try AdminParser().resolutionPreview(try JSONSerialization.data(withJSONObject: answer.raw))
    }
}
