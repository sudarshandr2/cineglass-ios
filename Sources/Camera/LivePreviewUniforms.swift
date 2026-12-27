import CoreGraphics
import Foundation
import simd

/// 16-byte-aligned live viewfinder uniform block (112 bytes) mirrored field-for-field in
/// `Shaders/LiveViewfinder.metal` (`struct LivePreviewUniforms`).
struct LivePreviewUniforms: Sendable, Equatable {
    var viewport: SIMD4<Float>   // x=drawableWidth, y=drawableHeight, z=rotationSteps, w=focusPeaking
    var look: SIMD4<Float>       // x=mode, y=vignette, z=tintStrength, w=glareStrength
    var tint: SIMD4<Float>       // rgb=glassTint, w=distortionK1
    var halation: SIMD4<Float>   // x=threshold, y=strength, z=radius, w=peakingThreshold
    var extra: SIMD4<Float>      // x=peakingGain, y=contrast, z=glowTintStrength, w=stockSaturation (1.0 neutral)
    var crop: SIMD4<Float>       // x=originX, y=originY, z=width, w=height (normalized rotated-frame crop)
    var meta: SIMD4<UInt32>      // x=sourceWidth, y=sourceHeight (landscape-normalized), z=flags(bit0 fullRange, bit1 filmLUT), w=grainStrength float bits

    /// Landscape-normalized sensor dimensions (`width >= height`) + display rotation steps.
    ///
    /// A portrait-oriented buffer (as delivered in some Portrait configurations) is swapped to
    /// landscape `width >= height` so the aspect ratio is never accidentally inverted 90°; the
    /// working crop + rotation math then runs identically in Portrait and Landscape.
    static func normalizedSensorSize(
        sourceWidth: Int,
        sourceHeight: Int
    ) -> (width: Int, height: Int) {
        let w = max(sourceWidth, 1)
        let h = max(sourceHeight, 1)
        return w >= h ? (w, h) : (h, w)
    }

    /// Display aspect ratio (`width ÷ height`) of the working frame after rotation + crop.
    static func workingDisplayAspectRatio(
        rotationSteps: Int,
        sensorLandscapeAspectRatio: Double,
        crop: CGRect
    ) -> Double {
        let raw = sensorLandscapeAspectRatio.isFinite && sensorLandscapeAspectRatio > 0
            ? sensorLandscapeAspectRatio
            : 4.0 / 3.0
        let sensor = raw >= 1.0 ? raw : 1.0 / raw
        let steps = ((rotationSteps % 4) + 4) % 4
        let rotatedAspect = steps % 2 == 1 ? 1.0 / sensor : sensor
        let cropWidth = crop.width.isFinite && crop.width > 0 ? crop.width : 1.0
        let cropHeight = crop.height.isFinite && crop.height > 0 ? crop.height : 1.0
        let aspect = rotatedAspect * cropWidth / cropHeight
        return aspect.isFinite && aspect > 0 ? aspect : rotatedAspect
    }

    /// Centered normalized sub-rect (`0...1`) of the drawable where the working frame is
    /// aspect-fit (letterboxed / pillarboxed). Mirrors `liveCompositePixel` in
    /// `LiveViewfinder.metal`; identical inputs yield `(0, 0, 1, 1)` (1.0× FOV scale).
    static func aspectFitNormalizedRect(
        workingDisplayAspect: Double,
        drawableWidth: Int,
        drawableHeight: Int
    ) -> CGRect {
        let w = Double(max(drawableWidth, 1))
        let h = Double(max(drawableHeight, 1))
        guard workingDisplayAspect.isFinite, workingDisplayAspect > 0.001 else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let drawableAspect = w / h
        if drawableAspect > workingDisplayAspect {
            let widthFraction = workingDisplayAspect / drawableAspect
            return CGRect(x: (1.0 - widthFraction) * 0.5, y: 0, width: widthFraction, height: 1)
        }
        let heightFraction = drawableAspect / workingDisplayAspect
        return CGRect(x: 0, y: (1.0 - heightFraction) * 0.5, width: 1, height: heightFraction)
    }

    /// Swift inverse of the centered-pivot UV pipeline in `LiveViewfinder.metal`:
    /// view UV (top-leading, normalized) → centered aspect-fit frame → centered focal/aspect
    /// crop → inverse orientation rotation around the center → raw sensor normalized point.
    ///
    /// Mirrors the shader's geometric transform exactly (fit → focal/aspect crop → centered
    /// rotation; the radial distortion term `tint.w` is display-only and intentionally not
    /// inverted, and fit differences below the shader's `1e-3` epsilon are sub-pixel). Returns
    /// `nil` when the tap lands on a Matte Obsidian letterbox / pillarbox bar. Shared by
    /// `LiveMetalViewfinderView` tap-to-focus and the framing-parity tests so the forward
    /// transform and the tap inverse pivot on the same `(0.5, 0.5)` center.
    static func sensorNormalizedPoint(
        forViewNormalized point: CGPoint,
        configuration: LivePreviewConfiguration,
        drawableWidth: Int,
        drawableHeight: Int,
        sensorWidth: Int,
        sensorHeight: Int
    ) -> CGPoint? {
        let sensor = normalizedSensorSize(sourceWidth: sensorWidth, sourceHeight: sensorHeight)
        let steps = ((configuration.rotationSteps % 4) + 4) % 4
        let geometry = framingGeometry(
            configuration: configuration,
            sourceWidth: sensor.width,
            sourceHeight: sensor.height
        )
        let crop = geometry.normalizedCropRect
        let workingAspect = geometry.displayAspectRatio
        let fit = aspectFitNormalizedRect(
            workingDisplayAspect: workingAspect,
            drawableWidth: drawableWidth,
            drawableHeight: drawableHeight
        )
        let frameX = (Double(point.x) - Double(fit.origin.x)) / max(Double(fit.width), 1e-6)
        let frameY = (Double(point.y) - Double(fit.origin.y)) / max(Double(fit.height), 1e-6)
        guard frameX >= 0, frameX <= 1, frameY >= 0, frameY <= 1 else { return nil }
        return AspectCropper.sensorNormalizedPoint(
            fromViewNormalized: CGPoint(x: frameX, y: frameY),
            rotationSteps: steps,
            normalizedCrop: crop
        )
    }

    /// Canonical `FramingGeometry` for a live configuration + sensor/frame pixel size. The live
    /// viewfinder, capture crop and Darkroom preview all derive their normalized rect from this.
    static func framingGeometry(
        configuration: LivePreviewConfiguration,
        sourceWidth: Int,
        sourceHeight: Int
    ) -> FramingGeometry {
        let sensor = normalizedSensorSize(sourceWidth: sourceWidth, sourceHeight: sourceHeight)
        return FramingGeometry(
            sensorSize: FramingGeometry.PixelSize(width: sensor.width, height: sensor.height),
            deviceOrientation: FramingGeometry.orientation(forRotationSteps: configuration.rotationSteps),
            lensCropZoom: configuration.cropZoomFactor,
            aspectRatio: configuration.workingAspectRatio
        )
    }

    /// Builds the ABI block for one drawable + live frame size. The working-aspect center crop is
    /// derived from the canonical `FramingGeometry` (same source of truth as capture / Darkroom),
    /// so a 4:3 sensor framed at 3:2 / 16:9 / 1:1 crops exactly like the exported HEIF/JPEG.
    static func make(
        configuration: LivePreviewConfiguration,
        drawableWidth: Int,
        drawableHeight: Int,
        sourceWidth: Int,
        sourceHeight: Int,
        fullRange: Bool = true
    ) -> LivePreviewUniforms {
        let sensor = normalizedSensorSize(sourceWidth: sourceWidth, sourceHeight: sourceHeight)
        let geometry = framingGeometry(
            configuration: configuration,
            sourceWidth: sensor.width,
            sourceHeight: sensor.height
        )
        let crop = geometry.normalizedCropRect
        let flags: UInt32 = (fullRange ? 1 : 0) | (configuration.usesFilmLUT ? 2 : 0)
        let grainBits = configuration.grainStrength.bitPattern
        return LivePreviewUniforms(
            viewport: SIMD4<Float>(
                Float(max(drawableWidth, 1)),
                Float(max(drawableHeight, 1)),
                Float(configuration.rotationSteps),
                configuration.focusPeaking ? 1.0 : 0.0
            ),
            look: SIMD4<Float>(
                Float(configuration.modeIndex),
                configuration.vignette,
                configuration.tintStrength,
                configuration.glareStrength
            ),
            tint: SIMD4<Float>(
                configuration.tintRGB.x,
                configuration.tintRGB.y,
                configuration.tintRGB.z,
                configuration.distortionK1
            ),
            halation: SIMD4<Float>(
                configuration.halationThreshold,
                configuration.halationStrength,
                configuration.halationRadius,
                configuration.peakingThreshold
            ),
            extra: SIMD4<Float>(
                configuration.peakingGain,
                configuration.contrast,
                configuration.glowTintStrength,
                configuration.stockSaturation
            ),
            crop: SIMD4<Float>(
                Float(crop.origin.x),
                Float(crop.origin.y),
                Float(crop.size.width),
                Float(crop.size.height)
            ),
            meta: SIMD4<UInt32>(
                UInt32(clamping: sensor.width),
                UInt32(clamping: sensor.height),
                flags,
                grainBits
            )
        )
    }
}
