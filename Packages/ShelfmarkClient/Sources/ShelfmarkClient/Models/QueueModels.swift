#if SHELFMARK
import Foundation

/// One download in Shelfmark's queue (`/api/status`) or history (`/api/activity/snapshot`).
public struct ShelfmarkDownload: Sendable, Equatable, Hashable, Identifiable, ShelfmarkJSONDecodable {
    /// The release's `source_id` for downloads the user queued; an opaque `dl_…` id for
    /// downloads that fulfil one of their requests. Cancel and retry accept either.
    public var id: String
    public var title: String
    public var author: String?
    public var format: String?
    public var size: String?
    public var preview: String?
    public var contentType: String?
    public var source: String?
    public var sourceDisplayName: String?
    public var addedTime: Date?
    /// 0…100.
    public var progress: Double
    public var state: ShelfmarkDownloadState
    /// Free text: "42% (1.2 MB/s) - 3m left", "Bypassing protection...", a failure reason. Speed
    /// and ETA exist only here.
    public var statusMessage: String?
    public var downloadPath: String?
    public var userID: Int?
    public var username: String?
    public var requestID: Int?
    public var retryAvailable: Bool
    public var finishedAt: Date?

    public init(id: String, title: String, state: ShelfmarkDownloadState, progress: Double = 0, statusMessage: String? = nil,
                format: String? = "epub", retryAvailable: Bool = false, addedTime: Date? = nil, finishedAt: Date? = nil,
                requestID: Int? = nil) {
        self.id = id
        self.title = title
        self.state = state
        self.progress = progress
        self.statusMessage = statusMessage
        self.format = format
        self.retryAvailable = retryAvailable
        self.addedTime = addedTime
        self.finishedAt = finishedAt
        self.requestID = requestID
    }

    init(json: ShelfmarkJSONObject) {
        self.init(json: json, bucket: nil)
    }

    init(json: ShelfmarkJSONObject, bucket: ShelfmarkDownloadState?) {
        id = json.string("id") ?? ""
        title = json.text("title") ?? "Untitled"
        author = json.text("author")
        format = json.text("format")?.lowercased()
        size = json.text("size")
        preview = json.text("preview")
        contentType = json.text("content_type")
        source = json.text("source")
        sourceDisplayName = json.text("source_display_name")
        addedTime = json.double("added_time").map(Date.init(timeIntervalSince1970:))
        progress = min(max(json.double("progress") ?? 0, 0), 100)
        // The bucket is authoritative (the server computes `status` from it, but history rows
        // have no `status` field).
        state = bucket ?? ShelfmarkDownloadState(rawValue: json.text("status") ?? "queued")
        statusMessage = json.text("status_message")
        downloadPath = json.text("download_path")
        userID = json.int("user_id")
        username = json.text("username")
        requestID = json.int("request_id")
        retryAvailable = json.bool("retry_available") ?? false
        finishedAt = json.double("finished_at").map(Date.init(timeIntervalSince1970:))
    }

    /// The file name of the finished download, when the server reported a path.
    public var fileName: String? {
        downloadPath.map { ($0 as NSString).lastPathComponent }.flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// `GET /api/status`: every task the viewer may see, by state. Unknown buckets are kept.
public struct ShelfmarkQueue: Sendable, Equatable, ShelfmarkJSONDecodable {
    public var tasks: [ShelfmarkDownload]

    public init(tasks: [ShelfmarkDownload]) {
        self.tasks = tasks
    }

    init(json: ShelfmarkJSONObject) {
        var tasks: [ShelfmarkDownload] = []
        for (bucket, value) in json.fields where !bucket.hasPrefix("_") {
            guard let entries = value.object else { continue }
            let state = ShelfmarkDownloadState(rawValue: bucket)
            for (key, entry) in entries where entry.object != nil {
                var task = ShelfmarkDownload(json: ShelfmarkJSONObject(entry), bucket: state)
                if task.id.isEmpty { task.id = key }
                tasks.append(task)
            }
        }
        // Newest first, then by id so the order is stable.
        self.tasks = tasks.sorted {
            ($0.addedTime ?? .distantPast, $0.id) > ($1.addedTime ?? .distantPast, $1.id)
        }
    }

    public func task(id: String) -> ShelfmarkDownload? { tasks.first { $0.id == id } }
    public var active: [ShelfmarkDownload] { tasks.filter { $0.state.isActive } }
    public var finished: [ShelfmarkDownload] { tasks.filter { $0.state.isTerminal } }
}

/// `GET /api/activity/snapshot`: queue (merged with persisted finished rows), the user's
/// requests and what they dismissed.
public struct ShelfmarkActivity: Sendable, Equatable, ShelfmarkJSONDecodable {
    public var status: ShelfmarkQueue
    public var requests: [ShelfmarkRequest]
    /// `download:<id>` / `request:<id>` keys.
    public var dismissed: Set<String>

    public init(status: ShelfmarkQueue, requests: [ShelfmarkRequest] = [], dismissed: Set<String> = []) {
        self.status = status
        self.requests = requests
        self.dismissed = dismissed
    }

    init(json: ShelfmarkJSONObject) {
        status = ShelfmarkQueue(json: json.object("status"))
        requests = json.array("requests").compactMap { $0.object == nil ? nil : ShelfmarkRequest(json: ShelfmarkJSONObject($0)) }
        dismissed = Set(json.array("dismissed").compactMap { ShelfmarkJSONObject($0).text("item_key") })
    }

    /// Downloads not dismissed by the user.
    public var visibleTasks: [ShelfmarkDownload] {
        status.tasks.filter { !dismissed.contains(ShelfmarkActivityItem.download($0.id).key) }
    }
}

/// A dismissable activity item.
public enum ShelfmarkActivityItem: Sendable, Equatable, Hashable {
    case download(String)
    case request(Int)

    var type: String {
        switch self {
        case .download: return "download"
        case .request: return "request"
        }
    }

    public var key: String {
        switch self {
        case .download(let id): return "download:\(id)"
        case .request(let id): return "request:\(id)"
        }
    }

    var json: ShelfmarkJSON { .object(["item_type": .string(type), "item_key": .string(key)]) }
}

/// One row of `GET /api/activity/history`.
public struct ShelfmarkHistoryEntry: Sendable, Equatable, Identifiable, ShelfmarkJSONDecodable {
    public var id: String
    public var itemType: String
    public var itemKey: String
    public var finalStatus: String?
    public var dismissedAt: String?
    public var task: ShelfmarkDownload?
    public var request: ShelfmarkRequest?

    init(json: ShelfmarkJSONObject) {
        itemKey = json.text("item_key") ?? ""
        id = json.string("id") ?? itemKey
        itemType = json.text("item_type") ?? ""
        finalStatus = json.text("final_status")
        dismissedAt = json.text("dismissed_at")
        let snapshot = json.object("snapshot")
        task = snapshot.has("download") ? ShelfmarkDownload(json: snapshot.object("download"), bucket: finalStatus.map(ShelfmarkDownloadState.init(rawValue:))) : nil
        request = snapshot.has("request") ? ShelfmarkRequest(json: snapshot.object("request")) : nil
    }
}

/// Result of queueing (`POST /api/releases/download`, or a download-mode `POST /api/requests`).
public struct ShelfmarkQueueResult: Sendable, Equatable {
    /// Task id to watch in `/api/status` (the release's `source_id`).
    public var taskID: String
    public var priority: Int?
}
#endif
