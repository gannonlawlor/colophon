import LibraryStore
@preconcurrency import ReadiumNavigator
import SwiftUI
import UIKit

/// The full-screen reader: the Readium navigator with Colophon's controls floating over the
/// page's margins, laid out as in Apple Books: close and title at the top, a scrubber and one
/// menu (contents, themes, Kobo sync) at the bottom. A tap on the page shows or hides them.
struct ReaderScreen: View {
    let book: ReaderBook
    @Environment(AppModel.self) private var app
    @State private var model: ReaderModel?

    var body: some View {
        Group {
            if let model {
                ReaderContent(model: model)
            } else {
                Color(.systemBackground)
            }
        }
        .onAppear {
            if model == nil {
                model = ReaderModel(book: book, center: app.reading, defaults: app.dependencies.preferences)
            }
        }
    }
}

private struct ReaderContent: View {
    @Bindable var model: ReaderModel
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var showsContents = false
    @State private var showsAppearance = false
    @State private var scrub: Double?
    @State private var closing = false

    private var dark: Bool {
        model.isComic
            ? model.preferences.isComicDark(for: systemScheme)
            : model.preferences.isDark(for: systemScheme)
    }

    private var prefersSystemColorScheme: Bool {
        model.isComic
            ? model.preferences.comicBackground == .auto
            : model.preferences.appearance == .auto
    }

    var body: some View {
        ZStack {
            Color(uiColor: model.backgroundColor).ignoresSafeArea()
            switch model.state {
            case .loading:
                ProgressView("Opening…")
                    .accessibilityIdentifier("reader.loading")
            case .failed(let message):
                ContentUnavailableView {
                    Label("Can’t Open Book", systemImage: "book.closed")
                } description: {
                    Text(message)
                } actions: {
                    Button("Close") { close() }
                        .accessibilityIdentifier("reader.close")
                }
                .accessibilityIdentifier("reader.error")
            case .ready:
                if let navigator = model.navigator {
                    NavigatorHost(navigator: navigator)
                        .ignoresSafeArea()
                        .accessibilityIdentifier("reader.content")
                        .accessibilityHidden(model.guided != nil)
                        .allowsHitTesting(model.guided == nil)
                }
                if let guided = model.guided {
                    GuidedLayer(model: model, guided: guided)
                        .transition(.opacity)
                }
            }
            if model.state == .ready {
                chrome
            }
            if AppConfiguration.exposesReaderDebug, model.state == .ready {
                let record = model.savedRecord
                Text("span=\(record?.koboSpanID ?? "-")|source=\(record?.koboSource ?? "-")|percent=\(Int((record?.progressPercent ?? -1).rounded()))|push=\(record?.needsPush == true)")
                    .font(.system(size: 6))
                    .opacity(0.05)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("reader.debug")
            }
        }
        .preferredColorScheme(prefersSystemColorScheme ? nil : (dark ? .dark : .light))
        .statusBarHidden(!model.chromeVisible && model.state == .ready)
        .persistentSystemOverlays(model.chromeVisible ? .automatic : .hidden)
        .task {
            model.colorScheme = systemScheme
            await model.open()
        }
        .onChange(of: systemScheme) { _, scheme in model.colorScheme = scheme }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background, .inactive:
                Task { await model.flush() }
            case .active:
                Task { await model.checkKobo() }
            @unknown default:
                break
            }
        }
        .sheet(isPresented: $showsContents) {
            ReaderContentsSheet(model: model) { showsContents = false }
        }
        .sheet(isPresented: $showsAppearance) {
            if model.isComic {
                ComicAppearanceSheet(model: model)
                    .presentationDetents([.medium, .large])
            } else {
                ReaderAppearanceSheet(model: model)
                    .presentationDetents([.medium])
            }
        }
    }

    // MARK: - Chrome

    @ViewBuilder private var chrome: some View {
        VStack(spacing: 0) {
            if model.chromeVisible {
                topBar
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let banner = model.banner {
                KoboBannerView(banner: banner, onAccept: { model.acceptBanner() }, onDismiss: { model.banner = nil })
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .transition(.opacity)
            }
            Spacer(minLength: 0)
            if model.chromeVisible {
                bottomBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.banner)
    }

    /// The close button and the book's title, floating over the top margin of the page (the
    /// navigator keeps its text clear of it: `ReaderChromeMetrics`).
    private var topBar: some View {
        HStack(spacing: 8) {
            Button { close() } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .frame(width: ReaderChromeMetrics.button, height: ReaderChromeMetrics.button)
                    .glassEffect(.regular.interactive(), in: .circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close Book")
            .accessibilityIdentifier("reader.close")
            Text(model.book.title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("reader.title")
            // Keeps the title centred; bookmarks will go here.
            Color.clear
                .frame(width: ReaderChromeMetrics.button, height: ReaderChromeMetrics.button)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .padding(.top, 2)
    }

    /// Contents, the appearance settings and the Kobo sync, behind one button.
    private var menuButton: some View {
        Menu {
            Button {
                showsContents = true
            } label: {
                Label(model.isComic ? "Pages" : "Contents", systemImage: "list.bullet")
                Text(percentText)
            }
            .accessibilityIdentifier("reader.contents")
            if !model.isPDF {
                Button {
                    showsAppearance = true
                } label: {
                    Label(
                        model.isComic ? "Comic Settings" : "Themes & Settings",
                        systemImage: model.isComic ? "slider.horizontal.3" : "textformat.size"
                    )
                }
                .accessibilityIdentifier("reader.appearance")
            }
            if let guided = model.guided, guided.canToggleWholePage {
                Button {
                    guided.toggleWholePage()
                } label: {
                    if guided.showsCurrentPageWhole {
                        Label("Show This Page’s Panels", systemImage: "rectangle.3.group")
                    } else {
                        Label("Show This Page Whole", systemImage: "rectangle.portrait")
                    }
                }
                .accessibilityIdentifier("reader.guided.wholePage")
            }
            Section(syncCaption) {
                if app.reading.syncsWithKobo {
                    Button {
                        Task { await model.checkKobo(manual: true) }
                    } label: {
                        Label("Sync Position with Kobo", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .accessibilityIdentifier("reader.syncKobo")
                }
            }
        } label: {
            Image(systemName: model.isCheckingKobo ? "arrow.triangle.2.circlepath" : "ellipsis")
                .font(.body.weight(.semibold))
                .symbolEffect(.rotate, isActive: model.isCheckingKobo)
                .frame(width: ReaderChromeMetrics.button, height: ReaderChromeMetrics.button)
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More")
        .accessibilityIdentifier("reader.more")
    }

    private var syncCaption: String {
        guard app.reading.syncsWithKobo else { return "Kobo sync is off (Settings → Kobo Sync)." }
        switch app.reading.koboLink {
        case .serverDisabled: return "The server’s Kobo sync is off."
        case .invalidToken: return "The server refused the Kobo token."
        case .failed(let message): return message
        case .off: return "Kobo sync is off."
        case .unknown, .linked:
            let precision = model.isKEPUB
                ? "Kobo edition: positions match your Kobo exactly."
                : "Positions sync by percentage (not the Kobo edition)."
            switch app.reading.positionSyncMode {
            case .whileReading: return precision
            case .onClose: return "\(precision) Sends when closing."
            case .manual: return "\(precision) Manual updates only."
            }
        }
    }

    /// A thin scrubber with the chapter and percentage under it, and the menu at the trailing
    /// edge, floating over the bottom margin of the page.
    private var bottomBar: some View {
        ZStack(alignment: .bottomTrailing) {
            VStack(spacing: 4) {
                ReaderScrubber(value: scrub ?? model.totalProgression, valueText: percentText) { value in
                    scrub = value
                } onCommit: { value in
                    model.go(toProgression: value)
                    scrub = nil
                }
                HStack(spacing: 4) {
                    if let caption = footerCaption, !caption.isEmpty {
                        Text(caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("·").accessibilityHidden(true)
                    }
                    Text(percentText)
                        .monospacedDigit()
                        .layoutPriority(1)
                        .accessibilityIdentifier("reader.percent")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: 260)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, ReaderChromeMetrics.button + 28)
            menuButton
                .padding(.trailing, 16)
            if model.canUseGuidedView {
                guidedButton
                    .padding(.leading, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.bottom, 4)
    }

    /// Turns Guided View on and off, opposite the menu.
    private var guidedButton: some View {
        let on = model.guided != nil
        return Button {
            withAnimation(.easeInOut(duration: 0.25)) { model.toggleGuidedView() }
        } label: {
            Image(systemName: on ? "rectangle.3.group.fill" : "rectangle.3.group")
                .font(.body.weight(.semibold))
                .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .frame(width: ReaderChromeMetrics.button, height: ReaderChromeMetrics.button)
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Guided View")
        .accessibilityValue(on ? "On" : "Off")
        .accessibilityHint("Reads the comic one panel at a time")
        .accessibilityIdentifier("reader.guidedView")
    }

    private var footerCaption: String? {
        if model.isComic, let scrub, model.totalPageCount > 0 {
            let page = min(model.totalPageCount, max(1, Int((scrub * Double(max(model.totalPageCount - 1, 0))).rounded()) + 1))
            return "Page \(page) of \(model.totalPageCount)"
        }
        if let panel = model.guided?.frame?.panelCaption, let page = model.chapterTitle {
            return "\(page) · \(panel)"
        }
        return model.chapterTitle
    }

    private var percentText: String {
        "\(Int(((scrub ?? model.totalProgression) * 100).rounded()))%"
    }

    private func close() {
        guard !closing else { return }
        closing = true
        Task {
            await model.flush(awaitPush: false)
            app.reading.presented = nil
        }
    }
}

/// Sizes of the reader's floating controls, and the room the page leaves for them.
enum ReaderChromeMetrics {
    static let button: CGFloat = 44

    /// The margins of the page: the safe area plus the height of the controls, so the close
    /// button and title above the text and the scrubber below it never cover a line. Less in
    /// landscape, where height is short.
    static func contentInset(safeArea: UIEdgeInsets, compactHeight: Bool) -> UIEdgeInsets {
        let top: CGFloat = compactHeight ? 40 : 54
        let bottom: CGFloat = compactHeight ? 44 : 58
        return UIEdgeInsets(top: max(safeArea.top, 16) + top, left: safeArea.left,
                            bottom: max(safeArea.bottom, 12) + bottom, right: safeArea.right)
    }
}

/// The position in the book as a thin bar: drag (or tap) along it to move. `onScrub` follows
/// the finger; `onCommit` is where it let go.
private struct ReaderScrubber: View {
    let value: Double
    let valueText: String
    let onScrub: (Double) -> Void
    let onCommit: (Double) -> Void
    @State private var dragging = false

    var body: some View {
        GeometryReader { geometry in
            let width = max(geometry.size.width, 1)
            let fraction = min(max(value, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.16))
                Capsule().fill(.primary.opacity(0.55))
                    .frame(width: max(dragging ? 10 : 6, width * fraction))
            }
            .frame(height: dragging ? 10 : 6)
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        dragging = true
                        onScrub(min(max(drag.location.x / width, 0), 1))
                    }
                    .onEnded { drag in
                        dragging = false
                        onCommit(min(max(drag.location.x / width, 0), 1))
                    }
            )
            .animation(.easeOut(duration: 0.15), value: dragging)
        }
        .frame(height: 28)
        .accessibilityRepresentation {
            Slider(value: Binding(get: { value }, set: { onCommit($0) }), in: 0...1, step: 0.05)
                .accessibilityLabel("Position in Book")
                .accessibilityValue(valueText)
        }
        .accessibilityIdentifier("reader.slider")
    }
}

/// Guided View over the navigator, with its first-time hint and progress while a page loads.
private struct GuidedLayer: View {
    let model: ReaderModel
    let guided: GuidedViewModel

    var body: some View {
        ZStack {
            SwiftUI.Color(uiColor: model.backgroundColor)
            if let frame = guided.frame {
                GuidedComicView(
                    frame: frame, pageCount: guided.pageCount, rightToLeft: model.isRightToLeft,
                    background: model.backgroundColor, onAction: { model.perform($0) }
                )
                if frame.image == nil {
                    ContentUnavailableView("Can’t Show This Page", systemImage: "photo.badge.exclamationmark")
                        .allowsHitTesting(false)
                }
            }
            if model.chromeVisible { shade.transition(.opacity) }
            if guided.isPreparing {
                ProgressView()
                    .controlSize(.large)
                    .accessibilityLabel("Loading Page")
            }
            if model.showsGuidedHint, guided.frame != nil {
                hint
            }
        }
        .ignoresSafeArea()
    }

    /// Keeps the title and the page number readable over the artwork, which goes to the edges here.
    private var shade: some View {
        let color = SwiftUI.Color(uiColor: model.backgroundColor)
        return VStack(spacing: 0) {
            LinearGradient(stops: [.init(color: color.opacity(0.9), location: 0), .init(color: color.opacity(0.75), location: 0.6), .init(color: color.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
                .frame(height: 150)
            Spacer(minLength: 0)
            LinearGradient(stops: [.init(color: color.opacity(0), location: 0), .init(color: color.opacity(0.75), location: 0.4), .init(color: color.opacity(0.9), location: 1)], startPoint: .top, endPoint: .bottom)
                .frame(height: 140)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var hint: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(model.isRightToLeft ? "Tap the left side for the next panel, the right side to go back." : "Tap the right side for the next panel, the left side to go back.", systemImage: "hand.tap")
            Label("Pinch to look around, then tap to return.", systemImage: "arrow.up.left.and.arrow.down.right")
            Label("Tap the middle for the controls.", systemImage: "slider.horizontal.below.rectangle")
            Button("Got It") { model.dismissGuidedHint() }
                .buttonStyle(.borderedProminent)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("reader.guided.hint.dismiss")
        }
        .font(.subheadline)
        .padding(20)
        .frame(maxWidth: 340)
        .background(.regularMaterial, in: .rect(cornerRadius: 24))
        .padding(24)
        .transition(.opacity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader.guided.hint")
    }
}

/// The message about the Kobo's position.
private struct KoboBannerView: View {
    let banner: ReaderModel.KoboBanner
    let onAccept: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .foregroundStyle(.tint)
            Text(message)
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let action {
                Button(action, action: onAccept)
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("reader.banner.action")
            }
            Button(action: onDismiss) {
                Image(systemName: "xmark").font(.caption.weight(.bold))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Dismiss")
            .accessibilityIdentifier("reader.banner.dismiss")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: .capsule)
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader.banner")
        .task(id: banner) {
            guard case .inStep = banner else { return }
            try? await Task.sleep(for: .seconds(3))
            onDismiss()
        }
    }

    private var message: String {
        switch banner {
        case .moved(let description, _): "Opened where your Kobo is: \(description)."
        case .offer(let description, _): "Your Kobo is at \(description)."
        case .inStep: "In step with your Kobo."
        }
    }

    private var action: String? {
        switch banner {
        case .moved(_, let previous): previous == nil ? nil : "Go Back"
        case .offer: "Go There"
        case .inStep: nil
        }
    }
}

/// Hosts the Readium navigator's view controller.
private struct NavigatorHost: UIViewControllerRepresentable {
    let navigator: UIViewController

    func makeUIViewController(context: Context) -> ReaderHostController {
        ReaderHostController(navigator: navigator)
    }

    func updateUIViewController(_ controller: ReaderHostController, context: Context) {}
}

/// A plain parent so the navigator sits in the responder chain (text selection menus).
final class ReaderHostController: UIViewController {
    let navigator: UIViewController

    init(navigator: UIViewController) {
        self.navigator = navigator
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(navigator)
        navigator.view.frame = view.bounds
        navigator.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(navigator.view)
        navigator.didMove(toParent: self)
    }
}

/// The table of contents.
private struct ReaderContentsSheet: View {
    let model: ReaderModel
    let dismiss: () -> Void

    var body: some View {
        NavigationStack {
            List(model.toc) { entry in
                Button {
                    model.go(to: entry)
                    dismiss()
                } label: {
                    HStack {
                        Text(entry.title)
                            .padding(.leading, CGFloat(entry.level) * 16)
                            .foregroundStyle(.primary)
                        Spacer()
                        if isCurrent(entry) {
                            Image(systemName: "bookmark.fill").foregroundStyle(.tint).font(.caption)
                        }
                    }
                }
                .accessibilityIdentifier("reader.toc.entry")
            }
            .navigationTitle(model.isComic ? "Pages" : "Contents")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: dismiss)
                }
            }
            .overlay {
                if model.toc.isEmpty {
                    ContentUnavailableView(model.isComic ? "No Pages" : "No Contents", systemImage: "list.bullet")
                }
            }
        }
        .accessibilityIdentifier("reader.toc")
    }

    private func isCurrent(_ entry: ReaderModel.TOCEntry) -> Bool {
        guard let href = model.locator?.href.string else { return false }
        return KoboPosition.normalise(entry.link.href) == KoboPosition.normalise(href)
    }
}

/// Theme, type and layout.
private struct ReaderAppearanceSheet: View {
    @Bindable var model: ReaderModel

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Theme", selection: $model.preferences.appearance) {
                        ForEach(ReaderPreferences.Appearance.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("reader.theme")
                }
                Section("Text") {
                    HStack {
                        Button {
                            model.preferences.fontSize = max(ReaderPreferences.fontSizeRange.lowerBound,
                                                             model.preferences.fontSize - ReaderPreferences.fontSizeStep)
                        } label: {
                            Image(systemName: "textformat.size.smaller").frame(maxWidth: .infinity)
                        }
                        .accessibilityLabel("Smaller Text")
                        .accessibilityIdentifier("reader.smaller")
                        Text("\(Int((model.preferences.fontSize * 100).rounded()))%")
                            .monospacedDigit()
                            .frame(width: 64)
                            .accessibilityIdentifier("reader.fontSize")
                        Button {
                            model.preferences.fontSize = min(ReaderPreferences.fontSizeRange.upperBound,
                                                             model.preferences.fontSize + ReaderPreferences.fontSizeStep)
                        } label: {
                            Image(systemName: "textformat.size.larger").frame(maxWidth: .infinity)
                        }
                        .accessibilityLabel("Larger Text")
                        .accessibilityIdentifier("reader.larger")
                    }
                    .buttonStyle(.borderless)
                    Picker("Font", selection: $model.preferences.typeface) {
                        ForEach(ReaderPreferences.Typeface.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Line Spacing", selection: $model.preferences.spacing) {
                        ForEach(ReaderPreferences.Spacing.allCases) { Text($0.title).tag($0) }
                    }
                }
                Section("Layout") {
                    LabeledContent("Margins") {
                        Slider(value: $model.preferences.margins, in: ReaderPreferences.marginRange, step: 0.25)
                            .frame(maxWidth: 200)
                    }
                    Toggle("Scroll Instead of Pages", isOn: $model.preferences.scroll)
                        .accessibilityIdentifier("reader.scroll")
                }
                Section {
                    Button("Reset to Book’s Style") { model.preferences = ReaderPreferences(appearance: model.preferences.appearance) }
                }
            }
            .navigationTitle("Themes & Settings")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// Comic and manga layout settings: per-book reading direction, fit, spreads, scroll, and background.
private struct ComicAppearanceSheet: View {
    @Bindable var model: ReaderModel
    @Environment(\.dismiss) private var dismiss

    private var autoDirectionNote: String {
        model.publicationDeclaresRTL
            ? "Auto uses this comic’s metadata (Right to Left)."
            : "Auto uses this comic’s metadata (Left to Right by default). Saved per comic."
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Direction", selection: $model.comicDirection) {
                        ForEach(ReaderPreferences.ComicDirection.allCases) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("reader.comic.direction")
                } header: {
                    Text("Reading Direction")
                } footer: {
                    Text(autoDirectionNote)
                }
                if model.canUseGuidedView {
                    Section {
                        Toggle("Guided View", isOn: Binding(get: { model.guided != nil }, set: { _ in model.toggleGuidedView() }))
                            .accessibilityIdentifier("reader.comic.guided")
                        Picker("Show Full Page", selection: $model.preferences.guidedFullPage) {
                            ForEach(GuidedFullPage.allCases) { Text($0.title).tag($0) }
                        }
                        .accessibilityIdentifier("reader.comic.guidedFullPage")
                    } header: {
                        Text("Guided View")
                    } footer: {
                        Text("Reads one panel at a time. Colophon finds the panels on this device; pages where it can’t be sure of them are shown whole.")
                    }
                }
                Section(model.guided == nil ? "Layout" : "Layout Outside Guided View") {
                    Picker("Page Fit", selection: $model.preferences.comicFit) {
                        ForEach(ReaderPreferences.ComicFit.allCases) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("reader.comic.fit")
                    Toggle("Continuous Vertical Scroll", isOn: $model.preferences.comicScroll)
                        .accessibilityIdentifier("reader.comic.scroll")
                    if !model.preferences.comicScroll {
                        Picker("Page Spread", selection: $model.preferences.comicSpread) {
                            ForEach(ReaderPreferences.ComicSpread.allCases) { Text($0.title).tag($0) }
                        }
                        .accessibilityIdentifier("reader.comic.spread")
                        if model.preferences.comicSpread != .single {
                            Toggle("Keep Cover Alone", isOn: $model.preferences.comicOffsetFirstPage)
                                .accessibilityIdentifier("reader.comic.offsetFirstPage")
                        }
                    }
                }
                Section("Background") {
                    Picker("Background", selection: $model.preferences.comicBackground) {
                        ForEach(ReaderPreferences.ComicBackground.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("reader.comic.background")
                }
                Section {
                    Button("Reset Comic Settings") {
                        model.comicDirection = .auto
                        model.preferences.comicFit = .page
                        model.preferences.comicSpread = .auto
                        model.preferences.comicOffsetFirstPage = true
                        model.preferences.comicBackground = .black
                        model.preferences.comicScroll = false
                        model.preferences.guidedFullPage = .never
                    }
                }
            }
            .navigationTitle("Comic Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("reader.comic.done")
                }
            }
        }
    }
}
