import Foundation
import simd

/// 16-byte-aligned live viewfinder uniform block (128 bytes) mirrored field-for-field in
/// `Shaders/LiveViewfinder.metal` (`struct LivePreviewUniforms`).
struct LivePreviewUniforms: Sendable, Equatable {
    var viewport: SIMD4<Float>   // x=drawableWidth, y=drawableHeight, z=rotationSteps, w=focusPeaking
    var look: SIMD4<Float>       // x=mode, y=vignette, z=tintStrength, w=glareStrength
    var tint: SIMD4<Float>       // rgb=glassTint, w=distortionK1
    var halation: SIMD4<Float>   // x=threshold, y=strength, z=radius, w=peakingThreshold
    var extra: SIMD4<Float>      // x=peakingGain, y=contrast, z=glowTintStrength, w=sourceGlowScale
    var crop: SIMD4<Float>       // x=originX, y=originY, z=width, w=height (normalized rotated-frame crop)
    var meta: SIMD4<UInt32>      // x=sourceWidth, y=sourceHeight, z=flags(bit0 fullRange), w=reserved

    /// Builds the ABI block for one drawable + live frame size. The working-aspect center crop is
    /// derived from the actual rotated sensor dimensions (`sourceWidth × sourceHeight`), so a 4:3
    /// sensor framed at 3:2 / 16:9 / 1:1 crops exactly like the exported HEIF/JPEG.
    static func make(
        configuration: LivePreviewConfiguration,
        drawableWidth: Int,
        drawableHeight: Int,
        sourceWidth: Int,
        sourceHeight: Int,
        fullRange: Bool = true
    ) -> LivePreviewUniforms {
        let crop = AspectCropper.normalizedDisplayCrop(
            workingLandscapeAspectRatio: configuration.workingAspectRatio,
            rotationSteps: configuration.rotationSteps,
            sensorLandscapeAspectRatio: Double(max(sourceWidth, 1)) / Double(max(sourceHeight, 1))
        )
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
                1.0
            ),
            crop: SIMD4<Float>(
                Float(crop.origin.x),
                Float(crop.origin.y),
                Float(crop.size.width),
                Float(crop.size.height)
            ),
            meta: SIMD4<UInt32>(
                UInt32(clamping: max(sourceWidth, 1)),
                UInt32(clamping: max(sourceHeight, 1)),
                fullRange ? 1 : 0,
                0
            )
        )
    }
}
