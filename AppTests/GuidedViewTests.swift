import CoreGraphics
import Foundation
import LibraryStore
import PanelKit
@preconcurrency import ReadiumNavigator
@preconcurrency import ReadiumShared
import Testing
import UIKit
@testable import Colophon

/// Drawn comic pages: black-framed panels with some artwork on white paper.
@MainActor
enum DrawnComic {
    /// `rows` of `columns` panels each.
    static func page(rows: Int, columns: Int, width: Int = 800, height: Int = 1200) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: width, height: height)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let margin: CGFloat = 40, gutter: CGFloat = 24
            let w = (size.width - 2 * margin - gutter * CGFloat(columns - 1)) / CGFloat(columns)
            let h = (size.height - 2 * margin - gutter * CGFloat(rows - 1)) / CGFloat(rows)
            for row in 0..<rows {
                for column in 0..<columns {
                    let box = CGRect(x: margin + CGFloat(column) * (w + gutter), y: margin + CGFloat(row) * (h + gutter), width: w, height: h)
                    UIColor(hue: CGFloat(row * columns + column) / CGFloat(rows * columns), saturation: 0.7, brightness: 0.7, alpha: 1).setFill()
                    ctx.fill(box)
                    UIColor.black.setStroke()
                    ctx.cgContext.setLineWidth(6)
                    ctx.cgContext.stroke(box.insetBy(dx: 3, dy: 3))
                }
            }
        }
        return image.pngData()!
    }

    static func blank() -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 800, height: 1200), format: format).image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 800, height: 1200))
        }.pngData()!
    }
}

@Suite("Guided View steps and camera")
struct GuidedStepTests {
    private let two = PanelLayout(panels: [CGRect(x: 0, y: 0, width: 1, height: 0.5), CGRect(x: 0, y: 0.5, width: 1, height: 0.5)], confidence: 1)

    @Test func fullPageOptionsAddTheWholePage() {
        let panels = two.panels.map(GuidedStep.panel)
        #expect(GuidedStep.steps(for: two, fullPage: .never, showWhole: false) == panels)
        #expect(GuidedStep.steps(for: two, fullPage: .before, showWhole: false) == [.page] + panels)
        #expect(GuidedStep.steps(for: two, fullPage: .after, showWhole: false) == panels + [.page])
        #expect(GuidedStep.steps(for: two, fullPage: .after, showWhole: true) == [.page])
        #expect(GuidedStep.steps(for: PanelLayout(panels: [], confidence: 0), fullPage: .before, showWhole: false) == [.page], "a page without panels is one stop, not two")
    }

    @Test func cameraFitsAPanelOnTheScreen() {
        let image = CGSize(width: 2000, height: 3000), viewport = CGSize(width: 400, height: 800)
        let fitted = GuidedCamera.fittedSize(image: image, viewport: viewport)
        #expect(fitted == CGSize(width: 400, height: 600))
        for panel in [CGRect(x: 0.05, y: 0.05, width: 0.4, height: 0.2), CGRect(x: 0.5, y: 0.1, width: 0.2, height: 0.8), CGRect(x: 0.02, y: 0.7, width: 0.96, height: 0.25)] {
            let camera = GuidedCamera.framing(.panel(panel), image: image, viewport: viewport, displayScale: 3)
            #expect(abs(camera.center.x - panel.midX) < 0.0001 && abs(camera.center.y - panel.midY) < 0.0001)
            #expect(camera.scale >= 1)
            #expect(panel.width * fitted.width * camera.scale <= viewport.width + 0.01)
            #expect(panel.height * fitted.height * camera.scale <= viewport.height + 0.01)
        }
        #expect(GuidedCamera.framing(.page, image: image, viewport: viewport, displayScale: 3) == GuidedCamera())
        #expect(GuidedCamera.framing(.panel(CGRect(x: 0, y: 0, width: 0.5, height: 0.5)), image: .zero, viewport: viewport, displayScale: 3) == GuidedCamera(), "no image, no crash")
    }

    @Test func smallScansAreNotEnlargedWithoutLimit() {
        // 300 pixels across 400 points at 3x: already 4 screen pixels per image pixel.
        let camera = GuidedCamera.framing(.panel(CGRect(x: 0.4, y: 0.4, width: 0.1, height: 0.1)), image: CGSize(width: 300, height: 450), viewport: CGSize(width: 400, height: 800), displayScale: 3)
        #expect(camera.scale == 1)
    }

    @Test func pinchingKeepsThePointUnderTheFingers() {
        let fitted = CGSize(width: 400, height: 600), anchor = CGPoint(x: 80, y: -50)
        let before = GuidedCamera(center: CGPoint(x: 0.5, y: 0.5), scale: 1.5)
        let after = before.zoomed(by: 2, around: anchor, fitted: fitted, maximumScale: 8)
        func point(_ camera: GuidedCamera) -> CGPoint {
            CGPoint(x: camera.center.x + anchor.x / fitted.width / camera.scale, y: camera.center.y + anchor.y / fitted.height / camera.scale)
        }
        #expect(after.scale == 3)
        #expect(abs(point(before).x - point(after).x) < 0.0001 && abs(point(before).y - point(after).y) < 0.0001)
        #expect(before.zoomed(by: 100, around: anchor, fitted: fitted, maximumScale: 5).scale == 5)
        #expect(before.zoomed(by: 0.01, around: anchor, fitted: fitted, maximumScale: 5).scale == 1)
        #expect(GuidedCamera(center: CGPoint(x: 3, y: -2), scale: 2).clamped(maximumScale: 5).center == CGPoint(x: 1, y: 0))
    }
}

@MainActor
@Suite("Guided View model")
struct GuidedViewModelTests {
    private func model(
        _ pages: [Data?], direction: PanelKit.ReadingDirection = .leftToRight, fullPage: GuidedFullPage = .never,
        whole: Set<Int> = [], cache: PanelCache? = nil, onWhole: @escaping @MainActor (Set<Int>) -> Void = { _ in }
    ) -> GuidedViewModel {
        GuidedViewModel(pageCount: pages.count, direction: direction, fullPage: fullPage, wholePages: whole, cache: cache, read: { pages[$0] }, onWholePagesChange: onWhole)
    }

    @Test func stepsThroughPanelsAndPagesBothWays() async {
        let model = model([DrawnComic.page(rows: 2, columns: 1), DrawnComic.blank(), DrawnComic.page(rows: 2, columns: 2)])
        await model.go(toPage: 0)
        var seen: [String] = []
        func note() { seen.append("\(model.frame!.page):\(model.frame!.panelCaption ?? "whole")") }
        note()
        while await model.advance() { note() }
        let forward = ["0:Panel 1 of 2", "0:Panel 2 of 2", "1:whole", "2:Panel 1 of 4", "2:Panel 2 of 4", "2:Panel 3 of 4", "2:Panel 4 of 4"]
        #expect(seen == forward)
        #expect(model.isAtEnd)
        seen = []
        note()
        while await model.goBack() { note() }
        #expect(seen == forward.reversed(), "going back enters a page at its last panel")
        #expect(model.frame?.page == 0 && model.frame?.index == 0)
    }

    @Test func rightToLeftStartsAtTheTopRight() async throws {
        let model = model([DrawnComic.page(rows: 2, columns: 2)], direction: .rightToLeft)
        await model.go(toPage: 0)
        let frame = try #require(model.frame)
        guard case .panel(let first) = frame.step else { Issue.record("no panel"); return }
        #expect(first.midX > 0.5 && first.midY < 0.5)
        // Changing the direction stays on the same panel.
        model.direction = .leftToRight
        #expect(model.frame?.step == .panel(first))
        #expect(model.frame?.index == 1)
    }

    @Test func fullPageOptionChangesTheStopsInPlace() async {
        let model = model([DrawnComic.page(rows: 2, columns: 1)])
        await model.go(toPage: 0, entry: .last)
        let step = model.frame?.step
        model.fullPage = .before
        #expect(model.frame?.steps.count == 3)
        #expect(model.frame?.step == step)
        #expect(model.frame?.panelCaption == "Panel 2 of 2", "the full page is not counted as a panel")
    }

    @Test func wholePageToggleIsRemembered() async {
        var saved: Set<Int>?
        let model = model([DrawnComic.page(rows: 2, columns: 1), DrawnComic.blank()], onWhole: { saved = $0 })
        await model.go(toPage: 0)
        #expect(model.canToggleWholePage && !model.showsCurrentPageWhole)
        model.toggleWholePage()
        #expect(model.frame?.steps == [.page] && model.showsCurrentPageWhole)
        #expect(saved == [0])
        model.toggleWholePage()
        #expect(model.frame?.steps.count == 2)
        #expect(saved == [])
        await model.go(toPage: 1)
        #expect(!model.canToggleWholePage, "nothing to choose on a page without panels")
    }

    @Test func unreadablePageIsAStopToo() async {
        let model = model([Data("not an image".utf8), nil, DrawnComic.page(rows: 2, columns: 1)])
        await model.go(toPage: 0)
        #expect(model.frame?.image == nil && model.frame?.steps == [.page])
        await model.advance()
        #expect(model.frame?.page == 1 && model.frame?.image == nil)
        await model.advance()
        #expect(model.frame?.page == 2 && model.frame?.image != nil)
    }

    @Test func outOfRangeEntriesAreClamped() async {
        let model = model([DrawnComic.page(rows: 2, columns: 1)])
        await model.go(toPage: 9, entry: .step(40))
        #expect(model.frame?.page == 0 && model.frame?.index == 1)
        await model.go(toPage: -3, entry: .step(-1))
        #expect(model.frame?.page == 0 && model.frame?.index == 0)
    }

    @Test func theLatestJumpWins() async {
        let model = model((0..<8).map { _ in DrawnComic.page(rows: 2, columns: 1) })
        await model.go(toPage: 0)
        async let first: Void = model.go(toPage: 4)
        async let second: Void = model.go(toPage: 7)
        _ = await (first, second)
        // Which request started last is up to the scheduler; the page on the screen must be one of
        // them, with its own picture, and nothing may still be loading.
        #expect([4, 7].contains(model.frame?.page ?? -1))
        #expect(model.frame?.image != nil)
        #expect(!model.isPreparing)
    }

    @Test func panelCacheOutlivesTheModelButNotTheFile() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("panel-cache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let comic = dir.appendingPathComponent("book.cbz")
        try Data("one".utf8).write(to: comic)
        let layout = PanelLayout(panels: [CGRect(x: 0, y: 0, width: 1, height: 0.25), CGRect(x: 0, y: 0.25, width: 1, height: 0.75)], confidence: 0.75)
        await PanelCache(comic: comic).store(layout, page: 3)
        #expect(await PanelCache(comic: comic).layout(page: 3) == layout)
        #expect(await PanelCache(comic: comic).layout(page: 4) == nil)
        // The model uses what is stored instead of looking again.
        let model = model([nil, nil, nil, DrawnComic.blank()], cache: PanelCache(comic: comic))
        await model.go(toPage: 3)
        #expect(model.frame?.steps == layout.panels.map(GuidedStep.panel))
        // Another file: found again.
        try Data("another comic".utf8).write(to: comic)
        #expect(await PanelCache(comic: comic).layout(page: 3) == nil)
        // A damaged cache is no obstacle.
        try Data("{".utf8).write(to: dir.appendingPathComponent("panels.json"))
        #expect(await PanelCache(comic: comic).layout(page: 3) == nil)
    }
}

@MainActor
@Suite("Guided View in the reader")
struct GuidedReaderTests {
    /// A comic of three pages (2 panels, none, 4 panels) in a temporary directory.
    @MainActor
    private final class Fixture {
        let dir: URL
        let suite = "guided-\(UUID().uuidString)"
        let defaults: UserDefaults
        let store: LibraryStore
        let center: ReadingCenter
        let book: ReaderBook

        init() throws {
            dir = FileManager.default.temporaryDirectory.appendingPathComponent("guided-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("book.cbz")
            let writer = try StoredZipWriter(url: url)
            try writer.addStoredEntry(path: "001.png", data: DrawnComic.page(rows: 2, columns: 1))
            try writer.addStoredEntry(path: "002.png", data: DrawnComic.blank())
            try writer.addStoredEntry(path: "003.png", data: DrawnComic.page(rows: 2, columns: 2))
            try writer.finish()
            defaults = UserDefaults(suiteName: suite)!
            store = try LibraryStore.inMemory()
            _ = try store.upsertBooks([
                BookInput(id: 7, uuid: "comic-7", title: "Comic", titleSort: "Comic",
                          authors: ["Author"], authorSort: "Author", dateAdded: Date(timeIntervalSince1970: 1_800_000_000)),
            ])
            center = ReadingCenter(store: store, files: BookFileStore(root: dir), defaults: defaults)
            book = ReaderBook(bookID: 7, uuid: "comic-7", title: "Comic", authors: "Author", format: "CBZ", fileURL: url)
        }

        func open() async -> ReaderModel {
            let model = ReaderModel(book: book, center: center, defaults: defaults)
            await model.open()
            return model
        }

        func cleanUp() {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
    }

    private func wait(_ what: Comment, until done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(25)) }
        #expect(done(), what)
    }

    @Test func turnsOnStepsAndLeavesOnTheSamePage() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let model = await fixture.open()
        #expect(model.canUseGuidedView)
        #expect(model.guided == nil, "off until asked for")

        model.toggleGuidedView()
        #expect(model.showsGuidedHint)
        try await wait("first panel") { model.guided?.frame != nil }
        #expect(model.guided?.frame?.panelCaption == "Panel 1 of 2")

        model.perform(.forward)
        #expect(!model.showsGuidedHint && !model.chromeVisible)
        try await wait("second panel") { model.guided?.frame?.index == 1 }
        #expect(model.chapterTitle == "Page 1 of 3")
        model.perform(.controls)
        #expect(model.chromeVisible)
        model.perform(.forward)
        try await wait("next page") { model.guided?.frame?.page == 1 }
        #expect(model.chapterTitle == "Page 2 of 3")

        // The navigator's own reports are ignored meanwhile.
        let first = try #require(await model.publication?.locate(model.publication!.readingOrder[0]))
        model.navigatorDidMove(to: first)
        #expect(model.chapterTitle == "Page 2 of 3")

        model.toggleGuidedView()
        try await wait("left") { model.guided == nil }
        #expect(model.chapterTitle == "Page 2 of 3")
        #expect(!ReaderPreferences.usesGuidedView(for: 7, in: fixture.defaults))
        model.toggleGuidedView()
        #expect(!model.showsGuidedHint, "the hint is shown once")
    }

    @Test func reopensAtTheSamePanel() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let model = await fixture.open()
        model.toggleGuidedView()
        try await wait("ready") { model.guided?.frame != nil }
        model.go(toProgression: 1)
        try await wait("last page") { model.guided?.frame?.page == 2 }
        model.perform(.forward)
        try await wait("panel 2") { model.guided?.frame?.index == 1 }
        await model.flush()

        let again = await fixture.open()
        try await wait("reopened") { again.guided?.frame != nil }
        #expect(again.guided?.frame?.page == 2)
        #expect(again.guided?.frame?.panelCaption == "Panel 2 of 4")
    }

    @Test func finishedOnlyAtTheLastPanelAndPanelsAloneAreNotSent() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let model = await fixture.open()
        model.toggleGuidedView()
        try await wait("ready") { model.guided?.frame != nil }
        model.go(toProgression: 1)
        try await wait("last page") { model.guided?.frame?.page == 2 }
        await model.flush()
        #expect(model.savedRecord?.status == .reading)
        #expect(model.savedRecord?.progressPercent == 100)
        let sent = model.savedRecord?.localUpdatedAt

        model.perform(.forward)
        try await wait("panel 2") { model.guided?.frame?.index == 1 }
        await model.flush()
        #expect(model.savedRecord?.localUpdatedAt == sent, "another panel of the same page is no news for the Kobo")
        let saved = try #require(model.savedRecord?.locatorJSON)
        #expect(ReaderModel.panel(in: try #require(try Locator(jsonString: saved))) == 1, "but it is saved here")

        for index in 2...3 {
            model.perform(.forward)
            try await wait("panel \(index + 1)") { model.guided?.frame?.index == index }
        }
        await model.flush()
        #expect(model.savedRecord?.status == .finished)

        // At the end another tap brings the controls back.
        #expect(!model.chromeVisible)
        model.perform(.forward)
        try await wait("controls") { model.chromeVisible }

        // Going back a panel does not unfinish the comic.
        model.perform(.backward)
        try await wait("back") { model.guided?.frame?.index == 2 }
        await model.flush()
        #expect(model.savedRecord?.status == .finished)
    }

    @Test func contentsAndSettingsWorkInGuidedView() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let model = await fixture.open()
        model.toggleGuidedView()
        try await wait("ready") { model.guided?.frame != nil }
        model.go(to: model.toc[2])
        try await wait("page 3") { model.guided?.frame?.page == 2 }
        #expect(model.guided?.frame?.index == 0)
        model.preferences.guidedFullPage = .before
        #expect(model.guided?.frame?.steps.count == 5)
        #expect(ReaderPreferences.load(from: fixture.defaults).guidedFullPage == .before)
        model.comicDirection = .rtl
        #expect(model.isRightToLeft)
        #expect(model.guided?.direction == .rightToLeft)
        model.guided?.toggleWholePage()
        #expect(ReaderPreferences.guidedWholePages(for: 7, in: fixture.defaults) == [2])
    }

    @Test func newComicsOpenAsTheLastOneWasRead() throws {
        let suite = "guided-prefs-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(!ReaderPreferences.usesGuidedView(for: 1, in: defaults))
        ReaderPreferences.saveUsesGuidedView(true, for: 1, in: defaults)
        #expect(ReaderPreferences.usesGuidedView(for: 2, in: defaults))
        ReaderPreferences.saveUsesGuidedView(false, for: 2, in: defaults)
        #expect(ReaderPreferences.usesGuidedView(for: 1, in: defaults), "each comic keeps its own")
        #expect(!ReaderPreferences.usesGuidedView(for: 3, in: defaults))
    }

    @Test func viewFramesThePanelAndReturnsAfterLookingAround() async throws {
        let guided = GuidedViewModel(pageCount: 1, direction: .leftToRight, fullPage: .never, read: { _ in DrawnComic.page(rows: 2, columns: 2) })
        await guided.go(toPage: 0)
        let view = GuidedComicUIView(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        view.pageCount = 1
        view.show(try #require(guided.frame))
        view.layoutIfNeeded()
        guard case .panel(let first)? = guided.frame?.step else { Issue.record("no panel"); return }
        #expect(abs(view.camera.center.x - first.midX) < 0.001)
        #expect(view.camera.scale > 1.5)
        #expect(view.accessibilityValue == "Panel 1 of 4, Page 1 of 1")
        // Rotation frames the same panel again.
        view.frame = CGRect(x: 0, y: 0, width: 800, height: 400)
        view.layoutIfNeeded()
        #expect(abs(view.camera.center.y - first.midY) < 0.001)
        #expect(view.camera.scale > 1)
        var actions: [GuidedComicView.Action] = []
        view.onAction = { actions.append($0) }
        view.accessibilityIncrement()
        view.accessibilityDecrement()
        #expect(actions == [.forward, .backward])
    }
}
