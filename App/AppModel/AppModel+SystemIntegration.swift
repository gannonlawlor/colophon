import CoreSpotlight
import Foundation
import LibraryStore

/// Widgets, Spotlight and links: kept current after each sync, cleared on sign-out.
extension AppModel {
    /// Rebuilds the widget snapshot and the Spotlight index from the store (both skip work when
    /// nothing changed). Synthetic stress libraries and unit-test hosts are never exported.
    func updateSystemIntegration() {
        guard !AppConfiguration.isRunningUnitTests, AppConfiguration.syntheticBookCount == 0,
              !AppConfiguration.signedOutPreview else { return }
        let store = self.store
        let defaults = dependencies.preferences
        let writer = widgetWriter
        Task.detached(priority: .utility) {
            await writer?.update(store: store)
            await SpotlightIndexer.live.update(store: store, defaults: defaults)
        }
    }

    func clearSystemIntegration() async {
        guard !AppConfiguration.signedOutPreview else { return }
        widgetWriter?.clear()
        await SpotlightIndexer.live.removeAll(defaults: dependencies.preferences)
    }

    private var widgetWriter: WidgetSnapshotWriter? {
        guard let folder = RecentlyAddedSnapshot.folder(appGroup: AppConfiguration.appGroup) else { return nil }
        let client = session?.client
        let reachability = self.reachability
        return WidgetSnapshotWriter(folder: folder, coverData: { bookID in
            guard let client, await reachability.isAvailable else { return nil }
            return try? await client.coverData(bookID: bookID, resolution: .small)
        })
    }

    /// A `colophon://` link. Returns whether it was understood.
    @discardableResult
    func open(_ url: URL) -> Bool {
        guard let link = DeepLink(url) else { return false }
        link.open(in: navigator, store: store)
        return true
    }

    /// A Spotlight result was opened.
    func continueSpotlight(_ activity: NSUserActivity) {
        guard let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
              let bookID = SpotlightIndexer.bookID(from: identifier) else { return }
        navigator.openBook(bookID)
    }
}
