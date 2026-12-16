import CWAClient
import LibraryStore
import Nuke
import NukeUI
import SwiftUI

/// Builds Nuke requests for book covers. Every request fetches through `CWAClient.coverData`, so
/// it carries the session cookie, the fixed User-Agent and custom headers, and shares the
/// session's single silent re-login (and its rate-limit guard) instead of logging in per image.
struct CoverLoader: Sendable, Equatable {
    private let id = UUID()
    let client: CWAClient
    let pipeline: ImagePipeline
    /// Thumbnails kept for offline use ("Keep Covers Offline").
    var offline: OfflineCoverStore?
    /// The server is unavailable: ask for the list-size thumbnail, which the offline store may
    /// have, instead of a size that would need the server.
    var serverUnavailable = false
    /// The host caches are filed under (the profile's, fixed: switching addresses keeps the caches).
    var cacheHost: String?

    init(
        client: CWAClient,
        pipeline: ImagePipeline,
        offline: OfflineCoverStore? = nil,
        serverUnavailable: Bool = false,
        cacheHost: String? = nil
    ) {
        self.client = client
        self.pipeline = pipeline
        self.offline = offline
        self.serverUnavailable = serverUnavailable
        self.cacheHost = cacheHost
    }

    static func == (lhs: CoverLoader, rhs: CoverLoader) -> Bool {
        lhs.id == rhs.id
            && lhs.serverUnavailable == rhs.serverUnavailable
            && lhs.cacheHost == rhs.cacheHost
            && lhs.offline === rhs.offline
            && lhs.pipeline === rhs.pipeline
    }

    /// A pipeline with a memory cache and, when `diskCacheName` is given, a disk cache of the
    /// original image data (300 MB). Covers are keyed by `cacheKey`, not by URL, because the
    /// server sends `Cache-Control: no-cache` and has no cover version in its listing.
    static func makePipeline(diskCacheName: String?) -> ImagePipeline {
        var configuration = ImagePipeline.Configuration()
        configuration.imageCache = ImageCache(costLimit: 60 * 1024 * 1024)
        if let diskCacheName, let cache = try? DataCache(name: diskCacheName) {
            cache.sizeLimit = 300 * 1024 * 1024
            configuration.dataCache = cache
            configuration.dataCachePolicy = .storeOriginalData
        }
        return ImagePipeline(configuration: configuration)
    }

    /// Cache identity of one cover: server, book, size and the book's last modification (which
    /// changes when its metadata, and so possibly its cover, changes on the server).
    static func cacheKey(host: String, bookID: Int, resolution: CoverResolution, lastModified: Date?) -> String {
        let version = lastModified.map { String(Int($0.timeIntervalSince1970)) } ?? "0"
        return "cover/\(host)/\(bookID)/\(resolution.rawValue)/\(version)"
    }

    /// The request for a book's cover, `nil` when the book has none (the server would answer
    /// with its generic placeholder).
    func request(bookID: Int, hasCover: Bool, lastModified: Date?, resolution: CoverResolution) -> ImageRequest? {
        guard hasCover else { return nil }
        let client = self.client
        let host = cacheHost ?? client.configuration.baseURL.host() ?? ""
        let resolution = serverUnavailable && offline?.contains(host: host, bookID: bookID, lastModified: lastModified) == true
            ? .small : resolution
        let key = Self.cacheKey(host: host, bookID: bookID, resolution: resolution, lastModified: lastModified)
        let offline = resolution == .small ? self.offline : nil
        return ImageRequest(id: key, data: {
            // The same version of the same size: no need to ask the server.
            if let data = offline?.data(host: host, bookID: bookID, lastModified: lastModified) { return data }
            return try await client.coverData(bookID: bookID, resolution: resolution)
        })
    }
}

extension EnvironmentValues {
    /// The signed-in session's cover loader; covers show their placeholder without one.
    @Entry var coverLoader: CoverLoader?
}

/// A book cover at a fixed 2:3 frame: the image once loaded, otherwise the generated placeholder.
/// The frame never changes size, so cells do not jump when an image arrives.
struct BookCoverView: View {
    let bookID: Int
    let title: String
    let authors: String
    let hasCover: Bool
    let lastModified: Date?
    /// Display width in points; picks the server resolution.
    let width: CGFloat
    var cornerRadius: CGFloat = 6

    @Environment(\.coverLoader) private var loader
    @Environment(\.displayScale) private var displayScale

    init(book: BookListItem, width: CGFloat, cornerRadius: CGFloat = 6) {
        self.init(bookID: book.id, title: book.title, authors: book.authors, hasCover: book.hasCover,
                  lastModified: book.lastModified, width: width, cornerRadius: cornerRadius)
    }

    init(bookID: Int, title: String, authors: String, hasCover: Bool, lastModified: Date?, width: CGFloat, cornerRadius: CGFloat = 6) {
        self.bookID = bookID
        self.title = title
        self.authors = authors
        self.hasCover = hasCover
        self.lastModified = lastModified
        self.width = width
        self.cornerRadius = cornerRadius
    }

    var body: some View {
        let resolution = CoverResolution.fitting(pointWidth: width, scale: displayScale)
        let request = loader?.request(bookID: bookID, hasCover: hasCover, lastModified: lastModified, resolution: resolution)
        Color.clear
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay {
                if let request, let loader {
                    LazyImage(request: request) { state in
                        if let image = state.image {
                            image.resizable().scaledToFill()
                        } else if state.error != nil {
                            CoverPlaceholder(title: title, authors: authors)
                        } else {
                            CoverPlaceholder(title: title, authors: authors, showsText: false)
                        }
                    }
                    .pipeline(loader.pipeline)
                } else {
                    CoverPlaceholder(title: title, authors: authors)
                }
            }
            .clipShape(.rect(cornerRadius: cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
            }
            .accessibilityHidden(true)
    }
}

/// A generated cover for books without one: a colour derived from the title and author (the
/// same book always gets the same colour), the title and the author.
struct CoverPlaceholder: View {
    let title: String
    let authors: String
    var showsText = true

    var body: some View {
        let hue = Self.hue(for: title + "\u{1F}" + authors)
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                LinearGradient(
                    colors: [Color(hue: hue, saturation: 0.45, brightness: 0.62), Color(hue: hue, saturation: 0.55, brightness: 0.42)],
                    startPoint: .top, endPoint: .bottom
                )
                Rectangle()
                    .fill(.white.opacity(0.18))
                    .frame(width: max(2, proxy.size.width * 0.04))
                if showsText {
                    if proxy.size.width < 70 {
                        Text(Self.initials(title))
                            .font(.system(size: max(10, proxy.size.width * 0.32), weight: .semibold, design: .serif))
                            .foregroundStyle(.white.opacity(0.9))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        VStack(alignment: .leading, spacing: proxy.size.width * 0.06) {
                            Text(title)
                                .font(.system(size: proxy.size.width * 0.13, weight: .semibold, design: .serif))
                                .lineLimit(4)
                                .minimumScaleFactor(0.6)
                            Spacer(minLength: 0)
                            Text(authors)
                                .font(.system(size: proxy.size.width * 0.085))
                                .lineLimit(2)
                                .minimumScaleFactor(0.7)
                                .opacity(0.85)
                        }
                        .foregroundStyle(.white)
                        .padding(proxy.size.width * 0.1)
                        .padding(.leading, proxy.size.width * 0.04)
                        .dynamicTypeSize(.large) // sized from the frame, not the text size setting
                    }
                }
            }
        }
    }

    /// A stable hue in 0…1 from the text (FNV-1a; `hashValue` changes between launches).
    static func hue(for text: String) -> Double {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return Double(hash % 360) / 360
    }

    /// Up to two initials of the title's significant words.
    static func initials(_ title: String) -> String {
        let skip: Set<String> = ["the", "a", "an", "of", "and", "le", "la", "les", "der", "die", "das", "el", "los"]
        let words = title.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .filter { !skip.contains($0.lowercased()) }
        let letters = words.prefix(2).compactMap(\.first).map { String($0).uppercased() }
        return letters.isEmpty ? String(title.prefix(1)).uppercased() : letters.joined()
    }
}
