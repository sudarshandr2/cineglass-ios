import SwiftUI

@main
struct CineGlassApp: App {
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            CameraRootView()
        }
        .onChange(of: scenePhase) { _, newPhase in
            // Belt-and-braces app-level hook: backgrounding frees the resident Depth Pro 2
            // MLModel immediately (weights stay on disk) alongside AppState's scenePhase hook.
            if newPhase == .background {
                Task {
                    await DepthPro2CoreMLEstimator.shared.unloadModel()
                }
            }
        }
    }
}
