import CoreSpotlight
import CWAClient
import os
import SwiftUI

@main
struct ColophonApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: AppModel?
    @State private var launchError: String?
    @Environment(\.scenePhase) private var scenePhase

    init() {
        do {
            let model = AppModel(dependencies: try AppDependencies.live())
            _model = State(initialValue: model)
            IntentContext.model = model
        } catch {
            Logger(subsystem: "com.jackabee.colophon", category: "App")
                .fault("Could not open the library: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
            _launchError = State(initialValue: error.localizedDescription)
        }
    }

    var body: some Scene {
        WindowGroup {
            if let model {
                RootView()
                    #if DEBUG
                    .overlay(alignment: .bottom) {
                        if AppConfiguration.showsFrameGapMonitor {
                            FrameGapOverlay().padding(.bottom, 110)
                        }
                    }
                    #endif
                    .environment(model)
                    .environment(model.providerImages)
                    .preferredColorScheme(AppConfiguration.forcedColorScheme.flatMap { $0 == "dark" ? .dark : $0 == "light" ? .light : nil })
                    .dynamicTypeSize(AppConfiguration.forcesLargestText ? .accessibility5 ... .accessibility5 : .xSmall ... .accessibility5)
                    .task {
                        guard !AppConfiguration.isRunningUnitTests else { return }
                        await model.start()
                    }
                    .onOpenURL { url in model.open(url) }
                    .onContinueUserActivity(CSSearchableItemActionType) { activity in model.continueSpotlight(activity) }
                    .onChange(of: scenePhase) { _, phase in
                        if phase == .active { model.syncOnForeground() }
                    }
            } else {
                ContentUnavailableView(
                    "Colophon could not start",
                    systemImage: "exclamationmark.triangle",
                    description: Text(launchError ?? "Unknown error")
                )
            }
        }
    }
}

/// Chooses the screen for the app's route.
struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.route {
        case .launching:
            ProgressView()
        case .signedOut:
            SignedOutView()
        case .initialSync:
            InitialSyncView()
        case .main:
            @Bindable var reading = model.reading
            AdaptiveRootView()
                .environment(model.reading)
                #if DEBUG
                .task { model.openReaderTestBookIfAsked() }
                #endif
                .fullScreenCover(item: $reading.presented) { book in
                    ReaderScreen(book: book)
                        .environment(model)
                }
        }
    }
}
