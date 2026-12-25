import CoreGraphics
import Foundation
import simd

/// Per-frame configuration for the Stage 9B 60 fps Metal live viewfinder.
///
/// Pure `Sendable` value assembled on `MainActor` from the active `CaptureProcessingMode`, the
/// mounted `LensProfile` (vignette / glass tint / glare / distortion / character), MF focus
/// peaking state, interface rotation and the working aspect-ratio crop.
struct LivePreviewConfiguration: Sendable, Equatable {
    var processingMode: CaptureProcessingMode = .nativeFilm
    /// Clockwise display rotation steps (`0` landscape right, `1` portrait, `2` landscape left).
    var rotationSteps: Int = 1
    /// Draw Tungsten Amber focus peaking while manual focus is active.
    var focusPeaking: Bool = false
    /// Live lens mechanical vignette strength (`0...1`).
    var vignette: Float = 0.45
    /// Live optical glass tint (linear gain).
    var tintRGB: SIMD3<Float> = SIMD3(1.0, 1.0, 1.0)
    /// Blend strength of the glass tint (`0...1`).
    var tintStrength: Float = 0.55
    /// Angular veiling glare + halation glow strength (`0...1`).
    var glareStrength: Float = 0.25
    /// Subtle radial distortion coefficient `k1`.
    var distortionK1: Float = 0.0
    var halationThreshold: Float = 0.85
    var halationStrength: Float = 0.35
    var halationRadius: Float = 2.0
    var peakingThreshold: Float = 0.09
    var peakingGain: Float = 0.85
    /// Mode contrast trim.
    var contrast: Float = 1.0
    /// Tint energy applied to the extracted highlight glow (`0...1.5`).
    var glowTintStrength: Float = 1.0
    /// Working aspect-ratio crop expressed as landscape `width ÷ height` (3:2 = 1.5, 16:9 = 1.777…).
    var workingAspectRatio: Double = 1.5

    /// Shader mode index: `0` Process Zero, `1` Native Film, `2` ProRAW, `3` Apple Max.
    var modeIndex: Int {
        switch processingMode {
        case .processZero: 0
        case .nativeFilm: 1
        case .appleProRAW: 2
        case .appleMaxProcessed: 3
        }
    }

    /// Builds the live configuration from the app's current camera + lens + aspect state.
    static func make(
        processingMode: CaptureProcessingMode,
        rotationSteps: Int,
        focusPeaking: Bool,
        lens: LensProfile?,
        aspectOption: AspectRatioOption,
        orientation: CameraInterfaceOrientation
    ) -> LivePreviewConfiguration {
        var config = LivePreviewConfiguration()
        config.processingMode = processingMode
        config.rotationSteps = ((rotationSteps % 4) + 4) % 4
        config.focusPeaking = focusPeaking
        let overrides = lens?.characterOverrides ?? LensCharacterOverrides()
        let character = Float(overrides.resolvedCharacter / 100.0)
        let flare = Float(overrides.resolvedFlare / 100.0)
        let vignette = Float(overrides.resolvedVignette / 100.0)
        config.vignette = min(max(0.22 + 0.62 * vignette, 0.0), 1.0)
        if let tint = lens?.finishing.glassTintRGB, tint.count == 3 {
            config.tintRGB = SIMD3(Float(tint[0]), Float(tint[1]), Float(tint[2]))
        }
        config.tintStrength = 0.45 + 0.35 * character
        config.glareStrength = min(max(0.14 + 0.45 * flare, 0.0), 0.8)
        config.distortionK1 = Float(lens?.finishing.distortionK1 ?? 0.0)
        config.halationStrength = 0.18 + 0.34 * character
        config.halationThreshold = 0.86
        config.halationRadius = 2.0 + 1.5 * character
        config.contrast = processingMode == .nativeFilm ? 1.08 : (processingMode == .processZero ? 1.0 : 1.02)
        config.glowTintStrength = processingMode == .nativeFilm ? 1.0 : 0.55
        let guide = lens?.aspectRatioGuide ?? "3:2"
        config.workingAspectRatio = AspectCropper.resolvedLandscapeAspectRatio(option: aspectOption, lensNativeGuide: guide)
        return config
    }
}
