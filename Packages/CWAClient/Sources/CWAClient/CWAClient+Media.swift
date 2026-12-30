import Foundation

extension CoverResolution {
    /// Pixel width the server delivers at most (API_NOTES §4.4); `nil` for the original.
    public var pixelWidth: Int? {
        switch self {
        case .small: 162
        case .medium: 324
        case .large: 445
        case .original: nil
        }
    }

    /// The smallest resolution that is at least as wide as a cover shown `pointWidth` points wide
    /// at `scale`, so cells never upscale and never download more than they show.
    public static func fitting(pointWidth: Double, scale: Double) -> CoverResolution {
        let pixels = pointWidth * max(1, scale)
        for resolution in [CoverResolution.small, .medium, .large] where Double(resolution.pixelWidth ?? 0) >= pixels {
            return resolution
        }
        return .original
    }
}

/// A book file downloaded to a temporary location.
public struct DownloadedBook: Sendable {
    /// A temporary file the caller owns (move or delete it), named after the server's file name
    /// when it sent one.
    public var fileURL: URL
    public var byteCount: Int64

    public init(fileURL: URL, byteCount: Int64) {
        self.fileURL = fileURL
        self.byteCount = byteCount
    }
}

extension CWAClient {
    // MARK: - Covers

    /// The cover image bytes (`/cover/<id>/<resolution>`), through the session: cookies, fixed
    /// User-Agent, custom headers, and the shared silent re-login when the session expired.
    ///
    /// Throws `CWAError.decoding` when the server answers with its SVG "no cover" placeholder
    /// (it does that with a 200 for books without a cover), so callers never cache the placeholder.
    /// Calibre-Web's placeholder is a JPEG like any cover: only ask for books with `hasCover`.
    public func coverData(bookID: Int, resolution: CoverResolution) async throws -> Data {
        let response = try await session.send(HTTPRequest(path: "/cover/\(bookID)/\(resolution.rawValue)", expects: .any))
        let type = response.contentType
        if type.contains("svg") || type.hasPrefix("text/") || response.body.isEmpty {
            throw CWAError.decoding("no cover image for book \(bookID)")
        }
        return response.body
    }

    // MARK: - Downloads

    /// Downloads one format of a book (`/download/<id>/<format>`, download role) into a fresh
    /// temporary directory, reporting progress. The file keeps the server's file name, or
    /// `fallbackName` + extension when it sent none.
    public func downloadBook(
        bookID: Int, format: String, fallbackName: String,
        progress: @escaping DownloadProgressHandler = { _, _ in }
    ) async throws -> DownloadedBook {
        let file = try await session.download(
            HTTPRequest(path: "/download/\(bookID)/\(format.lowercased())", expects: .any),
            progress: progress
        )
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Downloads", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let name = file.suggestedFilename ?? Self.filename(fallbackName, format: format)
            let destination = directory.appendingPathComponent(name)
            try FileManager.default.moveItem(at: file.fileURL, to: destination)
            let size = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value ?? 0
            return DownloadedBook(fileURL: destination, byteCount: size)
        } catch {
            try? FileManager.default.removeItem(at: file.fileURL)
            throw CWAError.network(.init(code: 0, description: "Could not save the download: \(error.localizedDescription)"))
        }
    }

    /// A safe file name: the title without path separators or control characters, plus the format.
    static func filename(_ title: String, format: String) -> String {
        let base = ContentDisposition.sanitised(
            title.replacingOccurrences(of: ":", with: " -").replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\\", with: "-")
        ) ?? "Book"
        return ContentDisposition.capped("\(String(base.prefix(120))).\(format.lowercased())")
    }
}
