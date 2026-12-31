import Foundation

/// Catalog IDs available to a look director. Keeping this explicit makes both the on-device
/// Foundation Models backend and the offline rule-based backend constrained to real CineGlass
/// profiles.
struct LookDirectorCatalog: Sendable, Equatable {
    let stockIDs: [String]
    let lensIDs: [String]
    let defaultStockID: String
    let defaultLensID: String

    static func load(from bundle: Bundle = .main) -> LookDirectorCatalog {
        let stocks = FilmStockLoader.loadCatalog(from: bundle)
        let lenses = LensProfileLoader.loadAllCatalog(from: bundle)
        let fallbackStock = stocks.first?.id ?? FilmStockOption.default.rawValue
        let fallbackLens = lenses.first?.id ?? CameraNoneSelection.id
        return LookDirectorCatalog(
            stockIDs: stocks.map(\.id),
            lensIDs: lenses.map(\.id),
            defaultStockID: fallbackStock,
            defaultLensID: fallbackLens
        )
    }
}

/// Validated, deterministic description of a look produced by either director backend. Applying
/// it only updates real CineGlass edit fields (never synthesizes pixels).
struct DirectedLook: Equatable, Sendable, Codable {
    var filmStockId: String
    var lensProfileId: String?
    var aperture: Double?
    var negativeExposureEV: Double?
    var printerLights: SIMD3<Double>?
    var printContrast: Double?
    var halationScale: Double = 1.0
    var grainScale: Double = 1.0
    var grainEnabled: Bool = true
    var rationale: String = ""

    /// Clamps every numeric slider to `ParameterScale` / `FilmLabSettings` bounds and rejects IDs
    /// that are not in the live catalog.
    func sanitized(against catalog: LookDirectorCatalog) -> DirectedLook {
        var copy = self
        if !catalog.stockIDs.contains(copy.filmStockId) {
            copy.filmStockId = catalog.defaultStockID
        }
        if let lens = copy.lensProfileId, !catalog.lensIDs.contains(lens) {
            copy.lensProfileId = nil
            copy.aperture = nil
        }
        if let aperture = copy.aperture {
            copy.aperture = min(max(aperture.isFinite ? aperture : 2.8, 0.95), 16.0)
        }
        if let ev = copy.negativeExposureEV {
            copy.negativeExposureEV = min(
                max(ev.isFinite ? ev : 0, FilmLabSettings.minimumNegativeEV),
                FilmLabSettings.maximumNegativeEV
            )
        }
        if let lights = copy.printerLights {
            let range = FilmLabSettings.printerLightRange
            copy.printerLights = SIMD3<Double>(
                min(max(lights.x.isFinite ? lights.x : 25, range.lowerBound), range.upperBound),
                min(max(lights.y.isFinite ? lights.y : 25, range.lowerBound), range.upperBound),
                min(max(lights.z.isFinite ? lights.z : 25, range.lowerBound), range.upperBound)
            )
        }
        if let contrast = copy.printContrast {
            let range = FilmLabSettings.printContrastRange
            copy.printContrast = min(max(contrast.isFinite ? contrast : 1, range.lowerBound), range.upperBound)
        }
        let scale = FilmLabSettings.effectScaleRange
        copy.halationScale = min(max(halationScale.isFinite ? halationScale : 1, scale.lowerBound), scale.upperBound)
        copy.grainScale = min(max(grainScale.isFinite ? grainScale : 1, scale.lowerBound), scale.upperBound)
        return copy
    }
}

enum LookDirectorError: Error, LocalizedError, Sendable, Equatable {
    case emptyPrompt
    case modelUnavailable

    var errorDescription: String? {
        switch self {
        case .emptyPrompt: "Describe the look you want first."
        case .modelUnavailable: "On-device Foundation Models are unavailable; using the offline director."
        }
    }
}

protocol LookDirector: Sendable {
    func direct(prompt: String, catalog: LookDirectorCatalog) async throws -> DirectedLook
}

/// Deterministic offline semantic/keyword director covering all 23 catalog stocks plus tone,
/// halation, grain and lens modifiers. Runs on Simulator, older SDKs, and whenever Apple
/// Intelligence is unavailable.
struct RuleBasedLookDirector: LookDirector {
    private struct StockRule {
        let id: String
        let keywords: [String]
    }

    private static let stockRules: [StockRule] = [
        StockRule(id: "archival_faded_print", keywords: ["faded", "archival", "aged", "vintage print", "washed"]),
        StockRule(id: "cinestill_400d", keywords: ["cinestill 400", "400d", "daylight neon", "halation daylight"]),
        StockRule(id: "cinestill_800t", keywords: ["neon", "night", "tungsten", "800t", "rainy neon", "city night"]),
        StockRule(id: "fuji_acros_100", keywords: ["acros", "fine b&w", "clean black and white", "monochrome fine"]),
        StockRule(id: "fuji_astia_soft", keywords: ["astia", "pastel", "soft pastel", "editorial pastel", "gentle portrait"]),
        StockRule(id: "fuji_classic_chrome", keywords: ["classic chrome", "documentary", "muted", "quiet street"]),
        StockRule(id: "fuji_classic_neg", keywords: ["classic neg", "classic negative", "nostalgic", "everyday"]),
        StockRule(id: "fuji_pro_400h", keywords: ["400h", "airy", "bright editorial", "soft portrait", "wedding"]),
        StockRule(id: "fuji_provia_100f", keywords: ["provia", "slide", "landscape", "crisp color"]),
        StockRule(id: "fuji_reala_ace", keywords: ["reala", "natural", "true color", "balanced"]),
        StockRule(id: "fuji_velvia_50", keywords: ["velvia", "vivid", "saturated", "landscape punch"]),
        StockRule(id: "ilford_hp5_400", keywords: ["hp5", "gritty", "street b&w", "black and white street", "reportage"]),
        StockRule(id: "kodak_ektar_100", keywords: ["ektar", "golden sunset", "sunset", "vivid warm", "golden hour"]),
        StockRule(id: "kodak_gold_200", keywords: ["gold", "golden", "warm memory", "summer", "nostalgia"]),
        StockRule(id: "kodak_portra_160", keywords: ["portra 160", "studio portrait", "clean portrait"]),
        StockRule(id: "kodak_portra_400", keywords: ["portra", "portrait", "editorial", "pastel portrait", "skin tones"]),
        StockRule(id: "kodak_portra_800", keywords: ["portra 800", "low light portrait", "evening portrait"]),
        StockRule(id: "kodak_trix_400", keywords: ["trix", "tri-x", "b&w", "black and white", "monochrome", "gritty street"]),
        StockRule(id: "kodak_ultramax_400", keywords: ["ultramax", "consumer", "snapshot", "punchy"]),
        StockRule(id: "kodak_vision3_50d_2383", keywords: ["50d", "daylight cinema", "film set", "2383 daylight"]),
        StockRule(id: "vision3_250d_2383", keywords: ["250d", "anamorphic cinema", "cinema daylight", "movie daylight"]),
        StockRule(id: "vision3_500t_2383", keywords: ["500t", "cinema", "anamorphic", "tungsten cinema", "motion picture"]),
        StockRule(id: "vision3_500t_3513", keywords: ["3513", "emerald shadows", "fuji print", "cinema green"]),
    ]

    func direct(prompt: String, catalog: LookDirectorCatalog) async throws -> DirectedLook {
        try directSync(prompt: prompt, catalog: catalog)
    }

    /// Pure synchronous mapping (also used by deterministic unit tests).
    nonisolated func directSync(prompt: String, catalog: LookDirectorCatalog) throws -> DirectedLook {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { throw LookDirectorError.emptyPrompt }

        let monoPrompt = text.contains("b&w")
            || text.contains("black and white")
            || text.contains("monochrome")
            || text.contains("tri-x")
            || text.contains("trix")
            || text.contains("hp5")
            || text.contains("acros")
        let monoIDs: Set<String> = ["kodak_trix_400", "ilford_hp5_400", "fuji_acros_100"]
        var bestID = catalog.defaultStockID
        var bestScore = 0
        for rule in Self.stockRules where catalog.stockIDs.contains(rule.id) {
            if monoPrompt, !monoIDs.contains(rule.id) { continue }
            var score = text.contains(rule.id.lowercased()) ? 10 : 0
            for keyword in rule.keywords where text.contains(keyword) {
                score += 2
            }
            if score > bestScore {
                bestScore = score
                bestID = rule.id
            }
        }
        if monoPrompt, bestScore == 0, catalog.stockIDs.contains("kodak_trix_400") {
            bestID = "kodak_trix_400"
        }
        if bestScore == 0, text.contains("portrait") {
            bestID = catalog.stockIDs.contains("kodak_portra_400") ? "kodak_portra_400" : bestID
        }
        if bestScore == 0, text.contains("cinema") || text.contains("anamorphic") {
            bestID = catalog.stockIDs.contains("vision3_500t_2383") ? "vision3_500t_2383" : bestID
        }

        var look = DirectedLook(filmStockId: bestID)
        look.rationale = "Matched \(bestID) from the prompt."

        if text.contains("high contrast") || text.contains("gritty") || text.contains("dramatic") || text.contains("noir") {
            look.printContrast = 1.3
        } else if text.contains("soft") || text.contains("pastel") || text.contains("dreamy") || text.contains("gentle") {
            look.printContrast = 0.9
        }
        if text.contains("bright") || text.contains("airy") || text.contains("pastel") || text.contains("editorial") || text.contains("high key") {
            look.negativeExposureEV = 0.4
        } else if text.contains("dark") || text.contains("moody") || text.contains("night") || text.contains("low key") || text.contains("underexposed") {
            look.negativeExposureEV = -0.4
        }
        if text.contains("green shadow") || text.contains("green shadows") || text.contains("teal") {
            look.printerLights = SIMD3<Double>(20, 27, 25)
        } else if text.contains("warm") || text.contains("golden") || text.contains("sunset") {
            look.printerLights = SIMD3<Double>(28, 25, 21)
        } else if text.contains("cool") || text.contains("blue") || text.contains("rainy") {
            look.printerLights = SIMD3<Double>(22, 25, 29)
        } else if text.contains("magenta") || text.contains("pink") {
            look.printerLights = SIMD3<Double>(27, 22, 26)
        }
        if text.contains("heavy halation") || text.contains("halation") || text.contains("neon") || text.contains("glow") {
            look.halationScale = 1.6
        } else if text.contains("clean") || text.contains("crisp") {
            look.halationScale = 0.7
        }
        if text.contains("grainy") || text.contains("gritty") || text.contains("film grain") {
            look.grainScale = 1.5
        } else if text.contains("fine grain") || text.contains("clean") || text.contains("crisp") {
            look.grainScale = 0.6
        }

        if text.contains("anamorphic") || text.contains("widescreen") || text.contains("cinema") {
            look.lensProfileId = catalog.lensIDs.contains("panavision_c_40_t2") ? "panavision_c_40_t2" : nil
            look.aperture = 2.0
        } else if text.contains("swirl") || text.contains("vintage") || text.contains("biotar") {
            look.lensProfileId = catalog.lensIDs.contains("helios_44_2_58_f2") ? "helios_44_2_58_f2" : nil
            look.aperture = 2.0
        } else if text.contains("petzval") || text.contains("vortex") || text.contains("soap bubble") {
            look.lensProfileId = catalog.lensIDs.contains("petzval_85_f17") ? "petzval_85_f17" : nil
            look.aperture = 1.7
        } else if text.contains("85") || text.contains("telephoto") || text.contains("headshot") {
            look.lensProfileId = catalog.lensIDs.contains("batis_85_f18") ? "batis_85_f18" : nil
            look.aperture = 1.8
        } else if text.contains("portrait") || text.contains("editorial") || text.contains("soft") {
            look.lensProfileId = catalog.lensIDs.contains("hc_80_f28") ? "hc_80_f28" : nil
            look.aperture = 2.8
        } else if text.contains("street") || text.contains("wide") || text.contains("rainy") {
            look.lensProfileId = catalog.lensIDs.contains("leica_q_28_f17") ? "leica_q_28_f17" : nil
            look.aperture = 1.7
        }
        if let lens = look.lensProfileId, !catalog.lensIDs.contains(lens) {
            look.lensProfileId = nil
            look.aperture = nil
        }
        return look.sanitized(against: catalog)
    }
}

#if canImport(FoundationModels)
import FoundationModels

@available(iOS 26.0, *)
@Generable
struct GeneratedDirectedLook {
    var stockId: String
    var lensId: String
    var aperture: Double
    var negativeExposureEV: Double
    var printerLightR: Double
    var printerLightG: Double
    var printerLightB: Double
    var printContrast: Double
    var halationScale: Double
    var grainScale: Double
    var grainEnabled: Bool
}

/// Apple Foundation Models on-device backend (iOS 26+). Structured output is post-validated and
/// clamped against the live catalog before it can reach `DarkroomState`.
@available(iOS 26.0, *)
struct AppleFoundationLookDirector: LookDirector {
    func direct(prompt: String, catalog: LookDirectorCatalog) async throws -> DirectedLook {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LookDirectorError.emptyPrompt }
        if case .available = SystemLanguageModel.default.availability {
            let session = LanguageModelSession()
            let instruction = """
            Translate the photographic look request into CineGlass parameters.
            Use only stockId from: \(catalog.stockIDs.joined(separator: ", ")).
            Use only lensId from: \(catalog.lensIDs.joined(separator: ", ")) or an empty string.
            Keep negativeExposureEV in -3...3, printer lights in 0...50, printContrast in 0.5...1.5, halationScale and grainScale in 0...2.
            Request: \(trimmed)
            """
            let response = try await session.respond(to: instruction, generating: GeneratedDirectedLook.self)
            let generated = response.content
            let look = DirectedLook(
                filmStockId: generated.stockId,
                lensProfileId: generated.lensId.isEmpty ? nil : generated.lensId,
                aperture: generated.lensId.isEmpty ? nil : generated.aperture,
                negativeExposureEV: generated.negativeExposureEV,
                printerLights: SIMD3<Double>(generated.printerLightR, generated.printerLightG, generated.printerLightB),
                printContrast: generated.printContrast,
                halationScale: generated.halationScale,
                grainScale: generated.grainScale,
                grainEnabled: generated.grainEnabled,
                rationale: "Directed by Apple Foundation Models."
            )
            return look.sanitized(against: catalog)
        }
        throw LookDirectorError.modelUnavailable
    }
}
#endif

/// Facade choosing Apple Foundation Models when available and always falling back to the
/// deterministic offline rule-based director.
struct LookDirectorEngine: Sendable {
    static func director() -> any LookDirector {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            return AppleFoundationLookDirector()
        }
        #endif
        return RuleBasedLookDirector()
    }

    static func direct(
        prompt: String,
        catalog: LookDirectorCatalog = .load()
    ) async -> DirectedLook? {
        do {
            return try await director().direct(prompt: prompt, catalog: catalog)
        } catch {
            return try? await RuleBasedLookDirector().direct(prompt: prompt, catalog: catalog)
        }
    }
}
