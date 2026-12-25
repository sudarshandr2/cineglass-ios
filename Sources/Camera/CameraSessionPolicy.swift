import Foundation

/// Which `AVCaptureSession.Preset` the session policy selects for a configuration attempt.
enum CameraSessionPresetPolicy: String, Sendable, Equatable {
    /// `.inputPriority` — required before assigning a physical `device.activeFormat`.
    case inputPriority
    /// `.photo` — safe fallback preset that lets AVFoundation pick a compatible format.
    case photo

    var avPresetName: String { rawValue }
}

/// Pure, unit-testable session-hardening policy for physical iPhones (Stage 9A.1).
///
/// Captures the rules that keep the capture session from failing to start on aggressive Pro
/// formats (iPhone 17 Pro Max 48MP / ProRAW / VideoDataOutput):
/// * `.inputPriority` is always selected before assigning `device.activeFormat`; assigning an
///   `activeFormat` while `sessionPreset == .photo` can make `startRunning()` fail.
/// * `photoOutput.maxPhotoDimensions` must be an exact member of the active format's
///   `supportedMaxPhotoDimensions` (never a synthesized or larger value).
/// * `device.videoZoomFactor` is strictly clamped to `1.0 ... min(videoMaxZoomFactor, 15.0)`.
/// * If an aggressive configuration still fails to start, the actor rolls back inside
///   `beginConfiguration()` / `commitConfiguration()` to `sessionPreset = .photo` with the default
///   Main Wide camera (`.builtInWideAngleCamera`), without ProRAW and without the video-data tap.
enum CameraSessionPolicy {
    static let minimumZoomFactor: Double = 1.0
    static let maximumZoomFactor: Double = 15.0

    static let primaryPreset: CameraSessionPresetPolicy = .inputPriority
    static let fallbackPreset: CameraSessionPresetPolicy = .photo
    static let fallbackLensKind: PhysicalLensKind = .wide
    static let fallbackEnablesProRAW = false
    static let fallbackAttachesVideoDataOutput = false

    // MARK: - Zoom clamping

    /// Strictly clamps a requested hardware zoom to
    /// `1.0 ... min(activeFormat.videoMaxZoomFactor, 15.0)` (and the device's advertised ceiling
    /// when provided), so `videoZoomFactor` can never throw `NSRangeException`.
    static func clampedZoomFactor(
        requested: Double,
        activeFormatMaxZoom: Double,
        deviceMaxZoom: Double? = nil
    ) -> Double {
        let formatCeiling = activeFormatMaxZoom.isFinite ? activeFormatMaxZoom : minimumZoomFactor
        let hardCeiling = min(formatCeiling, maximumZoomFactor)
        let deviceCeiling: Double
        if let deviceMaxZoom, deviceMaxZoom.isFinite {
            deviceCeiling = deviceMaxZoom
        } else {
            deviceCeiling = hardCeiling
        }
        let upper = max(minimumZoomFactor, min(hardCeiling, deviceCeiling))
        let value = requested.isNaN ? minimumZoomFactor : requested
        return min(max(value, minimumZoomFactor), upper)
    }

    // MARK: - Exact-member `maxPhotoDimensions` clamping

    /// Filters invalid / duplicate dimensions while preserving order.
    static func supportedPhotoDimensions(from dimensions: [PhotoDimensions]) -> [PhotoDimensions] {
        var seen = Set<String>()
        var result: [PhotoDimensions] = []
        for dimension in dimensions where dimension.isValid {
            if seen.insert(dimension.id).inserted {
                result.append(dimension)
            }
        }
        return result
    }

    /// Clamps a requested `maxPhotoDimensions` to an exact member of `supported`.
    ///
    /// * Exact match wins.
    /// * Otherwise the largest supported frame that does not exceed the request (both axes).
    /// * Otherwise the smallest supported frame (request smaller than every available size).
    /// * `nil` → largest supported frame; `supported` empty → `nil` (leave AVFoundation default).
    static func clampedPhotoDimensions(
        _ requested: PhotoDimensions?,
        supported: [PhotoDimensions]
    ) -> PhotoDimensions? {
        let valid = supportedPhotoDimensions(from: supported)
        guard !valid.isEmpty else { return nil }
        if let requested, requested.isValid {
            if let exact = valid.first(where: {
                $0.width == requested.width && $0.height == requested.height
            }) {
                return exact
            }
            let notLarger = valid.filter {
                $0.width <= requested.width && $0.height <= requested.height
            }
            if let best = notLarger.max(by: { lhs, rhs in
                if lhs.pixelCount != rhs.pixelCount { return lhs.pixelCount < rhs.pixelCount }
                return lhs.id > rhs.id
            }) {
                return best
            }
            if let smallest = valid.min(by: { lhs, rhs in
                if lhs.pixelCount != rhs.pixelCount { return lhs.pixelCount < rhs.pixelCount }
                return lhs.id < rhs.id
            }) {
                return smallest
            }
        }
        return valid.max(by: { lhs, rhs in
            if lhs.pixelCount != rhs.pixelCount { return lhs.pixelCount < rhs.pixelCount }
            return lhs.id > rhs.id
        })
    }

    // MARK: - Automatic safe rollback plan

    /// What the actor does after an aggressive session configuration or start attempt fails.
    struct RecoveryPlan: Sendable, Equatable {
        let preset: CameraSessionPresetPolicy
        let lensKind: PhysicalLensKind
        let enablesProRAW: Bool
        let attachesVideoDataOutput: Bool
        let retriesStart: Bool
    }

    /// Always rolls back to `.photo` + Main Wide (`.builtInWideAngleCamera`), ProRAW off, and the
    /// video-data histogram tap detached.
    static func recoveryPlan(afterStartFailure failed: Bool) -> RecoveryPlan {
        RecoveryPlan(
            preset: fallbackPreset,
            lensKind: fallbackLensKind,
            enablesProRAW: fallbackEnablesProRAW,
            attachesVideoDataOutput: fallbackAttachesVideoDataOutput,
            retriesStart: failed
        )
    }
}
