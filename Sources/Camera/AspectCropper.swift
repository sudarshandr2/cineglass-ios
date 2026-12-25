import CoreGraphics
import Foundation

/// Working aspect-ratio crop chosen in the viewfinder (Stage 9B).
enum AspectRatioOption: String, CaseIterable, Sendable, Hashable, Identifiable, Codable {
    case native
    case ratio4x3
    case ratio3x2
    case ratio16x9
    case ratio185
    case ratio239
    case square

    var id: String { rawValue }

    /// Landscape `width:height` ratio, or `nil` to follow the mounted lens profile.
    var landscapeRatio: Double? {
        switch self {
        case .native: nil
        case .ratio4x3: 4.0 / 3.0
        case .ratio3x2: 3.0 / 2.0
        case .ratio16x9: 16.0 / 9.0
        case .ratio185: 1.85
        case .ratio239: 2.39
        case .square: 1.0
        }
    }

    var label: String {
        switch self {
        case .native: "Native"
        case .ratio4x3: "4:3"
        case .ratio3x2: "3:2"
        case .ratio16x9: "16:9"
        case .ratio185: "1.85:1"
        case .ratio239: "2.39:1"
        case .square: "1:1"
        }
    }

    /// Spoken VoiceOver description.
    var accessibilityName: String {
        switch self {
        case .native: "Lens native aspect ratio"
        case .ratio4x3: "4 by 3"
        case .ratio3x2: "3 by 2"
        case .ratio16x9: "16 by 9"
        case .ratio185: "1.85 to 1 cinema"
        case .ratio239: "2.39 to 1 anamorphic"
        case .square: "1 to 1 square"
        }
    }

    /// Legacy Stage 8 frame-guide mode for ratios that existed before Stage 9B.
    var legacyFrameGuideMode: FrameGuideMode? {
        switch self {
        case .native: .lensNative
        case .ratio4x3: .ratio4x3
        case .ratio3x2: .ratio3x2
        case .ratio185: .ratio185
        case .ratio239: .ratio239
        case .ratio16x9, .square: nil
        }
    }

    /// Stage 8 guide mode that matches this option (16:9 / 1:1 keep the lens-native guide overlay
    /// until the Stage 9C framed-viewfinder redesign).
    var guideModeForOverlay: FrameGuideMode {
        legacyFrameGuideMode ?? .lensNative
    }

    /// Next option in the cycle (`native -> 4:3 -> 3:2 -> 16:9 -> 1.85:1 -> 2.39:1 -> 1:1`).
    var next: AspectRatioOption {
        let all = Self.allCases
        guard let index = all.firstIndex(of: self) else { return .native }
        return all[(index + 1) % all.count]
    }
}

/// Crop result expressed in the upright (orientation-applied) pixel buffer.
struct AspectCropGeometry: Sendable, Equatable {
    /// Pixel dimensions of the full upright frame (swapped for portrait from a landscape sensor).
    let orientedWidth: Int
    let orientedHeight: Int
    /// Centered crop rectangle inside the upright frame (integral pixel coordinates).
    let rect: CGRect
    /// Landscape `width:height` ratio after resolving `.native` against the lens guide.
    let landscapeAspectRatio: Double
}

/// Pure orientation-aware aspect crop + live-viewfinder tap mapping (Stage 9B).
enum AspectCropper {
    /// Resolves the landscape aspect ratio for an option against the lens's native guide string.
    static func resolvedLandscapeAspectRatio(option: AspectRatioOption, lensNativeGuide: String) -> Double {
        if let ratio = option.landscapeRatio { return ratio }
        return FrameGuideGeometry.aspectRatio(from: lensNativeGuide) ?? FrameGuideGeometry.fallbackAspectRatio
    }

    /// `true` when the interface orientation displays a landscape sensor buffer rotated 90°.
    static func isPortrait(_ orientation: CameraInterfaceOrientation) -> Bool {
        switch orientation {
        case .portrait, .portraitUpsideDown: true
        case .landscapeLeft, .landscapeRight, .unknown: false
        }
    }

    /// Upright frame dimensions: swaps the raw sensor buffer width/height for portrait capture.
    static func orientedDimensions(width: Int, height: Int, orientation: CameraInterfaceOrientation) -> (width: Int, height: Int) {
        let w = max(width, 0)
        let h = max(height, 0)
        return isPortrait(orientation) ? (h, w) : (w, h)
    }

    /// Display `width:height` aspect ratio in the current orientation.
    static func orientedAspect(
        option: AspectRatioOption,
        lensNativeGuide: String,
        orientation: CameraInterfaceOrientation
    ) -> Double {
        let landscape = resolvedLandscapeAspectRatio(option: option, lensNativeGuide: lensNativeGuide)
        return isPortrait(orientation) ? 1.0 / landscape : landscape
    }

    /// Largest centered integral crop rect having `aspectWidthOverHeight` inside `width × height`.
    static func centeredCropRect(width: Int, height: Int, aspectWidthOverHeight aspect: Double) -> CGRect {
        let w = max(width, 0)
        let h = max(height, 0)
        guard w > 0, h > 0, aspect.isFinite, aspect > 0 else {
            return CGRect(x: 0, y: 0, width: w, height: h)
        }
        let current = Double(w) / Double(h)
        let cropWidth: Int
        let cropHeight: Int
        if current > aspect {
            // Wider than target: keep full height, trim width.
            cropHeight = h
            cropWidth = max(1, min(w, Int((Double(h) * aspect).rounded())))
        } else {
            // Taller than target: keep full width, trim height.
            cropWidth = w
            cropHeight = max(1, min(h, Int((Double(w) / aspect).rounded())))
        }
        let x = (w - cropWidth) / 2
        let y = (h - cropHeight) / 2
        return CGRect(x: x, y: y, width: cropWidth, height: cropHeight)
    }

    /// Full orientation-aware crop geometry for an option.
    ///
    /// `pixelWidth × pixelHeight` are the raw sensor buffer dimensions (landscape); portrait
    /// orientations swap them so the crop is expressed in the upright display frame.
    static func cropGeometry(
        pixelWidth: Int,
        pixelHeight: Int,
        option: AspectRatioOption,
        lensNativeGuide: String,
        orientation: CameraInterfaceOrientation
    ) -> AspectCropGeometry {
        let landscape = resolvedLandscapeAspectRatio(option: option, lensNativeGuide: lensNativeGuide)
        let oriented = orientedDimensions(width: pixelWidth, height: pixelHeight, orientation: orientation)
        let displayAspect = isPortrait(orientation) ? 1.0 / landscape : landscape
        let rect = centeredCropRect(width: oriented.width, height: oriented.height, aspectWidthOverHeight: displayAspect)
        return AspectCropGeometry(
            orientedWidth: oriented.width,
            orientedHeight: oriented.height,
            rect: rect,
            landscapeAspectRatio: landscape
        )
    }

    /// Center-crops an interleaved RGB float buffer to `rect` (pixel coordinates in the buffer).
    static func cropRGB(
        _ rgb: [Float],
        width: Int,
        height: Int,
        to rect: CGRect
    ) -> (rgb: [Float], width: Int, height: Int)? {
        guard width > 0, height > 0, rgb.count >= width * height * 3 else { return nil }
        let minX = max(0, min(width, Int(rect.minX.rounded())))
        let minY = max(0, min(height, Int(rect.minY.rounded())))
        let maxX = max(minX, min(width, Int(rect.maxX.rounded())))
        let maxY = max(minY, min(height, Int(rect.maxY.rounded())))
        let cropWidth = maxX - minX
        let cropHeight = maxY - minY
        guard cropWidth > 0, cropHeight > 0 else { return nil }
        var out = [Float]()
        out.reserveCapacity(cropWidth * cropHeight * 3)
        for y in minY..<maxY {
            let rowStart = (y * width + minX) * 3
            out.append(contentsOf: rgb[rowStart..<(rowStart + cropWidth * 3)])
        }
        return (out, cropWidth, cropHeight)
    }

    /// Normalized live-viewfinder crop inside the rotated sensor frame for a working aspect ratio.
    ///
    /// Aspect-fill semantics: a working frame wider than the rotated sensor crops top/bottom;
    /// a narrower frame crops left/right; a matching frame shows the full sensor.
    /// - Parameters:
    ///   - workingLandscapeAspectRatio: target frame ratio (landscape width ÷ height).
    ///   - rotationSteps: clockwise display rotation applied to the sensor buffer (`0...3`).
    ///   - sensorLandscapeAspectRatio: raw sensor buffer aspect (landscape width ÷ height, 4:3 on iPhone).
    static func normalizedDisplayCrop(
        workingLandscapeAspectRatio: Double,
        rotationSteps: Int,
        sensorLandscapeAspectRatio: Double = 4.0 / 3.0
    ) -> CGRect {
        let sensor = sensorLandscapeAspectRatio.isFinite && sensorLandscapeAspectRatio > 0.05 ? sensorLandscapeAspectRatio : 4.0 / 3.0
        let working = workingLandscapeAspectRatio.isFinite && workingLandscapeAspectRatio > 0.05 ? workingLandscapeAspectRatio : sensor
        let steps = ((rotationSteps % 4) + 4) % 4
        let portrait = steps % 2 == 1
        let sensorDisplayAspect = portrait ? 1.0 / sensor : sensor
        let targetDisplayAspect = portrait ? 1.0 / working : working
        if targetDisplayAspect >= sensorDisplayAspect {
            // Working frame is wider than the sensor: keep full width, crop top/bottom.
            let heightFraction = min(1.0, sensorDisplayAspect / targetDisplayAspect)
            return CGRect(x: 0, y: (1.0 - heightFraction) * 0.5, width: 1.0, height: heightFraction)
        } else {
            // Working frame is narrower than the sensor: keep full height, crop left/right.
            let widthFraction = min(1.0, targetDisplayAspect / sensorDisplayAspect)
            return CGRect(x: (1.0 - widthFraction) * 0.5, y: 0, width: widthFraction, height: 1.0)
        }
    }

    /// Convenience overload resolving the option against the lens guide for a 4:3 iPhone sensor.
    static func normalizedDisplayCrop(
        option: AspectRatioOption,
        lensNativeGuide: String,
        orientation: CameraInterfaceOrientation,
        sensorLandscapeAspectRatio: Double = 4.0 / 3.0
    ) -> CGRect {
        let working = resolvedLandscapeAspectRatio(option: option, lensNativeGuide: lensNativeGuide)
        let steps = isPortrait(orientation) ? 1 : 0
        return normalizedDisplayCrop(
            workingLandscapeAspectRatio: working,
            rotationSteps: steps,
            sensorLandscapeAspectRatio: sensorLandscapeAspectRatio
        )
    }

    /// Maps a normalized viewfinder tap `(u, v)` (origin top-leading of the displayed preview) to
    /// an `AVCaptureDevice` focus point in the raw landscape sensor's normalized coordinates.
    ///
    /// * `rotationSteps`: clockwise display rotation applied to the sensor buffer
    ///   (`0` landscape right, `1` portrait, `2` landscape left, `3` upside-down portrait).
    /// * `normalizedCrop`: the center crop of the rotated sensor shown by the viewfinder
    ///   (defaults to the full frame).
    static func sensorNormalizedPoint(
        fromViewNormalized viewPoint: CGPoint,
        rotationSteps: Int,
        normalizedCrop: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    ) -> CGPoint {
        let u = min(max(Double(viewPoint.x), 0.0), 1.0)
        let v = min(max(Double(viewPoint.y), 0.0), 1.0)
        // View -> rotated display frame (before crop).
        let dx = Double(normalizedCrop.origin.x) + u * Double(normalizedCrop.width)
        let dy = Double(normalizedCrop.origin.y) + v * Double(normalizedCrop.height)
        // Inverse of the clockwise display rotation: display (dx, dy) -> raw sensor (xs, ys).
        let steps = ((rotationSteps % 4) + 4) % 4
        let xs: Double
        let ys: Double
        switch steps {
        case 1: // 90° clockwise: display (u,v) came from sensor (v, 1-u)
            xs = dy
            ys = 1.0 - dx
        case 2: // 180°
            xs = 1.0 - dx
            ys = 1.0 - dy
        case 3: // 270° clockwise
            xs = 1.0 - dy
            ys = dx
        default: // 0°
            xs = dx
            ys = dy
        }
        return CGPoint(x: min(max(xs, 0.0), 1.0), y: min(max(ys, 0.0), 1.0))
    }

    /// Rotation steps derived from an `AVCaptureConnection.videoRotationAngle`.
    static func rotationSteps(forVideoRotationAngle angle: CGFloat) -> Int {
        let normalized = CameraVideoRotation.normalizedAngle(angle)
        let steps = Int((normalized / 90.0).rounded())
        return ((steps % 4) + 4) % 4
    }
}
