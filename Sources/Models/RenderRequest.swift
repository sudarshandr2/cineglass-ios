import Foundation

/// Optical rendering tier (PLAN.md §4.1).
///
/// * `.interactivePreview` — 1024 px long edge, cached depth map, 64 background /
///   48 foreground PSF samples, skips Richardson-Lucy iterations (~80–150 ms target).
/// * `.fullCinemaExport` — full resolution up to 12 MP, 448/384 gather samples
///   (stepped down by `MemoryBudgetMonitor` under memory pressure), full RL.
enum RenderQualityTier: String, Sendable, Codable, Equatable {
    case interactivePreview
    case fullCinemaExport

    /// Stage 15 background PSF gather sample count (interactive tier).
    var interactiveBackgroundSamples: Int { 64 }
    /// Stage 19 foreground PSF gather sample count (interactive tier).
    var interactiveForegroundSamples: Int { 48 }
    /// Stage 15 background PSF gather sample count (full export; scaled by memory tier).
    var fullBackgroundSamples: Int { 448 }
    /// Stage 19 foreground PSF gather sample count (full export; scaled by memory tier).
    var fullForegroundSamples: Int { 384 }

    var backgroundGatherSamples: Int {
        self == .interactivePreview ? interactiveBackgroundSamples : fullBackgroundSamples
    }

    var foregroundGatherSamples: Int {
        self == .interactivePreview ? interactiveForegroundSamples : fullForegroundSamples
    }

    /// Stage 16/20 Richardson-Lucy iteration count (0 = cleanly skipped).
    var rlIterations: Int {
        self == .interactivePreview ? 0 : 4
    }

    /// Long-edge working resolution limit (`nil` = native resolution).
    var maxLongEdge: Int? {
        self == .interactivePreview ? 1024 : nil
    }

    var isInteractive: Bool {
        self == .interactivePreview
    }

    /// Numeric quality tier carried into `GatherUniforms.options.x`.
    var gatherQualityIndex: Int {
        self == .interactivePreview ? 0 : 2
    }
}

/// Radiometric execution mode of `MasterRenderCoordinator` (PLAN.md §4.1).
enum PipelineMode: String, Sendable, Codable, Equatable, CaseIterable {
    /// Film V2 Steps 1–5 → Optical Stages 1–23 → Film V2 Steps 6–15 (default).
    case cinemaFull
    /// Linear demosaic → Optical Stages 1–23 → sRGB export.
    case opticalOnly
    /// Existing Stage 4 Film V2 path (all 15 steps, no optical engine).
    case filmOnly

    /// Value embedded in the PhotoKit EXIF `UserComment` JSON `"pipeline"` field.
    var pipelineTag: String {
        switch self {
        case .cinemaFull: "Optical23+FilmV2"
        case .opticalOnly: "Optical23"
        case .filmOnly: "FilmV2"
        }
    }

    /// Human-readable label used by the Darkroom pipeline picker and recipe rows.
    var displayName: String {
        switch self {
        case .cinemaFull: "Cinema Full"
        case .opticalOnly: "Optical Only"
        case .filmOnly: "Film Only"
        }
    }

    /// Compact spoken description for VoiceOver value announcements.
    var accessibilityDescription: String {
        switch self {
        case .cinemaFull: "Cinema Full, optical 23 stages plus Film V2"
        case .opticalOnly: "Optical Only, 23 stages without film"
        case .filmOnly: "Film Only, Film V2 without optical stages"
        }
    }
}

/// Complete immutable render request consumed by `MasterRenderCoordinator`.
struct RenderRequest: Sendable, Equatable {
    let mode: PipelineMode
    let stock: FilmStockProfile
    let lens: LensProfile
    /// Physical f-number (`nil` = lens open stop).
    let aperture: Double?
    /// Manual 35mm-equivalent focal length override.
    let manualFocalLengthMM: Double?
    /// Manual metric focus distance override (meters).
    let manualFocusDistanceMeters: Double?
    /// Tap-to-focus pixel coordinate (`nil` = frame center).
    let focusTapX: Int?
    let focusTapY: Int?
    let overrides: LabTimingOverrides
    let qualityTier: RenderQualityTier
    let applyGlare: Bool
    let applyDistortion: Bool
    let maxCoCPx: Double?
    let backgroundSamplesOverride: Int?
    let foregroundSamplesOverride: Int?
    /// Exact centered focal crop (`max(1, targetFocal / physicalBase)`) persisted per session.
    let cropZoomFactor: Double
    /// Working aspect-ratio crop (resolved against `lensNativeGuide`); `nil` = no aspect crop.
    let aspectRatioOption: AspectRatioOption?
    /// Lens-native aspect guide used to resolve `.native`.
    let lensNativeGuide: String
    /// Capture interface orientation used to center/rotate the crop to upright output.
    let captureOrientation: CameraInterfaceOrientation
    /// Tap-to-focus point normalized in the rendered (cropped) frame (`nil` = use legacy pixels).
    let focusPointNormalized: SIMD2<Float>?
    /// Native 35mm-equivalent focal length of the physical lens the frame was CAPTURED on
    /// (`nil` = derive `target / cropZoomFactor`). Used only for the metric focal handed to Depth
    /// Pro 2 when it estimates on the full (uncropped) sensor frame, so a retroactive lens swap
    /// never distorts depth distances.
    let fullFrameFocalLength35mm: Double?
    /// RGB-guided depth edge upsampler toggle. `nil` = automatic (ON for `.cinemaFull` and
    /// `.fullCinemaExport`, OFF for interactive `.opticalOnly` previews).
    let guidedDepthUpsampleEnabled: Bool?
    /// RGB-guided depth edge upsampler strength `0...1`. `nil` = `1.0` when enabled.
    let guidedDepthUpsampleStrength: Double?
    /// `false` when the Lens picker is `None`: skips Optical23 depth/bokeh/vignette/swirl/CA.
    let applyOptical: Bool
    /// `false` when the Film picker is `None`: skips film stock LUT / emulsion / grain / halation.
    let applyFilm: Bool
    /// Film engine selection for the film stage (`Standard V2` default, opt-in `Spectral V3` / `V4`).
    /// Only consulted when `applyFilm == true`; `Film: None` still bypasses both engines.
    let filmEngineVersion: FilmEngineVersion
    /// Stage 12B batch export: keep the Depth Pro 2 model resident between serial items;
    /// `BatchRenderCoordinator` owns the single unload teardown at batch completion/cancellation.
    let retainDepthModelAfterGuided: Bool
    /// Stage 13A: per-photo Vision hair-sharp bokeh matte (strictly bypassed when `applyOptical == false`).
    let hairMatteEnabled: Bool
    /// Stage 13A: physical volumetric mist density (`0...1`; `<= 0.001` = zero-cost bypass).
    let mistDensity: Float
    /// Stage 13A: mist start plane in meters (`0.5...25.0`).
    let mistStartMeters: Float
    /// Stage 13A: mist warmth (`-1` cool blue-gray ... `+1` warm golden haze).
    let mistWarmth: Float
    /// Stage 13A: computational Scheimpflug tilt-shift strength (`0...1`; `0` = flat focus plane).
    let tiltStrength: Float
    /// Stage 13A: tilt-shift plane axis in degrees (`-90...90`).
    let tiltAxisDegrees: Float
    /// Stage 13A: embed an ISO 21496-1 HDR gain map in capture / Gallery export output.
    let hdrGainMapEnabled: Bool
    /// Stage 13A: HDR highlight headroom in stops (`2.0` / `2.5` / `3.0`).
    let hdrHeadroomStops: Float

    /// Resolved `0...1` guided depth upsampler strength for this request.
    var resolvedGuidedDepthUpsampleStrength: Double {
        let enabled = guidedDepthUpsampleEnabled
            ?? (mode == .cinemaFull || qualityTier == .fullCinemaExport)
        guard enabled else { return 0.0 }
        let raw = guidedDepthUpsampleStrength ?? 1.0
        guard raw.isFinite else { return 1.0 }
        return min(max(raw, 0.0), 1.0)
    }

    /// `true` when volumetric mist must run (`mistDensity > 0.001`).
    var hasMist: Bool { mistDensity > 0.001 }

    /// `true` when the Scheimpflug tilted focal plane must run (`tiltStrength > 0`).
    var hasTiltShift: Bool { tiltStrength > 1e-4 }

    /// `true` when the HDR gain map is requested for a full-resolution export / capture encode.
    var wantsHDRGainMap: Bool { hdrGainMapEnabled && qualityTier == .fullCinemaExport }

    init(
        mode: PipelineMode = .cinemaFull,
        stock: FilmStockProfile,
        lens: LensProfile,
        aperture: Double? = nil,
        manualFocalLengthMM: Double? = nil,
        manualFocusDistanceMeters: Double? = nil,
        focusTapX: Int? = nil,
        focusTapY: Int? = nil,
        overrides: LabTimingOverrides = LabTimingOverrides(),
        qualityTier: RenderQualityTier = .fullCinemaExport,
        applyGlare: Bool = true,
        applyDistortion: Bool = true,
        maxCoCPx: Double? = nil,
        backgroundSamplesOverride: Int? = nil,
        foregroundSamplesOverride: Int? = nil,
        cropZoomFactor: Double = 1.0,
        aspectRatioOption: AspectRatioOption? = nil,
        lensNativeGuide: String = "3:2",
        captureOrientation: CameraInterfaceOrientation = .unknown,
        focusPointNormalized: SIMD2<Float>? = nil,
        fullFrameFocalLength35mm: Double? = nil,
        guidedDepthUpsampleEnabled: Bool? = nil,
        guidedDepthUpsampleStrength: Double? = nil,
        applyOptical: Bool = true,
        applyFilm: Bool = true,
        filmEngineVersion: FilmEngineVersion = .v2,
        retainDepthModelAfterGuided: Bool = false,
        hairMatteEnabled: Bool = false,
        mistDensity: Float = 0.0,
        mistStartMeters: Float = 2.0,
        mistWarmth: Float = 0.0,
        tiltStrength: Float = 0.0,
        tiltAxisDegrees: Float = 0.0,
        hdrGainMapEnabled: Bool = false,
        hdrHeadroomStops: Float = ProOpticsSettings.defaultHeadroomStops
    ) {
        self.mode = mode
        self.stock = stock
        self.lens = lens
        self.aperture = aperture
        self.manualFocalLengthMM = manualFocalLengthMM
        self.manualFocusDistanceMeters = manualFocusDistanceMeters
        self.focusTapX = focusTapX
        self.focusTapY = focusTapY
        self.overrides = overrides
        self.qualityTier = qualityTier
        self.applyGlare = applyGlare
        self.applyDistortion = applyDistortion
        self.maxCoCPx = maxCoCPx
        self.backgroundSamplesOverride = backgroundSamplesOverride
        self.foregroundSamplesOverride = foregroundSamplesOverride
        self.cropZoomFactor = cropZoomFactor
        self.aspectRatioOption = aspectRatioOption
        self.lensNativeGuide = lensNativeGuide
        self.captureOrientation = captureOrientation
        self.focusPointNormalized = focusPointNormalized
        self.fullFrameFocalLength35mm = fullFrameFocalLength35mm
        self.guidedDepthUpsampleEnabled = guidedDepthUpsampleEnabled
        self.guidedDepthUpsampleStrength = guidedDepthUpsampleStrength
        self.applyOptical = applyOptical
        self.applyFilm = applyFilm
        self.filmEngineVersion = filmEngineVersion
        self.retainDepthModelAfterGuided = retainDepthModelAfterGuided
        self.hairMatteEnabled = hairMatteEnabled
        self.mistDensity = mistDensity.isFinite ? min(max(mistDensity, 0.0), 1.0) : 0.0
        self.mistStartMeters = mistStartMeters.isFinite ? min(max(mistStartMeters, 0.5), 15.0) : 2.0
        self.mistWarmth = mistWarmth.isFinite ? min(max(mistWarmth, -1.0), 1.0) : 0.0
        self.tiltStrength = tiltStrength.isFinite ? min(max(tiltStrength, 0.0), 1.0) : 0.0
        self.tiltAxisDegrees = tiltAxisDegrees.isFinite ? min(max(tiltAxisDegrees, -90.0), 90.0) : 0.0
        self.hdrGainMapEnabled = hdrGainMapEnabled
        self.hdrHeadroomStops = ProOpticsSettings.sanitizedHeadroom(hdrHeadroomStops)
    }

    /// True when neither optical nor film effect is active (clean neutral pass-through).
    var isNeutralBypass: Bool { !applyOptical && !applyFilm }
}
