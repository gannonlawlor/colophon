import Foundation

/// Edits on CWA 5. `PATCH` changes only the fields it is sent, checks their types and answers a
/// value it does not accept with 400 and a reason, which arrives here as `CWAError.rejected`.
extension CWAClient {
    func apiEditField(_ field: BookField, bookID: Int, value: String, recomputeSort: Bool) async throws -> FieldEditResult {
        var body = try await apiChange(field, value: value)
        // A new title or author list recomputes its sort text. The authors' can be sent along; a
        // title's is computed by the database itself as it saves, so it is put back afterwards.
        var titleSort: String?
        if !recomputeSort, field == .title || field == .authors {
            guard let detail = try await apiBook(bookID) else { throw CWAError.server(status: 404, message: "Book not found") }
            if field == .title { titleSort = detail.string("title_sort") } else { body["author_sort"] = detail.string("author_sort") }
        }
        let row = try await apiPatch("/table/\(bookID)", body)
        if let titleSort, !titleSort.isEmpty, row.string("sort") != titleSort {
            _ = try await apiPatch("/table/\(bookID)", ["sort": titleSort])
        }
        return FieldEditResult(newValue: Self.apiText(row.raw[field.rawValue], field: field))
    }

    /// The table's name and typed value for a field, from the text the other servers take.
    private func apiChange(_ field: BookField, value: String) async throws -> [String: Any] {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        func list(_ separator: String) -> [String] {
            value.components(separatedBy: separator).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        switch field {
        case .authors:
            return [field.rawValue: list("&")]
        case .tags:
            return [field.rawValue: list(",")]
        case .languages:
            return [field.rawValue: try await apiLanguageCodes(list(","))]
        case .seriesIndex:
            guard let number = Double(trimmed), number.isFinite else { throw CWAError.rejected("“\(value)” is not a series number.") }
            return [field.rawValue: number]
        case .rating:
            return [field.rawValue: try Self.apiHalfStars(trimmed) as Any? ?? NSNull()]
        case .title, .titleSort, .authorSort, .series, .publishers, .comments:
            return [field.rawValue: value]
        }
    }

    /// "3.5" → 7; empty clears.
    static func apiHalfStars(_ stars: String) throws -> Int? {
        if stars.isEmpty { return nil }
        guard let number = Double(stars), (0...5).contains(number) else { throw CWAError.rejected("“\(stars)” is not a rating.") }
        let halves = Int((number * 2).rounded())
        return halves == 0 ? nil : halves
    }

    private static func apiText(_ value: Any?, field: BookField) -> String? {
        switch value {
        case let list as [String]: list.joined(separator: field == .authors ? " & " : ", ")
        case let text as String: text
        case let number as NSNumber:
            field == .rating ? RatingValue.stars(number.intValue) : SeriesIndexValue.text(number.doubleValue)
        default: nil
        }
    }

    // MARK: - Custom columns

    func apiEditCustomColumn(key: String, bookID: Int, value: String) async throws -> FieldEditResult {
        guard let detail = try await apiBook(bookID) else { throw CWAError.server(status: 404, message: "Book not found") }
        guard let column = detail.objects("editable_columns")?.first(where: { $0.string("key") == key }) else {
            throw CWAError.rejected("The server has no column \(key) this account can edit.")
        }
        let row = try await apiPatch("/table/\(bookID)", [key: try Self.apiCustomValue(column, value) ?? NSNull()])
        return FieldEditResult(newValue: APIBookParser.customValue(row.raw[key], datatype: column.string("datatype")) ?? "")
    }

    /// The typed value for a column, from `CustomColumnRules.routeValue`'s text. `nil` clears.
    static func apiCustomValue(_ column: JSONObject, _ value: String) throws -> Any? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if column.bool("is_multiple") == true { return CustomColumnRules.items(trimmed) }
        if trimmed.isEmpty { return nil }
        func refuse() -> CWAError { .rejected("“\(trimmed)” does not fit the column \(column.string("label") ?? "").") }
        switch column.string("datatype") {
        case "bool":
            guard let flag = CustomColumnRules.boolValue(trimmed) else { throw refuse() }
            return flag
        case "int":
            guard let number = Int(trimmed) else { throw refuse() }
            return number
        case "float":
            guard let number = Double(trimmed), number.isFinite else { throw refuse() }
            return number
        case "rating":
            return try apiHalfStars(trimmed)
        default:
            return value
        }
    }

    // MARK: - Read and archived

    func apiSetState(_ field: BookStateField, bookID: Int, value: Bool) async throws {
        switch field {
        case .readStatus:
            _ = try await api(try Self.apiRequest(.post, "/books/\(bookID)/read", json: ["status": value ? "finished" : "unread"]))
        case .isArchived:
            _ = try await api(try Self.apiRequest(.post, "/books/\(bookID)/archive", json: ["archived": value]))
        }
    }

    func apiToggleState(_ field: BookStateField, bookID: Int) async throws {
        guard let detail = try await apiBook(bookID) else { throw CWAError.server(status: 404, message: "Book not found") }
        let current = detail.bool(field == .readStatus ? "read" : "archived") ?? false
        try await apiSetState(field, bookID: bookID, value: !current)
    }

    // MARK: - Several fields at once

    /// Sends the fields of a form that differ from the form as it was read, then the cover. A
    /// refusal is returned as an error message, as the other servers flash it.
    func apiSubmitEditForm(_ submission: EditFormSubmission) async throws -> EditFormResponse {
        let original = if let form = submission.original { form } else { try await apiEditForm(submission.bookID) }
        do {
            let body = try await apiChanges(submission, from: original)
            if !body.isEmpty {
                _ = try await apiPatch("/books/\(submission.bookID)", body)
            }
            if let cover = submission.cover {
                var form = MultipartForm()
                form.addFile("cover", filename: cover.filename, contentType: cover.contentType, data: cover.data)
                _ = try await api(HTTPRequest(method: .post, path: "/api/v1/books/\(submission.bookID)/cover", body: .multipart(form)))
            } else if let url = submission.value(of: "cover_url"), !url.isEmpty {
                _ = try await api(try Self.apiRequest(.post, "/books/\(submission.bookID)/cover", json: ["url": url], timeout: 60))
            }
        } catch CWAError.rejected(let message) {
            return EditFormResponse(flashes: [FlashMessage(category: .danger, text: message)])
        }
        return EditFormResponse(flashes: [FlashMessage(category: .success, text: "Saved")])
    }

    private func apiChanges(_ submission: EditFormSubmission, from original: BookEditForm) async throws -> [String: Any] {
        var body: [String: Any] = [:]
        var columns: [String: Any] = [:]
        for field in submission.fields where field.value != (original.value(of: field.name) ?? "") {
            switch field.name {
            case "title", "series", "publisher": body[field.name] = field.value
            case "comments": body["description"] = field.value
            case "pubdate": body["pubdate"] = field.value.isEmpty ? NSNull() : field.value
            case "authors", "tags", "series_index", "rating", "languages":
                guard let known = BookField(rawValue: field.name) else { continue }
                body.merge(try await apiChange(known, value: field.value)) { $1 }
            case "cover_url": continue
            case let name where name.hasPrefix("identifier-"): continue
            case let name where name.hasPrefix("custom_column_"): columns[String(name.dropFirst("custom_column_".count))] = field.value
            default: throw CWAError.unsupportedServer("no way to save \(field.name)")
            }
        }
        // Custom columns are saved one by one (`editCustomColumn`), never through the form.
        guard columns.isEmpty else { throw CWAError.unsupportedServer("custom columns in a full save") }
        let identifiers = Self.identifiers(in: submission.fields)
        if identifiers != MetadataComparison.identifierMap(original.identifiers) { body["identifiers"] = identifiers }
        return body
    }

    /// `identifier-type-<n>` / `identifier-val-<n>` pairs as type → value.
    static func identifiers(in fields: [FormField]) -> [String: String] {
        let values = Dictionary(fields.map { ($0.name, $0.value) }, uniquingKeysWith: { _, last in last })
        var result: [String: String] = [:]
        for field in fields where field.name.hasPrefix("identifier-type-") {
            let type = field.value.trimmingCharacters(in: .whitespaces).lowercased()
            guard !type.isEmpty else { continue }
            result[type] = (values["identifier-val-" + field.name.dropFirst("identifier-type-".count)] ?? "").trimmingCharacters(in: .whitespaces)
        }
        return result
    }
}
