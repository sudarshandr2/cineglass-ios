import Foundation

/// Typed camera failures surfaced to the UI.
enum CameraError: LocalizedError, Sendable, Equatable {
    case permissionDenied
    case cameraUnavailable
    case configurationFailed(String)
    case captureFailed(String)
    case unsupportedManualControl(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            "Camera access is required to capture cinematic RAW photos. Enable it in Settings › Privacy & Security › Camera."
        case .cameraUnavailable:
            "No back camera is available on this device. On the iOS Simulator, CineGlass runs in simulated telemetry mode."
        case let .configurationFailed(reason):
            "Camera configuration failed: \(reason)"
        case let .captureFailed(reason):
            "Photo capture failed: \(reason)"
        case let .unsupportedManualControl(control):
            "This camera does not support manual \(control)."
        }
    }
}
