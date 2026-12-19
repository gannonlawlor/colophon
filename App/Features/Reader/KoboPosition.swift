import CWAClient
import Foundation
import LibraryStore

/// What to do with the server's (Kobo's) reading position when a book is opened or the reader
/// checks again.
enum KoboPositionDecision: Equatable {
    /// Nothing to do: the server has no position, or the same one as this device.
    case stay
    /// The server moved on since this device last synced (read on the Kobo) and nothing here is
    /// waiting to be sent: go there (the reader offers to go back).
    case jump(KoboReadingState)
    /// Both moved: this device has a position the server has not stored yet, and the server has
    /// a different one. The reader offers the server's position instead of moving.
    case offer(KoboReadingState)
}

enum KoboPosition {
    /// Compares this device's saved position with the server's.
    static func decide(local: ReadingProgressRecord?, server: KoboReadingState?) -> KoboPositionDecision {
        guard let server, server.hasPosition else { return .stay }
        guard let local, local.progressPercent != nil || local.locatorJSON != nil else { return .jump(server) }
        if isSame(local: local, server: server) { return .stay }
        return local.needsPush ? .offer(server) : .jump(server)
    }

    /// The same place: the same Kobo span in the same chapter, or (without spans) within half a
    /// percent of each other.
    static func isSame(local: ReadingProgressRecord, server: KoboReadingState) -> Bool {
        if let location = server.bookmark.location, location.isKoboSpan, let span = local.koboSpanID, let source = local.koboSource {
            return span == location.value && sourcesMatch(source, location.source)
        }
        guard let mine = local.progressPercent, let theirs = server.bookmark.progressPercent else { return false }
        return abs(mine - theirs) < 0.5
    }

    /// Whether two chapter paths name the same file. Kobo reports the path inside the EPUB
    /// (`OEBPS/Text/ch1.xhtml`); Readium's hrefs are relative to the same root, but may be
    /// percent-encoded or carry a leading slash.
    static func sourcesMatch(_ lhs: String, _ rhs: String) -> Bool {
        let a = normalise(lhs), b = normalise(rhs)
        if a == b { return true }
        return a.hasSuffix("/" + b) || b.hasSuffix("/" + a)
    }

    static func normalise(_ path: String) -> String {
        var value = path.removingPercentEncoding ?? path
        if let hash = value.firstIndex(of: "#") { value = String(value[..<hash]) }
        while value.hasPrefix("/") { value.removeFirst() }
        if value.hasPrefix("./") { value.removeFirst(2) }
        return value.lowercased()
    }

    /// The reading-order index whose href names `source`: an exact match first, then a path
    /// suffix, then the same file name.
    static func readingOrderIndex(for source: String, hrefs: [String]) -> Int? {
        let wanted = normalise(source)
        if let exact = hrefs.firstIndex(where: { normalise($0) == wanted }) { return exact }
        if let suffix = hrefs.firstIndex(where: { sourcesMatch($0, source) }) { return suffix }
        let name = (wanted as NSString).lastPathComponent
        let byName = hrefs.indices.filter { (normalise(hrefs[$0]) as NSString).lastPathComponent == name }
        return byName.count == 1 ? byName[0] : nil
    }

    /// Kobo status for a position: finished at the very end of the book (or on the final page of a
    /// fixed-page comic where Readium reports per-resource `totalProgression = (N - 1) / N` and `progression = 0`).
    static func status(
        totalProgression: Double?,
        isLastResource: Bool,
        progression: Double?,
        isFixedPage: Bool = false
    ) -> ReadingStatus {
        if isFixedPage, isLastResource { return .finished }
        if let total = totalProgression, total >= 0.995 { return .finished }
        if isLastResource, let progression, progression >= 0.98 { return .finished }
        return .reading
    }

    /// A short description of a server position for the reader's banner: "Ch. 7 · 42%".
    static func describe(_ state: KoboReadingState, chapterTitle: String?) -> String {
        var parts: [String] = []
        if let chapterTitle, !chapterTitle.isEmpty { parts.append(chapterTitle) }
        if let percent = state.bookmark.progressPercent {
            parts.append("\(Int(percent.rounded()))%")
        }
        return parts.isEmpty ? "a different page" : parts.joined(separator: " · ")
    }
}

extension ReadingStatus {
    var kobo: KoboReadStatus {
        switch self {
        case .readyToRead: .readyToRead
        case .reading: .reading
        case .finished: .finished
        }
    }
}

extension ReadingProgressRecord {
    /// The update this position becomes on the server.
    func koboUpdate(bookUUID: String) -> KoboStateUpdate {
        let location: KoboLocation? = koboSpanID.flatMap { span in
            koboSource.map { KoboLocation(value: span, source: $0) }
        }
        return KoboStateUpdate(
            bookUUID: bookUUID,
            progressPercent: progressPercent ?? 0,
            contentSourceProgressPercent: chapterProgressPercent ?? 0,
            location: location,
            status: status == .readyToRead ? .reading : status.kobo
        )
    }
}
