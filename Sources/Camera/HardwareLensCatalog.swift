import Foundation
#if canImport(AVFoundation)
import AVFoundation
import CoreGraphics
import CoreMedia
#endif

/// The three physical rear camera kinds discovered on every iPhone.
enum PhysicalLensKind: String, CaseIterable, Codable, Sendable, Hashable {
    case ultraWide
    case wide
    case telephoto

    /// Friendly hardware name used in the temporary Stage 9A lens selector and EXIF/telemetry.
    var displayName: String {
        switch self {
        case .ultraWide: "Ultra Wide"
        case .wide: "Main"
        case .telephoto: "Telephoto"
        }
    }

    /// Ordering rank for deterministic catalog sorting (Ultra Wide → Main → Telephoto).
    var sortRank: Int {
        switch self {
        case .ultraWide: 0
        case .wide: 1
        case .telephoto: 2
        }
    }
}

/// One clean optical / sensor-crop stop on a physical lens (relative hardware zoom on that lens).
///
/// On a 48MP Main sensor: `24mm (1×)`, `28mm (1.17×)`, `35mm (1.46×)`, `48mm (2×)`.
/// On a 48MP Telephoto: `100mm (1×)` and `200mm (2×)`.
struct OpticalCropStop: Sendable, Equatable, Codable, Hashable, Identifiable {
    let focalLength35mm: Double
    let zoomFactor: Double

    var id: String { "\(Int((focalLength35mm * 10).rounded()))" }
    var label: String { "\(Int(focalLength35mm.rounded()))mm" }
}

/// Real per-lens hardware capabilities read from `AVCaptureDevice` / `AVCapturePhotoOutput`.
struct PhysicalLensCapabilities: Sendable, Equatable, Codable, Hashable {
    let minISO: Float
    let maxISO: Float
    let minExposureSeconds: Double
    let maxExposureSeconds: Double
    let supportsCustomExposure: Bool
    let supportsCustomWhiteBalance: Bool
    let supportsLockedFocus: Bool
    let supportsBayerRAW: Bool
    let supportsAppleProRAW: Bool
    let supportsDepthData: Bool

    init(
        minISO: Float = 25,
        maxISO: Float = 3200,
        minExposureSeconds: Double = 1.0 / 8000.0,
        maxExposureSeconds: Double = 1.0,
        supportsCustomExposure: Bool = true,
        supportsCustomWhiteBalance: Bool = true,
        supportsLockedFocus: Bool = true,
        supportsBayerRAW: Bool = false,
        supportsAppleProRAW: Bool = false,
        supportsDepthData: Bool = false
    ) {
        self.minISO = minISO
        self.maxISO = maxISO
        self.minExposureSeconds = minExposureSeconds
        self.maxExposureSeconds = maxExposureSeconds
        self.supportsCustomExposure = supportsCustomExposure
        self.supportsCustomWhiteBalance = supportsCustomWhiteBalance
        self.supportsLockedFocus = supportsLockedFocus
        self.supportsBayerRAW = supportsBayerRAW
        self.supportsAppleProRAW = supportsAppleProRAW
        self.supportsDepthData = supportsDepthData
    }

    /// Returns a copy with the RAW / depth flags discovered from the active photo output.
    func withPhotoOutputSupport(
        bayerRAW: Bool,
        appleProRAW: Bool,
        depthData: Bool
    ) -> PhysicalLensCapabilities {
        PhysicalLensCapabilities(
            minISO: minISO,
            maxISO: maxISO,
            minExposureSeconds: minExposureSeconds,
            maxExposureSeconds: maxExposureSeconds,
            supportsCustomExposure: supportsCustomExposure,
            supportsCustomWhiteBalance: supportsCustomWhiteBalance,
            supportsLockedFocus: supportsLockedFocus,
            supportsBayerRAW: bayerRAW,
            supportsAppleProRAW: appleProRAW,
            supportsDepthData: depthData
        )
    }
}

/// Complete description of one physical rear camera on the current iPhone.
struct PhysicalLensDescriptor: Sendable, Equatable, Codable, Hashable, Identifiable {
    /// Stable identifier (`AVCaptureDevice.uniqueID`, or a test id).
    let id: String
    let kind: PhysicalLensKind
    /// True 35mm-equivalent focal length of the physical lens at `videoZoomFactor == 1.0`.
    let nativeFocalLength35mm: Double
    /// Optical / sensor-crop stops including the native `1×` stop, ascending by focal length.
    let opticalCropStops: [OpticalCropStop]
    /// Every photo frame size the highest-quality formats of this lens support (`48MP, 24MP, 12MP`).
    let photoResolutions: [PhotoDimensions]
    let capabilities: PhysicalLensCapabilities

    var displayName: String {
        "\(kind.displayName) \(Int(nativeFocalLength35mm.rounded()))mm"
    }

    /// Native `1×` stop.
    var nativeCropStop: OpticalCropStop {
        opticalCropStops.first ?? OpticalCropStop(focalLength35mm: nativeFocalLength35mm, zoomFactor: 1.0)
    }

    /// Highest resolution class this lens can shoot (standard `12` / `24` / `48` MP).
    var maxResolutionClass: CaptureProcessingMode.Resolution? {
        photoResolutions.compactMap(\.resolutionClass).max { $0.rawValue < $1.rawValue }
    }

    var maxResolutionLabel: String {
        maxResolutionClass?.label ?? "12MP"
    }

    /// `true` when the sensor exposes a 24MP or 48MP capture class (48MP-class optical crops).
    var hasHighResolutionSensor: Bool {
        (maxResolutionClass?.rawValue ?? 12) >= 24
    }

    /// Largest clean zoom factor from this lens's native focal length.
    ///
    /// * Ultra Wide never zooms (it is the widest optical field).
    /// * A 48MP Main sensor stays crisp up to `4×` (24 → 96mm) because the sensor crop is optical-quality.
    /// * A 12MP Main sensor reaches a clean `2×` sensor crop.
    /// * Telephoto reaches `2×` (100 → 200mm 8×-equivalent optical crop).
    var cleanZoomLimit: Double {
        switch kind {
        case .ultraWide: 1.0
        case .wide: hasHighResolutionSensor ? 4.0 : 2.0
        case .telephoto: 2.0
        }
    }

    /// Longest 35mm-equivalent focal length reachable at clean optical quality on this lens.
    var maxEquivalentFocalLength35mm: Double {
        nativeFocalLength35mm * cleanZoomLimit
    }

    /// Returns a copy with RAW / depth capability flags filled in from the photo output.
    func withPhotoOutputSupport(
        bayerRAW: Bool,
        appleProRAW: Bool,
        depthData: Bool
    ) -> PhysicalLensDescriptor {
        PhysicalLensDescriptor(
            id: id,
            kind: kind,
            nativeFocalLength35mm: nativeFocalLength35mm,
            opticalCropStops: opticalCropStops,
            photoResolutions: photoResolutions,
            capabilities: capabilities.withPhotoOutputSupport(
                bayerRAW: bayerRAW,
                appleProRAW: appleProRAW,
                depthData: depthData
            )
        )
    }
}

/// Result of matching a 35mm-equivalent target focal length onto the best physical lens + zoom.
struct PhysicalLensMatch: Sendable, Equatable {
    let lensID: String
    let lensKind: PhysicalLensKind
    let nativeFocalLength35mm: Double
    /// Nearest optical / sensor-crop stop on the chosen lens (for HUD highlighting).
    let crop: OpticalCropStop
    /// Hardware `videoZoomFactor` to apply on the chosen physical device (`>= 1.0`).
    let zoomFactor: Double
    /// 35mm-equivalent focal length the hardware actually delivers at `zoomFactor`.
    let achievedFocalLength35mm: Double
    /// `> 1.0` when the target still exceeds clean hardware reach (rangefinder digital crop).
    let digitalCropFactor: Double
    var requiresRangefinderCrop: Bool { digitalCropFactor > 1.0 + 1e-9 }
}

/// Universal physical camera auto-discovery: every iPhone model (SE, 14/15/16/17, Pro, Pro Max)
/// exposes its real Ultra Wide / Main / Telephoto lenses, 48MP-class optical crop stops, and dynamic
/// photo resolutions (12 / 24 / 48MP) instead of locking to a virtual multi-camera device.
enum HardwareLensCatalog {
    /// Standard 35mm-equivalent focal stops per physical camera kind.
    static let ultraWideStandardStops: [Double] = [13]
    static let wideStandardStops: [Double] = [24, 26, 28]
    static let telephotoStandardStops: [Double] = [52, 77, 100, 120]

    /// 48MP Main sensor optical crop stops for a 24mm-class lens (`24 / 28 / 35 / 48mm`).
    static let wideHighResolutionStops: [(focal: Double, zoom: Double)] = [
        (24, 1.0),
        (28, 28.0 / 24.0),
        (35, 35.0 / 24.0),
        (48, 2.0)
    ]

    // MARK: - Pure focal & crop helpers

    /// `f = 18 / tan(hFOV / 2)` on a 36 mm full-frame width.
    static func focalLength35mm(fromFieldOfViewDegrees fieldOfView: Double) -> Double? {
        guard fieldOfView.isFinite, fieldOfView > 1.0, fieldOfView < 179.0 else { return nil }
        let focal = 18.0 / tan(fieldOfView * Double.pi / 360.0)
        guard focal.isFinite, focal > 5.0, focal < 400.0 else { return nil }
        return focal
    }

    static func defaultNativeFocalLength(for kind: PhysicalLensKind) -> Double {
        switch kind {
        case .ultraWide: 13
        case .wide: 24
        case .telephoto: 77
        }
    }

    /// Snaps a field-of-view-derived focal length onto accurate iPhone standard stops.
    static func resolvedNativeFocalLength(
        kind: PhysicalLensKind,
        fieldOfViewDegrees: Double?
    ) -> Double {
        guard let fieldOfViewDegrees,
              let derived = focalLength35mm(fromFieldOfViewDegrees: fieldOfViewDegrees) else {
            return defaultNativeFocalLength(for: kind)
        }
        switch kind {
        case .ultraWide:
            if derived >= 9.5, derived <= 16.5 { return 13.0 }
            return (derived * 10).rounded() / 10
        case .wide:
            // Measured hFOVs on iPhone wide cameras run slightly narrow vs the 35mm-equivalent
            // EXIF focal (a 24mm Main can report ~68° → 26.6mm), so thresholds are focal-based:
            // ≤ 25mm → 24, ≤ 27.3mm → 26, ≤ 32mm → 28, otherwise keep the derived value.
            if derived <= 25.0 { return 24.0 }
            if derived <= 27.3 { return 26.0 }
            if derived <= 32.0 { return 28.0 }
            return (derived * 10).rounded() / 10
        case .telephoto:
            if let nearest = telephotoStandardStops.min(by: { abs($0 - derived) < abs($1 - derived) }),
               abs(nearest - derived) <= max(3.0, 0.13 * nearest) {
                return nearest
            }
            return (derived * 10).rounded() / 10
        }
    }

    /// Optical crop stops exposed by a physical lens (`1×` always; 48MP sensors add their crops).
    static func opticalCropStops(
        kind: PhysicalLensKind,
        nativeFocalLength35mm: Double,
        hasHighResolutionSensor: Bool
    ) -> [OpticalCropStop] {
        let native = max(nativeFocalLength35mm, 1.0)
        let nativeStop = OpticalCropStop(focalLength35mm: native, zoomFactor: 1.0)
        guard hasHighResolutionSensor else { return [nativeStop] }
        switch kind {
        case .ultraWide:
            return [nativeStop]
        case .wide:
            // 24mm-class 48MP Main: canonical 24 / 28 / 35 / 48mm stops with real zoom factors.
            let stops: [OpticalCropStop]
            if abs(native - 24.0) <= 0.75 {
                stops = wideHighResolutionStops.map {
                    OpticalCropStop(focalLength35mm: $0.focal, zoomFactor: $0.zoom)
                }
            } else {
                stops = [1.0, 1.2, 1.5, 2.0].map { factor in
                    let focal = (native * factor).rounded()
                    return OpticalCropStop(focalLength35mm: focal, zoomFactor: focal / native)
                }
            }
            return stops
        case .telephoto:
            // 48MP Telephoto: e.g. 100mm (4×) + 200mm (8×) optical-quality 2× sensor crop.
            let tele = OpticalCropStop(focalLength35mm: (native * 2.0).rounded(), zoomFactor: 2.0)
            return [nativeStop, tele]
        }
    }

    /// Normalizes and de-duplicates supported photo dimensions, sorted largest first.
    static func normalizedResolutions(_ dimensions: [PhotoDimensions]) -> [PhotoDimensions] {
        var seen = Set<String>()
        var result: [PhotoDimensions] = []
        for dimension in dimensions where dimension.isValid && dimension.pixelCount >= 4_000_000 {
            let key = dimension.id
            if seen.insert(key).inserted {
                result.append(dimension)
            }
        }
        // Keep one canonical frame per resolution class (prefer 4:3 / largest pixel count).
        var byClass: [CaptureProcessingMode.Resolution: PhotoDimensions] = [:]
        for dimension in result {
            guard let resolutionClass = dimension.resolutionClass else { continue }
            if let existing = byClass[resolutionClass] {
                let existingRatio = Double(existing.longEdge) / Double(max(existing.shortEdge, 1))
                let candidateRatio = Double(dimension.longEdge) / Double(max(dimension.shortEdge, 1))
                let existing43 = abs(existingRatio - 4.0 / 3.0) < 0.08
                let candidate43 = abs(candidateRatio - 4.0 / 3.0) < 0.08
                if (candidate43 && !existing43) || (candidate43 == existing43 && dimension.pixelCount > existing.pixelCount) {
                    byClass[resolutionClass] = dimension
                }
            } else {
                byClass[resolutionClass] = dimension
            }
        }
        return byClass.values.sorted { lhs, rhs in
            if lhs.pixelCount != rhs.pixelCount { return lhs.pixelCount > rhs.pixelCount }
            return lhs.id < rhs.id
        }
    }

    /// Pure descriptor builder (unit-testable without AVFoundation; used by `inspect(device:)`).
    static func makeDescriptor(
        id: String,
        kind: PhysicalLensKind,
        nativeFocalLength35mm: Double,
        supportedMaxPhotoDimensions: [PhotoDimensions],
        capabilities: PhysicalLensCapabilities
    ) -> PhysicalLensDescriptor {
        let native = max(nativeFocalLength35mm, 1.0)
        var resolutions = normalizedResolutions(supportedMaxPhotoDimensions)
        if resolutions.isEmpty {
            resolutions = [PhotoDimensions(width: 4032, height: 3024)]
        }
        let highResolution = resolutions.contains { ($0.resolutionClass?.rawValue ?? 12) >= 24 }
        return PhysicalLensDescriptor(
            id: id,
            kind: kind,
            nativeFocalLength35mm: native,
            opticalCropStops: opticalCropStops(
                kind: kind,
                nativeFocalLength35mm: native,
                hasHighResolutionSensor: highResolution
            ),
            photoResolutions: resolutions,
            capabilities: capabilities
        )
    }

    // MARK: - Best physical lens matching for the six Cinema Glass profiles

    /// Picks the best physical lens + clean zoom factor for any 35mm-equivalent target focal length.
    ///
    /// Examples on iPhone 17 Pro Max (13 / 24 / 100mm physical lenses):
    /// * `Q 28 (28mm)` → Main 24mm @ `1.17×`
    /// * `HC 50 (31mm)` → Main 24mm @ `1.29×`
    /// * `Q3 43 (43mm)` → Main 24mm @ `1.79×`
    /// * `HC 80 (51mm)` → Main 24mm @ `2.125×`
    /// * `Batis 85 (85mm)` → Main 24mm @ `3.54×`
    /// * `HC 150 (93mm)` → Main 24mm @ `3.875×` (or Telephoto 100mm when the Main lens cannot reach)
    ///
    /// A lens can reach any target in `[native, native × cleanZoomLimit]` at optical quality; lenses
    /// that cannot reach the target are compared by their closest achievable focal length. Ties are
    /// broken toward less zoom, then wider glass, so the widest lens that reaches the target wins.
    static func bestMatch(
        targetFocalLength35mm: Double,
        in lenses: [PhysicalLensDescriptor]
    ) -> PhysicalLensMatch? {
        let target = targetFocalLength35mm.isFinite ? max(targetFocalLength35mm, 1.0) : 24.0
        guard !lenses.isEmpty else { return nil }

        struct Candidate {
            let lens: PhysicalLensDescriptor
            let zoom: Double
            let achieved: Double
            let reachError: Double
        }

        var best: Candidate?
        for lens in lenses {
            let native = max(lens.nativeFocalLength35mm, 1.0)
            let rawZoom = target / native
            let zoom = min(max(rawZoom, 1.0), max(lens.cleanZoomLimit, 1.0))
            let achieved = native * zoom
            // Symmetric relative focal error: an exact hit is 0, a lens that cannot reach the
            // target (too wide *or* too long at 1×) is penalised by how far off it lands.
            let reachError = abs(achieved - target) / max(target, 1e-6)
            let candidate = Candidate(lens: lens, zoom: zoom, achieved: achieved, reachError: reachError)

            guard let current = best else {
                best = candidate
                continue
            }
            let better: Bool
            if abs(candidate.reachError - current.reachError) > 1e-6 {
                better = candidate.reachError < current.reachError
            } else if abs(candidate.zoom - current.zoom) > 1e-6 {
                better = candidate.zoom < current.zoom
            } else if candidate.lens.kind.sortRank != current.lens.kind.sortRank {
                better = candidate.lens.kind.sortRank < current.lens.kind.sortRank
            } else {
                better = candidate.lens.nativeFocalLength35mm < current.lens.nativeFocalLength35mm
            }
            if better {
                best = candidate
            }
        }

        guard let winner = best else { return nil }
        let crop = nearestCropStop(on: winner.lens, achievedFocalLength35mm: winner.achieved)
        let digitalCrop = winner.achieved > 0 ? max(1.0, target / winner.achieved) : 1.0
        return PhysicalLensMatch(
            lensID: winner.lens.id,
            lensKind: winner.lens.kind,
            nativeFocalLength35mm: winner.lens.nativeFocalLength35mm,
            crop: crop,
            zoomFactor: winner.zoom,
            achievedFocalLength35mm: winner.achieved,
            digitalCropFactor: digitalCrop
        )
    }

    /// The default starting physical lens: the Main Wide camera (24mm on modern iPhones).
    static func preferredDefaultLens(in descriptors: [PhysicalLensDescriptor]) -> PhysicalLensDescriptor? {
        descriptors
            .filter { $0.kind == .wide }
            .min { abs($0.nativeFocalLength35mm - 24.0) < abs($1.nativeFocalLength35mm - 24.0) }
            ?? descriptors.first
    }

    /// Nearest optical / sensor-crop stop on `lens` for a zoom factor in `[1, cleanZoomLimit]`.
    static func nearestCropStop(
        on lens: PhysicalLensDescriptor,
        achievedFocalLength35mm: Double
    ) -> OpticalCropStop {
        let stops = lens.opticalCropStops
        guard let nearest = stops.min(by: {
            abs($0.focalLength35mm - achievedFocalLength35mm) < abs($1.focalLength35mm - achievedFocalLength35mm)
        }) else {
            return OpticalCropStop(focalLength35mm: lens.nativeFocalLength35mm, zoomFactor: 1.0)
        }
        return nearest
    }

}

#if canImport(AVFoundation)
// MARK: - AVFoundation discovery (called only inside CameraActor)

extension HardwareLensCatalog {
    /// Only **physical** rear cameras are discovered — never the virtual multi-camera devices, so
    /// `device.isExposureModeSupported(.custom)` is `true` and manual shutter / ISO / focus / WB work.
    static let physicalRearDeviceTypes: [AVCaptureDevice.DeviceType] = [
        .builtInUltraWideCamera,
        .builtInWideAngleCamera,
        .builtInTelephotoCamera
    ]

    /// Discovers every **physical** back camera on this device, sorted deterministically.
    static func discoverBackPhysicalDevices() -> [AVCaptureDevice] {
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: physicalRearDeviceTypes,
            mediaType: .video,
            position: .back
        )
        let kindByID = Dictionary(
            uniqueKeysWithValues: session.devices.map { ($0.uniqueID, kind(for: $0)) }
        )
        return session.devices.sorted { lhs, rhs in
            let leftKind = kindByID[lhs.uniqueID] ?? .wide
            let rightKind = kindByID[rhs.uniqueID] ?? .wide
            if leftKind.sortRank != rightKind.sortRank {
                return leftKind.sortRank < rightKind.sortRank
            }
            let leftFOV = Double(lhs.activeFormat.videoFieldOfView)
            let rightFOV = Double(rhs.activeFormat.videoFieldOfView)
            let leftFocal = resolvedNativeFocalLength(kind: leftKind, fieldOfViewDegrees: leftFOV)
            let rightFocal = resolvedNativeFocalLength(kind: rightKind, fieldOfViewDegrees: rightFOV)
            if leftFocal != rightFocal { return leftFocal < rightFocal }
            return lhs.uniqueID < rhs.uniqueID
        }
    }

    /// Maps an `AVCaptureDevice.DeviceType` to its physical lens kind.
    static func kind(for device: AVCaptureDevice) -> PhysicalLensKind {
        switch device.deviceType {
        case .builtInUltraWideCamera: .ultraWide
        case .builtInTelephotoCamera: .telephoto
        default: .wide
        }
    }

    /// Inspects one physical `AVCaptureDevice`: focal length, 48MP-class crop stops, dynamic photo
    /// resolutions from `format.supportedMaxPhotoDimensions` on `isHighestPhotoQualitySupported`
    /// formats, and real ISO / exposure / manual-control capabilities. RAW & depth flags start
    /// `false` and are filled in by `CameraActor` after probing `AVCapturePhotoOutput`.
    static func inspect(_ device: AVCaptureDevice) -> PhysicalLensDescriptor {
        let lensKind = kind(for: device)
        let fieldOfView = Double(device.activeFormat.videoFieldOfView)
        let nativeFocal = resolvedNativeFocalLength(kind: lensKind, fieldOfViewDegrees: fieldOfView)

        var dimensions: [PhotoDimensions] = []
        let active = device.activeFormat
        func maxDimensions(of format: AVCaptureDevice.Format) -> [PhotoDimensions] {
            format.supportedMaxPhotoDimensions.compactMap { dimension in
                let width = Int(dimension.width)
                let height = Int(dimension.height)
                return width > 0 && height > 0 ? PhotoDimensions(width: width, height: height) : nil
            }
        }
        // When the session already selected a highest-photo-quality format (e.g. the 48MP Fusion
        // format on iPhone 17 Pro Max), its own `supportedMaxPhotoDimensions` are authoritative.
        if active.isHighestPhotoQualitySupported {
            dimensions = maxDimensions(of: active)
        }
        if dimensions.isEmpty {
            let highestQualityFormats = device.formats.filter(\.isHighestPhotoQualitySupported)
            let candidates = highestQualityFormats.isEmpty ? device.formats : highestQualityFormats
            for format in candidates {
                dimensions.append(contentsOf: maxDimensions(of: format))
            }
        }
        if dimensions.isEmpty {
            dimensions = maxDimensions(of: active)
        }

        let format = active
        let minDuration = CMTimeGetSeconds(format.minExposureDuration)
        let maxDuration = CMTimeGetSeconds(format.maxExposureDuration)
        let capabilities = PhysicalLensCapabilities(
            minISO: format.minISO,
            maxISO: format.maxISO,
            minExposureSeconds: (minDuration.isFinite && minDuration > 0) ? minDuration : 1.0 / 8000.0,
            maxExposureSeconds: (maxDuration.isFinite && maxDuration > 0) ? maxDuration : 1.0,
            supportsCustomExposure: device.isExposureModeSupported(.custom),
            supportsCustomWhiteBalance: device.isWhiteBalanceModeSupported(.locked),
            supportsLockedFocus: device.isFocusModeSupported(.locked),
            supportsBayerRAW: false,
            supportsAppleProRAW: false,
            supportsDepthData: false
        )
        return makeDescriptor(
            id: device.uniqueID,
            kind: lensKind,
            nativeFocalLength35mm: nativeFocal,
            supportedMaxPhotoDimensions: dimensions,
            capabilities: capabilities
        )
    }
}
#endif
