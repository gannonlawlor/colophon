import Foundation
import Nuke
import Observation
import Synchronization

/// The one way the app loads anything from an address that is not the user's server: the cover
/// images in metadata-provider results (Fetch Metadata, ISBN lookup, the editor's proposed cover,
/// wishlist items) and a cover address typed into the cover editor.
///
/// Such a request tells the provider's image host (Google, Amazon, …) the device's IP address and,
/// through the image address, which book was looked up. So, unless the user turns on
/// "Load Cover Previews from Providers" (Settings → Privacy, off by default), nothing is requested
/// from a provider's host until the user asks for that one image ("Load Preview", or typing an
/// address and tapping Load). Images already in this gate's cache are still shown.
///
/// Every request goes through `ProviderImageFetcher.fetch`, which checks the permission itself,
/// so a view that forgets to ask still cannot reach the network. `scripts/check-network-call-sites.py`
/// (run by `make test`) fails when any other file loads a remote resource (`AsyncImage`,
/// `URLSession.shared`, a new `URLSession`, …).
final class ProviderImageFetcher: Sendable {
    enum Refusal: Error, Equatable {
        /// Previews are off and the user has not asked for this image.
        case notAllowed
        case notAnImageAddress
        case status(Int)
    }

    private struct State {
        var automatic = false
        var approved: Set<URL> = []
    }

    let pipeline: ImagePipeline
    private let session: URLSession
    private let state = Mutex(State())

    /// `protocolClasses` are put in front of the session's own (tests record requests with them).
    init(diskCacheName: String?, protocolClasses: [AnyClass] = []) {
        let configuration = URLSessionConfiguration.ephemeral
        // Nothing of the user's server goes with these requests: no cookies, no shared cache.
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.httpAdditionalHeaders = ["Accept": "image/*"]
        configuration.protocolClasses = protocolClasses + (configuration.protocolClasses ?? [])
        session = URLSession(configuration: configuration)

        var pipelineConfiguration = ImagePipeline.Configuration()
        pipelineConfiguration.imageCache = ImageCache(costLimit: 20 * 1024 * 1024)
        if let diskCacheName, let cache = try? DataCache(name: diskCacheName) {
            cache.sizeLimit = 50 * 1024 * 1024
            pipelineConfiguration.dataCache = cache
            pipelineConfiguration.dataCachePolicy = .storeOriginalData
        }
        pipeline = ImagePipeline(configuration: pipelineConfiguration)
    }

    /// An `http(s)` address with a host, or `nil` (nothing to load).
    static func address(_ text: String?) -> URL? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
              let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host()?.isEmpty == false
        else { return nil }
        return url
    }

    var loadsAutomatically: Bool {
        get { state.withLock { $0.automatic } }
        set { state.withLock { $0.automatic = newValue } }
    }

    /// Whether a request for `url` may leave the device.
    func allows(_ url: URL) -> Bool {
        state.withLock { $0.automatic || $0.approved.contains(url) }
    }

    /// The user asked for this one image.
    func approve(_ url: URL) {
        _ = state.withLock { $0.approved.insert(url) }
    }

    /// The image request for `url`: from the cache only unless the request is allowed.
    func request(for url: URL) -> ImageRequest {
        let allowed = allows(url)
        return ImageRequest(id: "provider/\(url.absoluteString)", data: { [self] in try await fetch(url) },
                            options: allowed ? [] : [.returnCacheDataDontLoad])
    }

    /// The image data for `url` (cache first); throws `.notAllowed` rather than ask the host.
    func data(for url: URL) async throws -> Data {
        do {
            return try await pipeline.data(for: request(for: url)).0
        } catch {
            throw unwrap(error, url)
        }
    }

    /// The decoded image for `url` (cache first); throws `.notAllowed` rather than ask the host.
    func image(for url: URL) async throws -> PlatformImage {
        do {
            return try await pipeline.image(for: request(for: url))
        } catch {
            throw unwrap(error, url)
        }
    }

    /// Nuke wraps the fetch's own error; a cache miss while not allowed is a refusal.
    private func unwrap(_ error: ImagePipeline.Error, _ url: URL) -> any Error {
        if case .dataLoadingFailed(let inner) = error { return inner }
        if !allows(url) { return Refusal.notAllowed }
        return error
    }

    /// Whether the image for `url` is cached (shown even with previews off).
    func isCached(_ url: URL) -> Bool {
        let request = request(for: url)
        return pipeline.cache.containsCachedImage(for: request) || pipeline.cache.containsData(for: request)
    }

    /// The network fetch. Checks the permission again: nothing leaves without it.
    private func fetch(_ url: URL) async throws -> Data {
        guard allows(url) else { throw Refusal.notAllowed }
        guard Self.address(url.absoluteString) != nil else { throw Refusal.notAnImageAddress }
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw Refusal.status(http.statusCode)
        }
        return data
    }

    /// Forgets every cached image and every per-image permission (sign-out).
    func removeAll() {
        pipeline.cache.removeAll()
        _ = state.withLock { $0.approved.removeAll() }
    }
}

/// The observable face of `ProviderImageFetcher` for views: the setting, and which images the user
/// asked for, so views redraw when either changes.
@MainActor
@Observable
final class ProviderImageGate {
    static let defaultsKey = "privacy.loadProviderCoverPreviews"

    @ObservationIgnored let fetcher: ProviderImageFetcher
    @ObservationIgnored private let defaults: UserDefaults
    /// Bumped when the user approves an image, so views asking `allows` redraw.
    private var approvals = 0

    /// "Load Cover Previews from Providers". Off unless the user turned it on.
    var loadsAutomatically: Bool {
        didSet {
            fetcher.loadsAutomatically = loadsAutomatically
            defaults.set(loadsAutomatically, forKey: Self.defaultsKey)
        }
    }

    init(fetcher: ProviderImageFetcher, defaults: UserDefaults) {
        self.fetcher = fetcher
        self.defaults = defaults
        let stored = defaults.storedBool(forKey: Self.defaultsKey) ?? false
        loadsAutomatically = stored
        fetcher.loadsAutomatically = stored
    }

    var pipeline: ImagePipeline { fetcher.pipeline }

    func allows(_ url: URL) -> Bool {
        _ = approvals
        _ = loadsAutomatically
        return fetcher.allows(url)
    }

    func approve(_ url: URL) {
        fetcher.approve(url)
        approvals += 1
    }

    func request(for url: URL) -> ImageRequest { fetcher.request(for: url) }

    /// Cache, then (only if allowed) the provider's host.
    func data(for url: URL) async throws -> Data { try await fetcher.data(for: url) }

    /// Cache, then (only if allowed) the provider's host.
    func image(for url: URL) async throws -> PlatformImage { try await fetcher.image(for: url) }

    /// A deliberate load of one address the user asked for (Load Preview, a typed address).
    func loadRequested(_ url: URL) async throws -> Data {
        approve(url)
        return try await fetcher.data(for: url)
    }

    func removeAll() {
        fetcher.removeAll()
        approvals += 1
    }
}
