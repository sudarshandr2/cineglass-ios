import Foundation

/// Live camera telemetry snapshot published by `CameraActor` to the UI.
struct CameraTelemetry: Sendable, Equatable {
    var isRunning: Bool
    /// 35mm-equivalent focal length the hardware currently delivers.
    var achievedFocalMM: Double
    var zoomFactor: Double
    var ev100: Double
    var iso: Float
    var shutterSeconds: Double
    var rawAvailable: Bool
    var depthAvailable: Bool

    static let idle = CameraTelemetry(
        isRunning: false,
        achievedFocalMM: 28,
        zoomFactor: 1,
        ev100: 0,
        iso: 100,
        shutterSeconds: 1.0 / 125.0,
        rawAvailable: false,
        depthAvailable: false
    )
}
