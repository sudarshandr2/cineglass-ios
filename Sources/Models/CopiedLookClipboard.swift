import Foundation

/// Film-emulsion portion of a copied look (grain / halation / fade overrides).
struct CopiedLookFilmSettings: Equatable, Sendable, Codable {
    var halationScale: Double
    var grainScale: Double
    var grainEnabled: Bool
    var negativeFade: Bool?
    var printFade: Bool?

    init(_ lab: FilmLabSettings) {
        halationScale = lab.halationScale
        grainScale = lab.grainScale
        grainEnabled = lab.grainEnabled
        negativeFade = lab.negativeFade
        printFade = lab.printFade
    }
}

/// Tone portion of a copied look (exposure, printer lights, print contrast).
struct CopiedLookToneSettings: Equatable, Sendable, Codable {
    var negativeExposureEV: Double?
    var printerLights: SIMD3<Double>?
    var printContrast: Double?

    init(_ lab: FilmLabSettings) {
        negativeExposureEV = lab.negativeExposureEV
        printerLights = lab.printerLights
        printContrast = lab.printContrast
    }
}

/// In-memory look payload copied from Photo Mode's Looks tab and pasted in Batch Edit.
struct CopiedLook: Equatable, Sendable, Codable {
    let filmStockId: String
    let filmSettings: CopiedLookFilmSettings
    let lensProfileId: String
    let aperture: Double
    let aspect: AspectRatioOption
    let toneSettings: CopiedLookToneSettings
    /// Stage 13A: Lens category carries Tilt-Shift (`tiltStrength` / `tiltAxisDegrees`).
    let tiltStrength: Float
    let tiltAxisDegrees: Float
    /// Stage 13A: Tone/Depth category carries Mist + Hair Matte.
    let mistDensity: Float
    let mistStartMeters: Float
    let mistWarmth: Float
    let hairMatteEnabled: Bool

    init(
        filmStockId: String,
        filmSettings: CopiedLookFilmSettings,
        lensProfileId: String,
        aperture: Double,
        aspect: AspectRatioOption,
        toneSettings: CopiedLookToneSettings,
        tiltStrength: Float = 0.0,
        tiltAxisDegrees: Float = 0.0,
        mistDensity: Float = 0.0,
        mistStartMeters: Float = 2.0,
        mistWarmth: Float = 0.0,
        hairMatteEnabled: Bool = false
    ) {
        self.filmStockId = filmStockId
        self.filmSettings = filmSettings
        self.lensProfileId = lensProfileId
        self.aperture = aperture.isFinite ? aperture : 2.8
        self.aspect = aspect
        self.toneSettings = toneSettings
        self.tiltStrength = tiltStrength.isFinite ? min(max(tiltStrength, 0.0), 1.0) : 0.0
        self.tiltAxisDegrees = tiltAxisDegrees.isFinite ? min(max(tiltAxisDegrees, -90.0), 90.0) : 0.0
        self.mistDensity = mistDensity.isFinite ? min(max(mistDensity, 0.0), 1.0) : 0.0
        self.mistStartMeters = mistStartMeters.isFinite ? min(max(mistStartMeters, 0.5), 15.0) : 2.0
        self.mistWarmth = mistWarmth.isFinite ? min(max(mistWarmth, -1.0), 1.0) : 0.0
        self.hairMatteEnabled = hairMatteEnabled
    }
}

/// Selective categories for applying a copied look (defaults to Film + Tone; Lens is opt-in so
/// per-photo focus points are never accidentally overwritten in a batch).
struct CopiedLookCategories: OptionSet, Sendable, Hashable {
    let rawValue: Int

    static let film = CopiedLookCategories(rawValue: 1 << 0)
    static let lens = CopiedLookCategories(rawValue: 1 << 1)
    static let tone = CopiedLookCategories(rawValue: 1 << 2)
    static let defaultBatch: CopiedLookCategories = [.film, .tone]
    static let all: CopiedLookCategories = [.film, .lens, .tone]
}

/// Mutable edit-state subset used by both `DarkroomState` and batch session updates.
struct CopiedLookState: Equatable, Sendable {
    var filmStockId: String
    var lensProfileId: String
    var aperture: Double
    var aspect: AspectRatioOption
    var lab: FilmLabSettings
    var tiltStrength: Float = 0.0
    var tiltAxisDegrees: Float = 0.0
    var mistDensity: Float = 0.0
    var mistStartMeters: Float = 2.0
    var mistWarmth: Float = 0.0
    var hairMatteEnabled: Bool = false
}

extension CopiedLook {
    /// Applies only the selected categories, leaving every untouched category exactly intact.
    /// Unknown stock / lens IDs are ignored instead of silently corrupting a session.
    func applying(
        to state: CopiedLookState,
        categories: CopiedLookCategories,
        lensCatalog: [LensProfile],
        filmCatalog: [FilmStockProfile]
    ) -> CopiedLookState {
        var result = state
        if categories.contains(.film) {
            let validStock = CameraNoneSelection.isNone(filmStockId)
                || filmCatalog.contains(where: { $0.id == filmStockId })
            if validStock {
                result.filmStockId = filmStockId
            }
            result.lab.halationScale = filmSettings.halationScale
            result.lab.grainScale = filmSettings.grainScale
            result.lab.grainEnabled = filmSettings.grainEnabled
            result.lab.negativeFade = filmSettings.negativeFade
            result.lab.printFade = filmSettings.printFade
        }
        if categories.contains(.lens) {
            let validLens = CameraNoneSelection.isNone(lensProfileId)
                || lensCatalog.contains(where: { $0.id == lensProfileId })
            if validLens {
                result.lensProfileId = lensProfileId
                let lens = lensCatalog.first(where: { $0.id == lensProfileId })
                let range = CameraControlState.apertureRange(for: lens)
                result.aperture = min(max(aperture, range.lowerBound), range.upperBound)
                result.aspect = aspect
            }
            // Lens category copies Tilt-Shift (independent of which lens is mounted).
            result.tiltStrength = tiltStrength
            result.tiltAxisDegrees = tiltAxisDegrees
        }
        if categories.contains(.tone) {
            result.lab.negativeExposureEV = toneSettings.negativeExposureEV
            result.lab.printerLights = toneSettings.printerLights
            result.lab.printContrast = toneSettings.printContrast
            // Tone/Depth category copies Mist + Hair Matte.
            result.mistDensity = mistDensity
            result.mistStartMeters = mistStartMeters
            result.mistWarmth = mistWarmth
            result.hairMatteEnabled = hairMatteEnabled
        }
        return result
    }
}

/// In-memory clipboard for the last `Copy Look` snapshot (never persisted to disk).
@MainActor
final class CopiedLookClipboard {
    static let shared = CopiedLookClipboard()

    private(set) var look: CopiedLook?

    func copy(_ look: CopiedLook) {
        self.look = look
    }

    func paste() -> CopiedLook? {
        look
    }

    func clear() {
        look = nil
    }
}
