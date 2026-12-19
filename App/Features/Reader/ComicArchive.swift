import Foundation
@preconcurrency import UnrarKit
import zlib

/// Errors raised when validating or unpacking a comic archive (`.cbz` / `.cbr`).
enum ComicArchiveError: LocalizedError, Equatable {
    case passwordProtected
    case noImages
    case archiveTooLarge
    case unrecognizedArchive
    case extractionFailed(String)

    var errorDescription: String? {
        switch self {
        case .passwordProtected:
            "This comic archive is password-protected and cannot be opened."
        case .noImages:
            "This comic archive contains no readable images."
        case .archiveTooLarge:
            "This comic archive exceeds the maximum supported size."
        case .unrecognizedArchive:
            "This file is not a recognized ZIP (CBZ) or RAR (CBR) comic archive."
        case .extractionFailed(let detail):
            "Could not unpack this comic archive. \(detail)"
        }
    }
}

/// Validates and prepares `.cbz` and `.cbr` archives for offline reading in Readium.
///
/// Solid RAR archives cannot random-access page N without decompressing from page 0 on every
/// turn. Repacking `.cbr` once on download into a stored (uncompressed) `.cbz` gives instant
/// random-access page turns and scrubbing, preserves `ComicInfo.xml`, and lets misnamed ZIPs
/// stored with a `.cbr` extension open at zero cost.
enum ComicArchive {
    enum ContainerKind: Equatable, Sendable {
        case zip
        case rar
        case unknown
    }

    static let maxEntryCount = 5_000
    static let maxTotalBytes: Int64 = 2 * 1024 * 1024 * 1024 // 2 GiB

    /// Bitmap extensions recognized by Readium's `ComicFormatSniffer` and `ImageParser`.
    static let imageExtensions: Set<String> = [
        "avif", "bmp", "dib", "gif", "jif", "jfi", "jfif",
        "jpg", "jpeg", "jxl", "png", "tif", "tiff", "webp",
    ]

    static func isComicFormat(_ format: String) -> Bool {
        let upper = format.uppercased()
        return upper == "CBZ" || upper == "CBR"
    }

    /// Sniffs the container signature from the first bytes of `url`.
    static func sniffContainerKind(at url: URL) -> ContainerKind {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .unknown }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 8), header.count >= 4 else { return .unknown }
        let bytes = [UInt8](header)
        // ZIP local file header (`PK\x03\x04`), empty archive (`PK\x05\x06`), or spanned (`PK\x07\x08`).
        if bytes[0] == 0x50, bytes[1] == 0x4B,
           (bytes[2] == 0x03 && bytes[3] == 0x04)
            || (bytes[2] == 0x05 && bytes[3] == 0x06)
            || (bytes[2] == 0x07 && bytes[3] == 0x08) {
            return .zip
        }
        // RAR4 (`Rar!\x1A\x07\x00`) or RAR5 (`Rar!\x1A\x07\x01\x00`).
        if bytes.count >= 7,
           bytes[0] == 0x52, bytes[1] == 0x61, bytes[2] == 0x72, bytes[3] == 0x21,
           bytes[4] == 0x1A, bytes[5] == 0x07,
           bytes[6] == 0x00 || (bytes.count >= 8 && bytes[6] == 0x01 && bytes[7] == 0x00) {
            return .rar
        }
        return .unknown
    }

    /// Returns a safe archive-relative path for a comic image or `ComicInfo.xml`, or `nil` if the
    /// entry should be skipped (directories, path traversal, hidden macOS files, unrelated files).
    static func sanitizeEntryPath(_ raw: String) -> String? {
        let normalized = raw.replacingOccurrences(of: "\\", with: "/")
        let components = normalized.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !components.isEmpty else { return nil }
        for component in components {
            if component == "." || component == ".." || component == "__MACOSX" { return nil }
        }
        guard let fileName = components.last, !fileName.hasPrefix(".") else { return nil }
        let lowerName = fileName.lowercased()
        if lowerName == "thumbs.db" { return nil }
        if lowerName == "comicinfo.xml" {
            return components.joined(separator: "/")
        }
        let ext = (fileName as NSString).pathExtension.lowercased()
        guard imageExtensions.contains(ext) else { return nil }
        return components.joined(separator: "/")
    }

    static func isImageEntryPath(_ sanitizedPath: String) -> Bool {
        let ext = (sanitizedPath as NSString).pathExtension.lowercased()
        return imageExtensions.contains(ext)
    }

    /// Moves a CBZ (or ZIP-backed CBR) directly to `destination`, or unpacks a RAR `.cbr` into a
    /// stored `.cbz` at `destination`, deleting `source` on success and returning the final size.
    static func prepareForReading(source: URL, format: String, destination: URL) throws -> Int64 {
        let manager = FileManager.default
        let kind = sniffContainerKind(at: source)
        switch kind {
        case .zip:
            try manager.moveItem(at: source, to: destination)
            return fileSize(at: destination)
        case .rar:
            try repackRARToCBZ(source: source, destination: destination)
            try? manager.removeItem(at: source)
            return fileSize(at: destination)
        case .unknown:
            if format.uppercased() == "CBZ" {
                try manager.moveItem(at: source, to: destination)
                return fileSize(at: destination)
            }
            throw ComicArchiveError.unrecognizedArchive
        }
    }

    /// Streams all comic images and `ComicInfo.xml` out of a RAR3/RAR4/RAR5 archive in a single
    /// sequential pass (fast even for solid archives) and writes a stored `.cbz` at `destination`.
    static func repackRARToCBZ(source: URL, destination: URL) throws {
        let archive: URKArchive
        do {
            archive = try URKArchive(url: source)
        } catch {
            throw mapUnrarError(error)
        }
        if archive.isPasswordProtected() {
            throw ComicArchiveError.passwordProtected
        }

        let writer = try StoredZipWriter(url: destination)
        var completed = false
        defer {
            if !completed {
                writer.abort()
                try? FileManager.default.removeItem(at: destination)
            }
        }

        var seenPaths = Set<String>()
        var entryCount = 0
        var imageCount = 0
        var totalBytes: Int64 = 0
        var innerError: Error?

        do {
            try archive.performOnData { info, data, stop in
                if Task.isCancelled {
                    innerError = CancellationError()
                    stop.pointee = true
                    return
                }
                if info.isEncryptedWithPassword {
                    innerError = ComicArchiveError.passwordProtected
                    stop.pointee = true
                    return
                }
                guard !info.isDirectory, let safePath = Self.sanitizeEntryPath(info.filename) else {
                    return
                }
                let dedupKey = safePath.lowercased()
                guard seenPaths.insert(dedupKey).inserted else { return }

                entryCount += 1
                totalBytes += Int64(data.count)
                if entryCount > Self.maxEntryCount || totalBytes > Self.maxTotalBytes {
                    innerError = ComicArchiveError.archiveTooLarge
                    stop.pointee = true
                    return
                }
                if Self.isImageEntryPath(safePath) {
                    imageCount += 1
                }
                do {
                    try writer.addStoredEntry(path: safePath, data: data)
                } catch {
                    innerError = error
                    stop.pointee = true
                }
            }
        } catch {
            if let innerError { throw innerError }
            throw mapUnrarError(error)
        }

        if let innerError { throw innerError }
        guard imageCount > 0 else { throw ComicArchiveError.noImages }
        try writer.finish()
        completed = true
    }

    private static func mapUnrarError(_ error: Error) -> Error {
        if error is ComicArchiveError || error is CancellationError { return error }
        let nsError = error as NSError
        if nsError.domain == URKErrorDomain {
            switch nsError.code {
            case URKErrorCode.missingPassword.rawValue, URKErrorCode.badPassword.rawValue:
                return ComicArchiveError.passwordProtected
            case URKErrorCode.badArchive.rawValue, URKErrorCode.unknownFormat.rawValue:
                return ComicArchiveError.unrecognizedArchive
            case URKErrorCode.userCancelled.rawValue:
                return CancellationError()
            default:
                break
            }
        }
        return ComicArchiveError.extractionFailed(error.localizedDescription)
    }

    private static func fileSize(at url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }
}

/// Streaming writer for standard stored (uncompressed, method 0) ZIP archives.
/// Comic images are already compressed, so stored entries avoid wasted CPU while preserving exact
/// bytes and instant random access for Readium's `ZIPArchiveOpener`.
final class StoredZipWriter {
    private struct CentralRecord {
        let name: Data
        let crc32: UInt32
        let size: UInt32
        let localHeaderOffset: UInt32
    }

    private let handle: FileHandle
    private var offset: UInt64 = 0
    private var records: [CentralRecord] = []
    private var closed = false

    init(url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        self.handle = try FileHandle(forWritingTo: url)
    }

    func addStoredEntry(path: String, data: Data) throws {
        let name = Data(path.utf8)
        guard name.count <= Int(UInt16.max),
              data.count <= Int(UInt32.max),
              offset <= UInt64(UInt32.max) else {
            throw ComicArchiveError.archiveTooLarge
        }

        let checksum = Self.crc32Value(for: data)
        let size = UInt32(data.count)
        let localOffset = UInt32(offset)

        // Local file header (30 bytes + filename).
        var header = Data(capacity: 30 + name.count)
        header.appendLE(UInt32(0x04034B50)) // signature
        header.appendLE(UInt16(20))         // version needed (2.0)
        header.appendLE(UInt16(0x0800))     // UTF-8 filename flag
        header.appendLE(UInt16(0))          // compression method: stored
        header.appendLE(UInt16(0))          // mod time
        header.appendLE(UInt16(0))          // mod date
        header.appendLE(checksum)
        header.appendLE(size)               // compressed size
        header.appendLE(size)               // uncompressed size
        header.appendLE(UInt16(name.count))
        header.appendLE(UInt16(0))          // extra length
        header.append(name)

        try handle.write(contentsOf: header)
        if !data.isEmpty {
            try handle.write(contentsOf: data)
        }
        offset += UInt64(header.count) + UInt64(data.count)
        records.append(CentralRecord(name: name, crc32: checksum, size: size, localHeaderOffset: localOffset))
    }

    func finish() throws {
        guard !closed else { return }
        defer {
            try? handle.close()
            closed = true
        }
        guard records.count <= Int(UInt16.max), offset <= UInt64(UInt32.max) else {
            throw ComicArchiveError.archiveTooLarge
        }

        let centralOffset = UInt32(offset)
        var centralSize: UInt64 = 0

        for record in records {
            var entry = Data(capacity: 46 + record.name.count)
            entry.appendLE(UInt32(0x02014B50)) // central dir signature
            entry.appendLE(UInt16(20))         // version made by
            entry.appendLE(UInt16(20))         // version needed
            entry.appendLE(UInt16(0x0800))     // UTF-8 filename flag
            entry.appendLE(UInt16(0))          // compression method: stored
            entry.appendLE(UInt16(0))          // mod time
            entry.appendLE(UInt16(0))          // mod date
            entry.appendLE(record.crc32)
            entry.appendLE(record.size)
            entry.appendLE(record.size)
            entry.appendLE(UInt16(record.name.count))
            entry.appendLE(UInt16(0))          // extra length
            entry.appendLE(UInt16(0))          // comment length
            entry.appendLE(UInt16(0))          // disk number start
            entry.appendLE(UInt16(0))          // internal attrs
            entry.appendLE(UInt32(0))          // external attrs
            entry.appendLE(record.localHeaderOffset)
            entry.append(record.name)
            try handle.write(contentsOf: entry)
            centralSize += UInt64(entry.count)
        }

        guard centralSize <= UInt64(UInt32.max) else {
            throw ComicArchiveError.archiveTooLarge
        }

        // End of central directory record (22 bytes).
        var eocd = Data(capacity: 22)
        eocd.appendLE(UInt32(0x06054B50))
        eocd.appendLE(UInt16(0))
        eocd.appendLE(UInt16(0))
        eocd.appendLE(UInt16(records.count))
        eocd.appendLE(UInt16(records.count))
        eocd.appendLE(UInt32(centralSize))
        eocd.appendLE(centralOffset)
        eocd.appendLE(UInt16(0))
        try handle.write(contentsOf: eocd)
    }

    func abort() {
        guard !closed else { return }
        try? handle.close()
        closed = true
    }

    static func crc32Value(for data: Data) -> UInt32 {
        var crc = zlib.crc32(0, nil, 0)
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: Bytef.self).baseAddress else { return }
            var remaining = raw.count
            var offset = 0
            while remaining > 0 {
                let chunk = min(remaining, Int(UInt32.max))
                crc = zlib.crc32(crc, base.advanced(by: offset), uInt(chunk))
                offset += chunk
                remaining -= chunk
            }
        }
        return UInt32(crc)
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendLE(_ value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}
