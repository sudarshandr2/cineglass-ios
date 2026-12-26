import SwiftUI

@main
struct CineGlassApp: App {
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Rotate the previous run's log into session-previous.log and start a fresh current
        // session with the structured environment header before any view or pipeline logs.
        AppSessionLogger.shared.startNewSession()
    }

    var body: some Scene {
        WindowGroup {
            CameraRootView()
        }
        .onChange(of: scenePhase) { _, newPhase in
            // Belt-and-braces app-level hook: backgrounding frees the resident Depth Pro 2
            // MLModel immediately (weights stay on disk) alongside AppState's scenePhase hook.
            if newPhase == .background {
                AppSessionLogger.shared.log(
                    .system,
                    "lifecycle: enter background — unloading Depth Pro 2",
                    flushImmediately: true
                )
                Task {
                    await DepthPro2CoreMLEstimator.shared.unloadModel()
                }
            } else if newPhase == .active {
                AppSessionLogger.shared.log(.system, "lifecycle: active")
            }
        }
    }
}
