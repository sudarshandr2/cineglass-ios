import Foundation

/// Typed camera failures surfaced to the UI. Descriptions are written for physical iPhones:
/// they state the real failure (permission, missing camera, session not running, or the actual
/// AVFoundation / configuration error) and never describe a real device as a Simulator.
enum CameraError: LocalizedError, Sendable, Equatable {
    case permissionDenied
    case cameraUnavailable
    case configurationFailed(String)
    case captureFailed(String)
    case unsupportedManualControl(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            "Camera permission denied. Enable Camera in Settings › Privacy & Security › Camera, then tap Retry Camera."
        case .cameraUnavailable:
            "No back camera is available on this device."
        case let .configurationFailed(reason):
            "Camera session not running: \(reason)"
        case let .captureFailed(reason):
            "Photo capture failed: \(reason)"
        case let .unsupportedManualControl(control):
            "This camera does not support manual \(control)."
        }
    }

    /// `true` for the exact real-device failure classes surfaced in the viewfinder's
    /// "Camera Unavailable" card and capture banner.
    var isActionableRealDeviceFailure: Bool {
        switch self {
        case .permissionDenied, .cameraUnavailable, .configurationFailed:
            true
        case .captureFailed, .unsupportedManualControl:
            false
        }
    }
}
