import LibraryStore
@preconcurrency import ReadiumNavigator
import SwiftUI
import UIKit

/// The full-screen reader: the Readium navigator with Colophon's controls over it.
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

    private var dark: Bool { model.preferences.isDark(for: systemScheme) }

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
        .preferredColorScheme(model.preferences.appearance == .auto ? nil : (dark ? .dark : .light))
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
            ReaderAppearanceSheet(model: model)
                .presentationDetents([.medium])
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

    private var topBar: some View {
        HStack(spacing: 12) {
            Button { close() } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Close Book")
            .accessibilityIdentifier("reader.close")
            VStack(spacing: 1) {
                Text(model.book.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if !model.book.authors.isEmpty {
                    Text(model.book.authors)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity)
            Button { showsContents = true } label: {
                Image(systemName: "list.bullet").frame(width: 40, height: 44)
            }
            .accessibilityLabel("Contents")
            .accessibilityIdentifier("reader.contents")
            if !model.isPDF {
                Button { showsAppearance = true } label: {
                    Image(systemName: "textformat.size").frame(width: 40, height: 44)
                }
                .accessibilityLabel("Appearance")
                .accessibilityIdentifier("reader.appearance")
            }
            Menu {
                if app.reading.syncsWithKobo {
                    Button {
                        Task { await model.checkKobo(manual: true) }
                    } label: {
                        Label("Sync Position with Kobo", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .accessibilityIdentifier("reader.syncKobo")
                }
                Section(syncCaption) {}
            } label: {
                Image(systemName: model.isCheckingKobo ? "arrow.triangle.2.circlepath" : "ellipsis.circle")
                    .symbolEffect(.rotate, isActive: model.isCheckingKobo)
                    .frame(width: 40, height: 44)
            }
            .accessibilityLabel("More")
            .accessibilityIdentifier("reader.more")
        }
        .padding(.horizontal, 8)
        .background(.bar)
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

    private var bottomBar: some View {
        VStack(spacing: 6) {
            HStack {
                Text(model.chapterTitle ?? " ")
                    .lineLimit(1)
                Spacer()
                Text(percentText)
                    .monospacedDigit()
                    .accessibilityIdentifier("reader.percent")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Slider(
                value: Binding(get: { scrub ?? model.totalProgression }, set: { scrub = $0 }),
                in: 0...1
            ) { editing in
                if !editing, let value = scrub {
                    model.go(toProgression: value)
                    scrub = nil
                }
            }
            .accessibilityLabel("Position in Book")
            .accessibilityValue(percentText)
            .accessibilityIdentifier("reader.slider")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.bar)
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
            .navigationTitle("Contents")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: dismiss)
                }
            }
            .overlay {
                if model.toc.isEmpty {
                    ContentUnavailableView("No Contents", systemImage: "list.bullet")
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
            .navigationTitle("Appearance")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
