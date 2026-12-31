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
    /// Draw preview-only amber focus peaking (works in both Auto and Manual focus when enabled).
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
    /// Film stock colour saturation (`0` = monochrome B&W, `1` = neutral, `> 1` = Velvia-style).
    var stockSaturation: Float = 1.0
    /// Selected film stock (drives the asynchronous 33³ live film LUT bake).
    var filmStock: FilmStockProfile? = nil
    /// Active film engine: Standard V2 keeps the existing live V2 LUT; Spectral V3/V4 reuse the
    /// Stage 11A GPU point-kernel LUT baker for 1:1 Stage 10E live color parity.
    var filmEngine: FilmEngineVersion = .v2
    /// Film Lab overrides included in the live LUT (printer lights, contrast, saturation, fades).
    var filmOverrides = LabTimingOverrides()
    /// Preview-only highlight zebra hatching (`ViewfinderAssistSettings.zebrasEnabled`).
    var zebrasEnabled: Bool = false
    /// Freeze zebra hatch phase when Reduce Motion is enabled.
    var zebrasReduceMotion: Bool = false
    /// Target 35mm-equivalent focal length selected in the viewfinder.
    var targetFocalLengthMm: Double = 24
    /// Native 35mm-equivalent focal length of the active physical lens (`13` / `24` / `100`).
    var physicalCameraBaseFocalMm: Double = 24
    /// Lightweight live film grain strength (`0` = bypass).
    var grainStrength: Float = 0.0
    /// Live View Depth Experiment Lab bokeh focus plane in meters (tap-to-focus / MF).
    var liveDepthFocusDistanceMeters: Float = 2.0
    /// Active simulated lens aperture (`f/1.2`…`f/8`) for the live bokeh disc gather.
    var liveDepthApertureFNumber: Float = 2.8
    /// Physical base 35mm-equivalent focal length of the uncropped sensor feed (NOT the virtual
    /// target crop focal). Drives both neural metric depth scaling and raw-frame live bokeh CoC so
    /// the focal crop is never double-counted on the raw-oriented depth/bokeh textures.
    var liveDepthFocalLengthMm: Float = 24.0
    /// `false` when the Lens picker is `None`: disables live depth bokeh and all lens character.
    var lensActive: Bool = true
    /// `true` when the Film picker is `None`: bypasses film stock LUT / emulsion / legacy look so
    /// the viewfinder stays clean neutral (no mode contrast trim, saturation, halation or grain).
    var filmBypass: Bool = false

    /// Exact digital crop ratio from the selected focal length to the physical lens base.
    /// Single canonical formula (shared with `AppState.activeCropZoomFactor`, the capture
    /// `RenderRequest` and the persisted Darkroom session):
    /// `max(1, lens.equivalent35mmFocalLength / physicalCameraBaseFocalMm)` — `HC 80` 51mm on the
    /// `24mm` Main = `2.125×`, `Q 28` = `1.17×`, `35mm` = `1.458×`, `< 24mm` on `13mm` Ultra Wide
    /// = `max(1, eq / 13)`.
    var cropZoomFactor: Double {
        AspectCropper.cropZoomFactor(
            targetFocalLengthMm: targetFocalLengthMm,
            physicalBaseFocalMm: physicalCameraBaseFocalMm
        )
    }

    /// Alias used by the live-view framing math and tests.
    var zoomRatio: Double { cropZoomFactor }

    /// `true` when the live film LUT should be sampled instead of the legacy mode approximation.
    var usesFilmLUT: Bool { filmStock != nil }

    /// `true` when the live 3D LUT is baked from Stage 10E Spectral V3/V4 (Display P3 target).
    var usesSpectralLUT: Bool {
        filmStock != nil && (filmEngine == .v3 || filmEngine == .v4)
    }

    /// Shader mode index: `0` Process Zero, `1` Native Film, `2` ProRAW, `3` Apple Max.
    var modeIndex: Int {
        switch processingMode {
        case .processZero: 0
        case .nativeFilm: 1
        case .appleProRAW: 2
        case .appleMaxProcessed: 3
        }
    }

    /// Builds the live configuration from the app's current camera + lens + stock + aspect state.
    ///
    /// When `stock` is supplied, its calibrated halation threshold / strength / radius, colour
    /// balance cast, print contrast and saturation (monochrome B&W → `0`) reach the live Metal
    /// uniforms so every one of the 23 stocks reads distinctly in the viewfinder too.
    static func make(
        processingMode: CaptureProcessingMode,
        rotationSteps: Int,
        focusPeaking: Bool,
        lens: LensProfile?,
        aspectOption: AspectRatioOption,
        orientation: CameraInterfaceOrientation,
        stock: FilmStockProfile? = nil,
        targetFocalLength35mm: Double? = nil,
        physicalCameraBaseFocalMm: Double? = nil,
        filmLab: FilmLabSettings? = nil,
        focusDistanceMeters: Double? = nil,
        aperture: Double? = nil,
        filmEngine: FilmEngineVersion = .v2,
        zebrasEnabled: Bool = false,
        zebrasReduceMotion: Bool = false,
        filmNone: Bool = false
    ) -> LivePreviewConfiguration {
        var config = LivePreviewConfiguration()
        config.processingMode = processingMode
        config.rotationSteps = ((rotationSteps % 4) + 4) % 4
        config.focusPeaking = focusPeaking
        config.filmEngine = filmEngine
        config.zebrasEnabled = zebrasEnabled
        config.zebrasReduceMotion = zebrasReduceMotion
        if let lens {
            config.lensActive = true
            let overrides = lens.characterOverrides ?? LensCharacterOverrides()
            let character = Float(overrides.resolvedCharacter / 100.0)
            let flare = Float(overrides.resolvedFlare / 100.0)
            let vignette = Float(overrides.resolvedVignette / 100.0)
            config.vignette = min(max(0.22 + 0.62 * vignette, 0.0), 1.0)
            let tint = lens.finishing.glassTintRGB
            if tint.count == 3 {
                config.tintRGB = SIMD3(Float(tint[0]), Float(tint[1]), Float(tint[2]))
            }
            config.tintStrength = 0.45 + 0.35 * character
            config.glareStrength = min(max(0.14 + 0.45 * flare, 0.0), 0.8)
            config.distortionK1 = Float(lens.finishing.distortionK1)
            config.halationStrength = 0.18 + 0.34 * character
            config.halationThreshold = 0.86
            config.halationRadius = 2.0 + 1.5 * character
        } else {
            // Lens: None — no simulated bokeh, vignette, tint, swirl or chromatic aberration.
            config.lensActive = false
            config.vignette = 0
            config.tintRGB = SIMD3(1.0, 1.0, 1.0)
            config.tintStrength = 0
            config.glareStrength = 0
            config.distortionK1 = 0
            config.halationStrength = 0
            config.halationThreshold = 0.99
            config.halationRadius = 1.0
        }
        config.filmBypass = filmNone
        config.contrast = filmNone
            ? 1.0
            : (processingMode == .nativeFilm ? 1.08 : (processingMode == .processZero ? 1.0 : 1.02))
        config.glowTintStrength = filmNone
            ? 0
            : (processingMode == .nativeFilm ? 1.0 : 0.55)
        // Lens: None falls back to the 4:3 iPhone sensor native aspect (no lens guide / crop leak).
        let guide = lens?.aspectRatioGuide ?? "4:3"
        config.workingAspectRatio = AspectCropper.resolvedLandscapeAspectRatio(option: aspectOption, lensNativeGuide: guide)
        let resolvedTarget = targetFocalLength35mm ?? lens?.equivalentFocalLength35mm ?? 24
        let resolvedBase = physicalCameraBaseFocalMm ?? resolvedTarget
        config.targetFocalLengthMm = resolvedTarget
        config.physicalCameraBaseFocalMm = resolvedBase
        let resolvedFocus = (focusDistanceMeters ?? 2.0)
        config.liveDepthFocusDistanceMeters = Float(resolvedFocus.isFinite && resolvedFocus > 0.1 ? resolvedFocus : 2.0)
        let resolvedAperture = (aperture ?? 2.8)
        config.liveDepthApertureFNumber = Float(resolvedAperture.isFinite && resolvedAperture >= 1.2 ? resolvedAperture : 2.8)
        // Raw sensor feed is uncropped: use the physical base focal (not the virtual crop target)
        // for neural metric scaling and raw-frame bokeh CoC.
        config.liveDepthFocalLengthMm = Float(resolvedBase.isFinite && resolvedBase > 0 ? resolvedBase : 24.0)
        if let filmLab {
            config.filmOverrides = filmLab.toOverrides()
        }
        if let stock, !filmNone {
            config.filmStock = stock
            config.halationThreshold = Float(min(max(stock.halation.threshold, 0.45), 0.99))
            config.halationStrength = Float(min(max(stock.halation.strength, 0.04), 1.0))
            config.halationRadius = 2.0 + 1.5 * Float(min(max(stock.halation.radiusFraction / 0.014, 0.0), 1.0))
            config.stockSaturation = Float(min(max(stock.export.saturation, 0.0), 1.4))
            config.contrast *= Float(min(max(stock.timing.printContrast, 0.75), 1.35))
            // Visible colour-balance cast: tungsten-balanced stocks run warmer than 5500K daylight.
            let warmth = min(max((5500.0 - stock.resolvedColorBalanceKelvin) / 2300.0, -0.35), 0.55)
            let cast = SIMD3<Float>(Float(1.0 + 0.10 * warmth), 1.0, Float(1.0 - 0.10 * warmth))
            config.tintRGB *= cast
            config.glowTintStrength *= Float(min(max(stock.halation.strength * 1.4 + 0.35, 0.25), 1.2))
            let grainScale = config.filmOverrides.grainEnabled ? max(config.filmOverrides.grainScale, 0) : 0
            let sigma = stock.grain.sigmaRGB.max() ?? 0
            config.grainStrength = Float(min(max(sigma * 4.0 * Double(grainScale), 0.0), 0.16))
        } else if filmNone {
            // Film: None — clean neutral output: no emulsion LUT, grain, or halation.
            config.halationStrength = 0
            config.grainStrength = 0
            config.filmStock = nil
            config.stockSaturation = 1.0
        }
        return config
    }
}
