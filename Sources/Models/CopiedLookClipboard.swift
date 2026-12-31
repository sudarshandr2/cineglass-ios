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

    init(
        filmStockId: String,
        filmSettings: CopiedLookFilmSettings,
        lensProfileId: String,
        aperture: Double,
        aspect: AspectRatioOption,
        toneSettings: CopiedLookToneSettings
    ) {
        self.filmStockId = filmStockId
        self.filmSettings = filmSettings
        self.lensProfileId = lensProfileId
        self.aperture = aperture.isFinite ? aperture : 2.8
        self.aspect = aspect
        self.toneSettings = toneSettings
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
        }
        if categories.contains(.tone) {
            result.lab.negativeExposureEV = toneSettings.negativeExposureEV
            result.lab.printerLights = toneSettings.printerLights
            result.lab.printContrast = toneSettings.printContrast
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
