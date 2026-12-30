import CWAClient
import Foundation
import UniformTypeIdentifiers

/// Writes a `multipart/form-data` body to a file, copying the book file in chunks so memory stays
/// flat whatever its size (the share extension has a small memory limit). The layout matches
/// `MultipartForm.encoded()` byte for byte.
public enum MultipartFileWriter {
    public static let chunkSize = 1 << 20

    /// Writes the body for `target` with `file` to `destination` and returns its size.
    /// `jsonAPI` is `CWAClient.usesJSONAPI`: CWA 5 names the file field differently.
    @discardableResult
    public static func write(file: URL, fileName: String, target: UploadTarget, jsonAPI: Bool = false, boundary: String,
                             to destination: URL) throws -> Int64 {
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }

        var head = ""
        for (name, value) in target.fields {
            head += "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(escape(name))\"\r\n\r\n\(value)\r\n"
        }
        head += "--\(boundary)\r\n"
        head += "Content-Disposition: form-data; name=\"\(escape(target.fileField(jsonAPI: jsonAPI)))\"; filename=\"\(escape(fileName))\"\r\n"
        head += "Content-Type: \(contentType(for: fileName))\r\n\r\n"
        try output.write(contentsOf: Data(head.utf8))
        while let chunk = try input.read(upToCount: chunkSize), !chunk.isEmpty {
            try output.write(contentsOf: chunk)
        }
        try output.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
        return Int64(try output.offset())
    }

    public static func newBoundary() -> String {
        "colophon-" + UUID().uuidString
    }

    /// The file's media type from its extension (the server decides by extension anyway).
    public static func contentType(for fileName: String) -> String {
        let ext = (fileName as NSString).pathExtension
        return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\"", with: "%22")
    }
}
