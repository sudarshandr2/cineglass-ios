import SwiftUI

@main
struct CineGlassApp: App {
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Stage 11A: migrate any legacy model artifacts into Application Support/CineGlass/Models
        // and exclude them from iCloud Backup before the logger snapshots installed tiers.
        ModelDownloader.prepareDefaultStorageIfNeeded()
        // Rotate the previous run's log into session-previous.log and start a fresh current
        // session with the structured environment header before any view or pipeline logs.
        AppSessionLogger.shared.startNewSession()
    }

    var body: some Scene {
        WindowGroup {
            CameraRootView()
        }
        .onChange(of: scenePhase) { _, newPhase in
            // AppState's scenePhase hook owns the Depth Pro 2 unload on background (it defers the
            // unload while a background capture job is still rendering under its beginBackgroundTask
            // assertion). This app-level hook only records the lifecycle transition.
            if newPhase == .background {
                AppSessionLogger.shared.log(
                    .system,
                    "lifecycle: enter background",
                    flushImmediately: true
                )
            } else if newPhase == .active {
                AppSessionLogger.shared.log(.system, "lifecycle: active")
            }
        }
    }
}
