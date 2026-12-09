#if SHELFMARK
import Foundation

/// What the connected user may do, resolved from the request policy, the release sources and
/// the user's role. The server enforces all of this; the app uses it to offer the right action
/// ("Download" vs "Request") and to hide what would only fail.
public struct ShelfmarkCapabilities: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        /// Queue the release.
        case download
        /// Ask an admin for this release.
        case requestRelease
        /// Ask an admin for the book (they pick the release).
        case requestBook
        /// Not allowed.
        case unavailable
    }

    public var isAdmin: Bool
    public var policy: ShelfmarkRequestPolicy?
    public var sources: [ShelfmarkReleaseSource]
    /// `auth_mode: none` servers bypass the policy (everyone is admin there).
    public var policyBypassed: Bool

    public init(isAdmin: Bool, policy: ShelfmarkRequestPolicy?, sources: [ShelfmarkReleaseSource], policyBypassed: Bool = false) {
        self.isAdmin = isAdmin
        self.policy = policy
        self.sources = sources
        self.policyBypassed = policyBypassed
    }

    private var bypass: Bool { isAdmin || policyBypassed || policy?.isAdmin == true }
    private var requestsEnabled: Bool { policy?.requestsEnabled ?? false }

    /// Enabled sources that offer this content type.
    public func enabledSources(for contentType: ShelfmarkContentType = .ebook) -> [ShelfmarkReleaseSource] {
        sources.filter { $0.enabled && ($0.supportedContentTypes.isEmpty || $0.supportedContentTypes.contains(contentType)) }
    }

    /// The policy mode for releases from `source`.
    public func mode(source: String, contentType: ShelfmarkContentType = .ebook) -> ShelfmarkPolicyMode {
        if bypass { return .download }
        guard let policy else { return .download }
        if let entry = policy.sourceModes.first(where: { $0.source == source }), let mode = entry.modes[contentType] {
            return mode
        }
        return policy.defaults[contentType] ?? .download
    }

    /// The best mode the user has for this book across enabled sources (the content-type default
    /// when none is enabled).
    public func bookMode(contentType: ShelfmarkContentType = .ebook) -> ShelfmarkPolicyMode {
        if bypass { return .download }
        let modes = enabledSources(for: contentType).map { mode(source: $0.name, contentType: contentType) }
        if let best = modes.max() { return best }
        return policy?.defaults[contentType] ?? .download
    }

    /// Whether "Find Releases" makes sense: some enabled source the user may list from.
    public func canSearchReleases(contentType: ShelfmarkContentType = .ebook) -> Bool {
        guard !enabledSources(for: contentType).isEmpty else { return false }
        return bookMode(contentType: contentType) >= .requestRelease
    }

    /// Whether the user can ask for the book without picking a release.
    public func canRequestBook(contentType: ShelfmarkContentType = .ebook) -> Bool {
        guard !bypass, requestsEnabled else { return false }
        return bookMode(contentType: contentType) == .requestBook
    }

    /// What choosing this release does.
    public func action(for release: ShelfmarkRelease, contentType: ShelfmarkContentType = .ebook) -> Action {
        switch mode(source: release.source, contentType: release.contentType ?? contentType) {
        case .download: return .download
        case .requestRelease: return requestsEnabled ? .requestRelease : .unavailable
        case .requestBook: return requestsEnabled ? .requestBook : .unavailable
        default: return .unavailable
        }
    }

    /// Admins review other users' requests.
    public var canReviewRequests: Bool { isAdmin && requestsEnabled }
    /// Non-admins see their own requests when the feature is on.
    public var hasRequests: Bool { requestsEnabled && !policyBypassed }
    /// Everything in queue is the user's own (admins see everyone's).
    public var seesAllDownloads: Bool { isAdmin || policyBypassed }
}
#endif
