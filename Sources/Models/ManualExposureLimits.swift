import Foundation

/// Hardware exposure limits of the active physical lens (`AVCaptureDevice.activeFormat`
/// min/max ISO and exposure duration, or the reference descriptor capabilities on Simulator).
///
/// The floating A/M manual overlay and lens-switch clamping use these limits so a manual ISO or
/// shutter value is always valid for `setExposureModeCustom` on the current lens.
struct ManualExposureLimits: Sendable, Equatable, Codable {
    var minISO: Float
    var maxISO: Float
    var minShutterSeconds: Double
    var maxShutterSeconds: Double

    static let fallback = ManualExposureLimits(
        minISO: 25,
        maxISO: 3200,
        minShutterSeconds: 1.0 / 8000.0,
        maxShutterSeconds: 1.0
    )

    init(minISO: Float, maxISO: Float, minShutterSeconds: Double, maxShutterSeconds: Double) {
        let lowerISO = minISO.isFinite && minISO > 0 ? minISO : 25
        let upperISO = maxISO.isFinite && maxISO > 0 ? maxISO : 3200
        self.minISO = min(lowerISO, upperISO)
        self.maxISO = max(lowerISO, upperISO)
        let lowerShutter = minShutterSeconds.isFinite && minShutterSeconds > 0 ? minShutterSeconds : 1.0 / 8000.0
        let upperShutter = maxShutterSeconds.isFinite && maxShutterSeconds > 0 ? maxShutterSeconds : 1.0
        self.minShutterSeconds = min(lowerShutter, upperShutter)
        self.maxShutterSeconds = max(lowerShutter, upperShutter)
    }

    var isoRange: ClosedRange<Float> { minISO...maxISO }
    var shutterRange: ClosedRange<Double> { minShutterSeconds...maxShutterSeconds }

    func clampedISO(_ iso: Float) -> Float {
        guard iso.isFinite else { return min(max(100, minISO), maxISO) }
        return min(max(iso, minISO), maxISO)
    }

    func clampedShutterSeconds(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return min(max(1.0 / 125.0, minShutterSeconds), maxShutterSeconds) }
        return min(max(seconds, minShutterSeconds), maxShutterSeconds)
    }

    /// Clamps ISO and shutter together against this lens's hardware range.
    func clamp(iso: Float, shutterSeconds: Double) -> (iso: Float, shutterSeconds: Double) {
        (clampedISO(iso), clampedShutterSeconds(shutterSeconds))
    }
}

extension PhysicalLensCapabilities {
    /// Exposure limits advertised by the physical lens descriptor (used on Simulator and for
    /// deterministic lens-switch clamping before live hardware telemetry lands).
    var exposureLimits: ManualExposureLimits {
        ManualExposureLimits(
            minISO: minISO,
            maxISO: maxISO,
            minShutterSeconds: minExposureSeconds,
            maxShutterSeconds: maxExposureSeconds
        )
    }
}
