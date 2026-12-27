import CoreGraphics
import Foundation

/// Single source of truth for CineGlass framing (Stage 9C).
///
/// Pure, `Sendable`, `Equatable`, `Codable` value that derives every framing number from
/// `(sensorSize, deviceOrientation, lensCropZoom, aspectRatio)`:
/// * the exact centered normalized crop rect (`CGRect` inside `[0, 1]²`) used by the live Metal
///   viewfinder **and** the capture / optical pipeline,
/// * the upright output pixel dimensions of the saved render,
/// * the rotation steps / upright orientation applied to a raw sensor buffer.
///
/// The live viewfinder (`LivePreviewUniforms`), capture / export crop
/// (`AspectCropper.captureCropGeometry` → `MasterRenderCoordinator`) and Darkroom's upright
/// pre-framed opening preview all call this one initializer, so viewfinder FOV, captured pixels
/// and the first Darkroom frame can never disagree.
struct FramingGeometry: Sendable, Equatable, Codable {
    struct PixelSize: Sendable, Equatable, Codable {
        let width: Int
        let height: Int

        init(width: Int, height: Int) {
            self.width = max(width, 1)
            self.height = max(height, 1)
        }
    }

    /// Raw sensor buffer size in pixels (landscape or already-upright as delivered).
    let sensorSize: PixelSize
    /// Capture / display orientation of the device.
    let deviceOrientation: CameraInterfaceOrientation
    /// Centered focal-length crop ratio `max(1, targetFocal / physicalBase)`.
    let lensCropZoom: Double
    /// Landscape working aspect ratio (already resolved against the lens native guide).
    let aspectRatio: Double

    // Derived values are stored so a `FramingGeometry` snapshot round-trips through Codable and
    // all three consumers read the exact same numbers without recomputing floating point math.
    let sensorLandscapeAspectRatio: Double
    let normalizedOriginX: Double
    let normalizedOriginY: Double
    let normalizedWidth: Double
    let normalizedHeight: Double
    /// Rotation steps applied to the source buffer to reach the upright display frame
    /// (0 when the source already matches the capture orientation).
    let rotationSteps: Int
    let uprightWidth: Int
    let uprightHeight: Int
    let outputWidth: Int
    let outputHeight: Int

    /// Exact normalized crop rect inside the upright display frame (`[0, 1]²`).
    var normalizedCropRect: CGRect {
        CGRect(x: normalizedOriginX, y: normalizedOriginY, width: normalizedWidth, height: normalizedHeight)
    }

    /// Live viewfinder crop — intentionally the exact same rect as `normalizedCropRect`.
    var viewfinderRect: CGRect { normalizedCropRect }

    /// Upright display dimensions before the crop (sensor dimensions rotated for portrait).
    var uprightSize: PixelSize { PixelSize(width: uprightWidth, height: uprightHeight) }

    /// Upright display aspect after the centered crop (`width ÷ height` in display coordinates).
    var displayAspectRatio: Double {
        // For portrait orientations the crop steps are always odd even when the supplied buffer
        // was already upright (`rotationSteps == 0`), so derive the display parity from the
        // orientation itself, matching `normalizedDisplayCrop`.
        let knownOrientation = deviceOrientation != .unknown
        let displayParity = knownOrientation
            ? AspectCropper.orientationRotationSteps(deviceOrientation) % 2
            : 0
        let sensorDisplayAspect = displayParity == 1
            ? 1.0 / max(sensorLandscapeAspectRatio, 1e-6)
            : sensorLandscapeAspectRatio
        let aspect = sensorDisplayAspect * normalizedWidth / max(normalizedHeight, 1e-9)
        return aspect.isFinite && aspect > 0 ? aspect : sensorDisplayAspect
    }

    init(
        sensorSize: PixelSize,
        deviceOrientation: CameraInterfaceOrientation,
        lensCropZoom: Double,
        aspectRatio: Double
    ) {
        let width = max(sensorSize.width, 1)
        let height = max(sensorSize.height, 1)
        let zoom = lensCropZoom.isFinite ? max(1.0, lensCropZoom) : 1.0
        let sensorLandscape = Double(max(width, height)) / Double(max(min(width, height), 1))
        let resolvedAspect = aspectRatio.isFinite && aspectRatio > 0.05 ? aspectRatio : sensorLandscape
        let knownOrientation = deviceOrientation != .unknown
        let displaySteps = knownOrientation ? AspectCropper.orientationRotationSteps(deviceOrientation) : 0
        let desiredPortrait = AspectCropper.isPortrait(deviceOrientation)
        let sourceIsLandscape = width >= height
        let needsRotation = knownOrientation && (sourceIsLandscape != !desiredPortrait)
        let uprightSteps = needsRotation ? displaySteps : 0
        let crop = AspectCropper.normalizedDisplayCrop(
            workingLandscapeAspectRatio: resolvedAspect,
            rotationSteps: displaySteps,
            sensorLandscapeAspectRatio: sensorLandscape,
            cropZoomFactor: zoom
        )
        let swapsAxes = needsRotation && displaySteps % 2 == 1
        let resolvedUprightWidth = swapsAxes ? height : width
        let resolvedUprightHeight = swapsAxes ? width : height
        let outputWidth = max(1, Int((Double(resolvedUprightWidth) * Double(crop.width)).rounded()))
        let outputHeight = max(1, Int((Double(resolvedUprightHeight) * Double(crop.height)).rounded()))

        self.sensorSize = PixelSize(width: width, height: height)
        self.deviceOrientation = deviceOrientation
        self.lensCropZoom = zoom
        self.aspectRatio = resolvedAspect
        self.sensorLandscapeAspectRatio = sensorLandscape
        self.normalizedOriginX = Double(crop.origin.x)
        self.normalizedOriginY = Double(crop.origin.y)
        self.normalizedWidth = Double(crop.width)
        self.normalizedHeight = Double(crop.height)
        self.rotationSteps = uprightSteps
        self.uprightWidth = resolvedUprightWidth
        self.uprightHeight = resolvedUprightHeight
        self.outputWidth = outputWidth
        self.outputHeight = outputHeight
    }

    /// Convenience initializer resolving an `AspectRatioOption` against the lens native guide.
    init(
        sensorSize: PixelSize,
        deviceOrientation: CameraInterfaceOrientation,
        lensCropZoom: Double,
        aspectRatio option: AspectRatioOption,
        lensNativeGuide: String
    ) {
        let resolved = AspectCropper.resolvedLandscapeAspectRatio(option: option, lensNativeGuide: lensNativeGuide)
        self.init(
            sensorSize: sensorSize,
            deviceOrientation: deviceOrientation,
            lensCropZoom: lensCropZoom,
            aspectRatio: resolved
        )
    }

    /// Inverse map of the clockwise display rotation steps (`0...3`).
    static func orientation(forRotationSteps steps: Int) -> CameraInterfaceOrientation {
        switch ((steps % 4) + 4) % 4 {
        case 0: .landscapeRight
        case 1: .portrait
        case 2: .landscapeLeft
        default: .portraitUpsideDown
        }
    }

    /// Crop rect in pixel coordinates of an **already upright** image of `width × height`
    /// (e.g. the Darkroom quick preview decoded with `kCGImageSourceCreateThumbnailWithTransform`).
    func pixelCropRect(inWidth width: Int, height: Int) -> CGRect {
        let w = Double(max(width, 1))
        let h = Double(max(height, 1))
        let minX = min(max((normalizedOriginX * w).rounded(), 0), w - 1)
        let minY = min(max((normalizedOriginY * h).rounded(), 0), h - 1)
        let maxX = min(max(((normalizedOriginX + normalizedWidth) * w).rounded(), minX + 1), w)
        let maxY = min(max(((normalizedOriginY + normalizedHeight) * h).rounded(), minY + 1), h)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}
