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
            _model = State(initialValue: AppModel(dependencies: try AppDependencies.live()))
        } catch {
            Logger(subsystem: "com.jackabee.colophon", category: "App")
                .fault("Could not open the library: \(error.localizedDescription, privacy: .public)")
            _launchError = State(initialValue: error.localizedDescription)
        }
    }

    var body: some Scene {
        WindowGroup {
            if let model {
                RootView()
                    .environment(model)
                    .task {
                        guard !AppConfiguration.isRunningUnitTests else { return }
                        await model.start()
                    }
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
            ConnectionView()
        case .initialSync:
            InitialSyncView()
        case .main:
            AdaptiveRootView()
        }
    }
}
