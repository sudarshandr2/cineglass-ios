import AVFoundation
import Foundation

/// Hardware camera geometry needed to map 35mm-equivalent focal lengths onto
/// `AVCaptureDevice.videoZoomFactor`.
///
/// The reference point is the wide (1×) constituent camera: `wideSwitchOverZoomFactor` is the
/// zoom factor at which that wide camera becomes active (`2.0` on Ultra-Wide + Wide virtual
/// devices, `1.0` on single-wide or Wide + Tele devices).
struct HardwareCameraGeometry: Sendable, Equatable {
    /// 35mm-equivalent focal length of the wide (1×) constituent camera (typically 24 or 26 mm).
    let wideFocalLength35mm: Double
    /// Zoom factor at which the wide camera is active (`2.0` for dual-wide/triple, `1.0` for single wide).
    let wideSwitchOverZoomFactor: Double
    /// Smallest supported hardware zoom factor (clamped to ≥ 1.0).
    let minZoomFactor: Double
    /// Largest optical-quality hardware zoom factor (e.g. 10.0 on a 5× tele Pro, 4.0 on dual-wide).
    let maxOpticalZoomFactor: Double
    /// Largest supported hardware zoom factor (`maxAvailableVideoZoomFactor`), always ≥ `maxOpticalZoomFactor`.
    let maxZoomFactor: Double

    init(
        wideFocalLength35mm: Double,
        wideSwitchOverZoomFactor: Double,
        minZoomFactor: Double = 1.0,
        maxOpticalZoomFactor: Double,
        maxZoomFactor: Double? = nil
    ) {
        let safeWide = wideFocalLength35mm > 0 ? wideFocalLength35mm : 24.0
        let safeSwitchOver = wideSwitchOverZoomFactor > 0 ? wideSwitchOverZoomFactor : 1.0
        let safeMinZoom = max(minZoomFactor, 1.0)
        let safeOptical = max(maxOpticalZoomFactor, safeMinZoom)
        let safeMaxZoom = max(maxZoomFactor ?? safeOptical, safeOptical)
        self.wideFocalLength35mm = safeWide
        self.wideSwitchOverZoomFactor = safeSwitchOver
        self.minZoomFactor = safeMinZoom
        self.maxOpticalZoomFactor = safeOptical
        self.maxZoomFactor = safeMaxZoom
    }

    /// 35mm-equivalent focal length at `minZoomFactor`.
    var minHardwareFocalLength35mm: Double {
        wideFocalLength35mm * minZoomFactor / wideSwitchOverZoomFactor
    }

    /// 35mm-equivalent focal length at `maxOpticalZoomFactor` (e.g. 120 mm on a 5× tele Pro).
    var maxOpticalFocalLength35mm: Double {
        wideFocalLength35mm * maxOpticalZoomFactor / wideSwitchOverZoomFactor
    }

    /// 35mm-equivalent focal length at `maxZoomFactor`.
    var maxHardwareFocalLength35mm: Double {
        wideFocalLength35mm * maxZoomFactor / wideSwitchOverZoomFactor
    }
}

// MARK: - Reference geometries & real-device inspection

extension HardwareCameraGeometry {
    /// iPhone Pro triple-camera reference geometry (24 mm wide, 2× switch-over, 5× tele = 120 mm at zoom 10).
    static let iphoneProTriple = HardwareCameraGeometry(
        wideFocalLength35mm: 24,
        wideSwitchOverZoomFactor: 2,
        minZoomFactor: 1,
        maxOpticalZoomFactor: 10,
        maxZoomFactor: 25
    )

    /// Non-Pro dual-wide reference geometry (26 mm wide, 2× optical-quality crop = 52 mm at zoom 4).
    static let iphoneDualWide = HardwareCameraGeometry(
        wideFocalLength35mm: 26,
        wideSwitchOverZoomFactor: 2,
        minZoomFactor: 1,
        maxOpticalZoomFactor: 4,
        maxZoomFactor: 10
    )

    /// Single wide-camera reference geometry (26 mm wide, no switch-over).
    static let iphoneSingleWide = HardwareCameraGeometry(
        wideFocalLength35mm: 26,
        wideSwitchOverZoomFactor: 1,
        minZoomFactor: 1,
        maxOpticalZoomFactor: 1,
        maxZoomFactor: 1
    )

    /// Inspects a real `AVCaptureDevice` and derives its focal-length mapping geometry.
    ///
    /// Uses `constituentDevices`, `virtualDeviceSwitchOverVideoZoomFactors`,
    /// `minAvailableVideoZoomFactor`, `maxAvailableVideoZoomFactor`, and the wide constituent's
    /// `activeFormat.videoFieldOfView` (`f = 18 / tan(hFOV / 2)` on a 36 mm full-frame width).
    static func geometry(for device: AVCaptureDevice) -> HardwareCameraGeometry {
        let constituents = device.constituentDevices.isEmpty ? [device] : device.constituentDevices
        let hasUltraWide = constituents.contains { $0.deviceType == .builtInUltraWideCamera }
        let hasTelephoto = constituents.contains { $0.deviceType == .builtInTelephotoCamera }
        let switchOvers = device.virtualDeviceSwitchOverVideoZoomFactors.map { $0.doubleValue }.sorted()

        let wideSwitchOver: Double = hasUltraWide ? max(switchOvers.first ?? 2.0, 1.0) : 1.0

        let wideConstituent = constituents.first { $0.deviceType == .builtInWideAngleCamera } ?? device
        let fieldOfView = Double(wideConstituent.activeFormat.videoFieldOfView)
        let derivedFocalLength = (fieldOfView > 1 && fieldOfView < 179)
            ? 18.0 / tan(fieldOfView * .pi / 360.0)
            : 0
        let wideFocalLength = (derivedFocalLength >= 8 && derivedFocalLength <= 80)
            ? derivedFocalLength
            : (hasUltraWide ? 24.0 : 26.0)

        let maxOpticalZoom: Double
        if hasTelephoto, let lastSwitchOver = switchOvers.last, lastSwitchOver > wideSwitchOver {
            maxOpticalZoom = lastSwitchOver
        } else if hasUltraWide {
            // Dual-wide iPhones expose a 2× optical-quality sensor crop on the wide camera.
            maxOpticalZoom = wideSwitchOver * 2.0
        } else if let lastSwitchOver = switchOvers.last, lastSwitchOver > 1.0 {
            maxOpticalZoom = lastSwitchOver
        } else {
            maxOpticalZoom = 1.0
        }

        let minZoom = max(Double(device.minAvailableVideoZoomFactor), 1.0)
        let maxZoom = max(Double(device.maxAvailableVideoZoomFactor), maxOpticalZoom)

        return HardwareCameraGeometry(
            wideFocalLength35mm: wideFocalLength,
            wideSwitchOverZoomFactor: wideSwitchOver,
            minZoomFactor: minZoom,
            maxOpticalZoomFactor: maxOpticalZoom,
            maxZoomFactor: maxZoom
        )
    }
}

/// Result of mapping a 35mm-equivalent target focal length onto hardware zoom.
struct FocalMappingResult: Sendable, Equatable {
    let targetFocalLength35mm: Double
    /// Hardware zoom factor to apply (clamped to the mapper's allowed range).
    let hardwareZoomFactor: Double
    /// 35mm-equivalent focal length the hardware actually delivers at `hardwareZoomFactor`.
    let achievedHardwareFocalMM: Double
    /// `> 1.0` when the target exceeds optical hardware reach and the remainder is a digital crop
    /// (rendered as a rangefinder brightline frame on non-Pro iPhones without long telephoto).
    let digitalCropFactor: Double
    /// `true` when `digitalCropFactor > 1.0` and a rangefinder brightline crop is required.
    let requiresRangefinderCrop: Bool
    /// `true` when the desired zoom was clamped to the supported range.
    let isClamped: Bool
}

/// Pure, deterministic 35mm-equivalent ↔ `videoZoomFactor` mapper (PLAN.md §3.2).
struct FocalLengthMapper: Sendable, Equatable {
    static let minimumFocalLength35mm = 13.0
    static let maximumFocalLength35mm = 120.0

    let geometry: HardwareCameraGeometry

    init(geometry: HardwareCameraGeometry) {
        self.geometry = geometry
    }

    static func clampFocalLength35mm(_ focalLength35mm: Double) -> Double {
        min(max(focalLength35mm, minimumFocalLength35mm), maximumFocalLength35mm)
    }

    /// `desiredZoom = (targetFocalLength35mm / wideFocalLength35mm) × wideSwitchOverZoomFactor`,
    /// clamped to `[minZoomFactor, maxOpticalZoomFactor]` (or `[minZoomFactor, maxZoomFactor]`
    /// when `allowBeyondOpticalCeiling` is `true`).
    func map(targetFocalLength35mm: Double, allowBeyondOpticalCeiling: Bool = false) -> FocalMappingResult {
        Self.map(
            targetFocalLength35mm: targetFocalLength35mm,
            geometry: geometry,
            allowBeyondOpticalCeiling: allowBeyondOpticalCeiling
        )
    }

    static func map(
        targetFocalLength35mm: Double,
        geometry: HardwareCameraGeometry,
        allowBeyondOpticalCeiling: Bool = false
    ) -> FocalMappingResult {
        let target = max(targetFocalLength35mm, 0)
        let desiredZoom = (target / geometry.wideFocalLength35mm) * geometry.wideSwitchOverZoomFactor
        let ceiling = allowBeyondOpticalCeiling ? geometry.maxZoomFactor : geometry.maxOpticalZoomFactor
        let clampedZoom = min(max(desiredZoom, geometry.minZoomFactor), ceiling)
        let achieved = focalLength35mm(forZoomFactor: clampedZoom, geometry: geometry)
        let rawCropFactor = achieved > 0 ? target / achieved : 1.0
        let cropFactor = max(1.0, rawCropFactor)
        let requiresRangefinderCrop = cropFactor > 1.0 + 1e-9
        let isClamped = abs(clampedZoom - desiredZoom) > 1e-9

        return FocalMappingResult(
            targetFocalLength35mm: target,
            hardwareZoomFactor: clampedZoom,
            achievedHardwareFocalMM: achieved,
            digitalCropFactor: cropFactor,
            requiresRangefinderCrop: requiresRangefinderCrop,
            isClamped: isClamped
        )
    }

    /// Reverse mapping used for live zoom readouts: `f = wideFocalLength35mm × zoom / wideSwitchOverZoomFactor`.
    func focalLength35mm(forZoomFactor zoomFactor: Double) -> Double {
        Self.focalLength35mm(forZoomFactor: zoomFactor, geometry: geometry)
    }

    static func focalLength35mm(forZoomFactor zoomFactor: Double, geometry: HardwareCameraGeometry) -> Double {
        geometry.wideFocalLength35mm * (zoomFactor / geometry.wideSwitchOverZoomFactor)
    }
}
