import SwiftUI

/// Whether the first-run introduction was seen (per device, in the app's preferences).
enum IntroductionState {
    static let seenKey = "onboarding.introductionSeen"

    static func hasBeenSeen(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: seenKey)
    }

    static func markSeen(in defaults: UserDefaults) {
        defaults.set(true, forKey: seenKey)
    }
}

/// The signed-out screen: the introduction the first time, then the connection form.
struct SignedOutView: View {
    @Environment(AppModel.self) private var app
    @State private var showsIntroduction: Bool?

    var body: some View {
        Group {
            if showsIntroduction ?? !IntroductionState.hasBeenSeen(in: app.dependencies.preferences) {
                IntroductionView(mode: .firstRun) {
                    IntroductionState.markSeen(in: app.dependencies.preferences)
                    withAnimation { showsIntroduction = false }
                }
                .transition(.opacity)
            } else {
                ConnectionView()
                    .transition(.opacity)
            }
        }
    }
}

/// A short introduction for someone who has never seen the app (release plan item 1.20): what
/// Colophon is, what is needed to connect, what each server permission unlocks, and where the
/// sign-in is kept. Shown once before the connection form, and from Settings → About.
struct IntroductionView: View {
    enum Mode {
        /// Before the connection form; the button continues to it.
        case firstRun
        /// From Settings; the button closes it.
        case revisit
    }

    let mode: Mode
    let onFinish: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    header
                    IntroductionItem(symbol: "server.rack", title: "Bring your own server") {
                        Text("Colophon manages a Calibre-Web-Automated library that you, or someone you know, runs on a server. It connects to that server; it doesn’t provide, sell or lend books.")
                    }
                    IntroductionItem(symbol: "link", title: "What you need") {
                        Text("The server’s address, the one you open in a web browser, and your account on it: a username and password, or the server’s own sign-in page.")
                        Text(ServerSupport.summary)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("intro.support")
                    }
                    IntroductionItem(symbol: "person.badge.key", title: "What your account unlocks") {
                        Text("Every account can browse, search and organise its shelves. The server’s administrator gives each account more:")
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Self.permissions, id: \.name) { permission in
                                PermissionLine(name: permission.name, text: permission.text)
                            }
                        }
                        .padding(.top, 2)
                    }
                    IntroductionItem(symbol: "lock.shield", title: "Your sign-in stays on this device") {
                        Text("Your password or session is kept in this device’s Keychain and sent only to your server. Colophon has no account, analytics or server of its own.")
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 24)
                .frame(maxWidth: 600, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .safeAreaInset(edge: .bottom) {
                Button(action: onFinish) {
                    Text(mode == .firstRun ? "Connect to Your Server" : "Done")
                        .frame(maxWidth: 560)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
                .background(.bar)
                .accessibilityIdentifier("intro.continue")
            }
            .toolbar {
                if mode == .firstRun {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Skip", action: onFinish)
                            .accessibilityHint("Goes straight to the connection form")
                            .accessibilityIdentifier("intro.skip")
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .accessibilityIdentifier("intro")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "books.vertical.fill")
                .font(.system(size: 44))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("Welcome to Colophon")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("intro.title")
            Text("Your Calibre-Web-Automated library on iPhone and iPad: browse, read, edit and upload.")
                .font(.title3)
                .foregroundStyle(.secondary)
        }
    }

    /// What each server permission unlocks in Colophon (CWA's role names).
    static let permissions: [(name: String, text: String)] = [
        ("Download", "read books here and send them to your devices"),
        ("Edit", "change titles, authors, tags and covers, and Fetch Metadata"),
        ("Upload", "add books and formats (uploads also have to be on in the server’s settings)"),
        ("Admin", "Server Administration: library refresh, server tasks and duplicates"),
    ]
}

/// One topic of the introduction: a symbol, a heading and its text.
private struct IntroductionItem<Content: View>: View {
    let symbol: String
    let title: String
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
        layout {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: dynamicTypeSize.isAccessibilitySize ? nil : 36, alignment: .center)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                content
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// "Edit — change titles, …", with the permission name as a badge.
private struct PermissionLine: View {
    let name: String
    let text: String
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        layout {
            badge
            Text(text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name): \(text)")
    }

    private var badge: some View {
        Text(name)
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(.tint.opacity(0.15), in: Capsule())
            .fixedSize()
    }
}
