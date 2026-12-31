import AVFoundation
import Foundation

/// Result of resolving a requested hardware flash mode against the live capture device and
/// photo-output capabilities. Pure value type (unit-tested without a camera session).
struct CaptureFlashDecision: Equatable {
    let requested: CameraFlashMode
    let applied: CameraFlashMode
    let supported: [CameraFlashMode]
    let hasFlash: Bool
    let isAvailable: Bool
    let exposureMode: AVCaptureDevice.ExposureMode
    let torchMode: AVCaptureDevice.TorchMode
    /// Non-nil when the requested mode was clamped (e.g. `no-flash`, `flash-unavailable`,
    /// `manual-exposure`, `unsupported`).
    let fallbackReason: String?

    var didFallback: Bool { applied != requested }
    /// `true` when an active torch must be switched off before the strobe can fire.
    var requiresTorchOff: Bool { applied != .off && torchMode != .off }
}

/// Pure flash-mode resolver shared by `CapturePipeline` (settings builder) and `CameraActor`
/// (pre-capture torch/responsive handling + `[CAPTURE] capture:flash` telemetry).
///
/// Rules:
/// * `off` always resolves to `off`.
/// * Clamp to `off` when the active device has no flash, the flash is unavailable, the photo
///   output does not advertise the requested mode, or the device is in `.custom` manual exposure
///   (hardware strobe does not meter/fire reliably in custom exposure).
/// * Normal AE modes (`.continuousAutoExposure`, `.autoExpose`, `.locked`) allow the strobe.
/// * An active torch suppresses the strobe; callers switch the torch off before capture and the
///   decision records `requiresTorchOff`.
enum CaptureFlashResolver {
    static func avFlashMode(for mode: CameraFlashMode) -> AVCaptureDevice.FlashMode {
        switch mode {
        case .off: .off
        case .auto: .auto
        case .on: .on
        }
    }

    /// Camera-level supported modes in stable `off, auto, on` order.
    static func supportedCameraFlashModes(
        _ supported: [AVCaptureDevice.FlashMode]
    ) -> [CameraFlashMode] {
        CameraFlashMode.allCases.filter { supported.contains(avFlashMode(for: $0)) }
    }

    /// Resolves the requested flash mode against live device/output capabilities and exposure mode.
    static func resolveFlashMode(
        requested: CameraFlashMode,
        supported: [AVCaptureDevice.FlashMode],
        hasFlash: Bool,
        isAvailable: Bool,
        exposureMode: AVCaptureDevice.ExposureMode
    ) -> CameraFlashMode {
        resolve(
            requested: requested,
            supported: supported,
            hasFlash: hasFlash,
            isAvailable: isAvailable,
            exposureMode: exposureMode,
            torchMode: .off
        ).applied
    }

    /// Full decision (including torch conflict flag and fallback reason) for telemetry.
    static func resolve(
        requested: CameraFlashMode,
        supported: [AVCaptureDevice.FlashMode],
        hasFlash: Bool,
        isAvailable: Bool,
        exposureMode: AVCaptureDevice.ExposureMode,
        torchMode: AVCaptureDevice.TorchMode
    ) -> CaptureFlashDecision {
        let supportedCameraModes = supportedCameraFlashModes(supported)
        func decision(_ applied: CameraFlashMode, reason: String?) -> CaptureFlashDecision {
            CaptureFlashDecision(
                requested: requested,
                applied: applied,
                supported: supportedCameraModes,
                hasFlash: hasFlash,
                isAvailable: isAvailable,
                exposureMode: exposureMode,
                torchMode: torchMode,
                fallbackReason: reason
            )
        }
        guard requested != .off else {
            return decision(.off, reason: nil)
        }
        guard hasFlash else {
            return decision(.off, reason: "no-flash")
        }
        guard isAvailable else {
            return decision(.off, reason: "flash-unavailable")
        }
        guard exposureMode != .custom else {
            return decision(.off, reason: "manual-exposure")
        }
        guard supportedCameraModes.contains(requested) else {
            return decision(.off, reason: "unsupported")
        }
        return decision(requested, reason: nil)
    }
}
