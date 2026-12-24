import Foundation

/// A Stage 4 Film V2 physical motion-picture film stock profile (PLAN.md §6.2).
///
/// Mirrors the exact JSON schema of the four Stage 3 files in `Resources/FilmStocks/`
/// (`schemaVersion: "2.0"`) and the single-source-of-truth parameters consumed by
/// `Tests/PythonReference/ref_film_v2.py`. Immutable and `Sendable` so profiles cross
/// actor boundaries (`MainActor` ↔ `FilmPipeline`) without copying.
struct FilmStockProfile: Sendable, Codable, Identifiable, Hashable {
    // MARK: Sensor & optical stages

    /// Step 4b / 5 sensor clip level, neutralization strength, and rational shoulder headroom.
    struct Sensor: Sendable, Codable, Hashable {
        let clipLevel: Double
        let neutralizeStrength: Double
        let clipExtensionHeadroom: Double
    }

    /// Step 6 scene-linear red/orange halation parameters.
    struct Halation: Sendable, Codable, Hashable {
        let threshold: Double
        let strength: Double
        let radiusFraction: Double
        let tintRGB: [Double]
    }

    // MARK: Negative stage

    /// Step 7 per-layer logistic H&D characteristic curves (midtone gamma 0.60).
    struct NegativeCurve: Sendable, Codable, Hashable {
        let formula: String
        let gammaRGB: [Double]
        let dMinRGB: [Double]
        let dMaxRGB: [Double]
        let layerSpeedLogE: [Double]
    }

    /// Step 8 DIR couplers: edge adjacency + density-dependent interlayer coupling.
    struct DirCoupler: Sendable, Codable, Hashable {
        let edgeStrength: Double
        let edgeSigmaPx: Double
        let interlayerMatrix3x3: [[Double]]
        let densityModulation: Double
    }

    /// Step 9 physical film grain in negative density space (`sigma ~ sqrt(D)`).
    struct Grain: Sendable, Codable, Hashable {
        let sigmaRGB: [Double]
        let clumpSigmaPx: Double
        let dMin: Double
    }

    /// Step 10 optional negative-stage fade (base+fog lift and shoulder softening).
    struct NegativeFade: Sendable, Codable, Hashable {
        let enabled: Bool
        let baseFogLiftRGB: [Double]
        let shoulderSoften: Double
        let shoulderKnee: Double
    }

    // MARK: Print stage

    /// Step 11 calibrated Kodak 2383 / Fuji 3513 positive-working print curve.
    struct PrintStock: Sendable, Codable, Hashable {
        let family: String
        let name: String
        let gammaRGB: [Double]
        let dMinRGB: [Double]
        let dMaxRGB: [Double]
        let midDensityRGB: [Double]
        let printerLightStepLogE: Double
        let defaultPrinterLightsRGB: [Double]

        /// Short print-curve label used by the viewfinder badge and Capture Inspector (`2383` / `3513`).
        var curveLabel: String {
            switch family.lowercased() {
            case "kodak2383": "2383"
            case "fuji3513": "3513"
            default: family
            }
        }
    }

    /// Step 12 optional differential cyan-first print dye fade.
    struct PrintFade: Sendable, Codable, Hashable {
        let enabled: Bool
        let dyeAttenuationCMY: [Double]
        let densityLiftRGB: [Double]
    }

    // MARK: Viewing, perceptual model & export

    /// Step 13 surround gamma, projection flare, and black-point tightening.
    struct Viewing: Sendable, Codable, Hashable {
        let surroundGamma: Double
        let flareStrength: Double
        let flareBlurFraction: Double
        let blackTighten: Double
    }

    /// Step 14 Hunt effect in Oklab (dark-luminance chroma attenuation).
    struct Perceptual: Sendable, Codable, Hashable {
        let huntDarkDesatStrength: Double
        let huntLumaKnee: Double
    }

    /// Step 15 dye-to-display matrix, highlight desaturation, and saturation trim.
    struct Export: Sendable, Codable, Hashable {
        let dyeMatrix3x3: [[Double]]
        let highlightDesatStart: Double
        let highlightDesatStrength: Double
        let saturation: Double
    }

    /// Step 2 / 3 light-analysis zone table and lab-timing tuning.
    struct Timing: Sendable, Codable, Hashable {
        let zoneBoundariesStops: [Double]
        let zoneCentersStops: [Double]
        let keyTargetStops: Double
        let keyWeight: Double
        let specularBoostStops: Double
        let highKeyPullStops: Double
        let printerLightTrimGain: Double
        let printContrast: Double
        let printSaturation: Double
    }

    // MARK: Top-level fields (match Resources/FilmStocks/*.json 1:1)

    let schemaVersion: String
    let id: String
    let displayName: String
    let shortBadge: String
    let description: String
    let balanceKelvin: Double
    let cat16DegreeFactor: Double
    let sensor: Sensor
    let halation: Halation
    let negativeCurve: NegativeCurve
    let dirCoupler: DirCoupler
    let grain: Grain
    let negativeFade: NegativeFade
    let printStock: PrintStock
    let printFade: PrintFade
    let viewing: Viewing
    let perceptual: Perceptual
    let export: Export
    let timing: Timing

    /// Stable Stage 2 viewfinder identifier (`FilmStockOption.rawValue`).
    var option: FilmStockOption? {
        FilmStockOption(rawValue: id)
    }

    /// Print-curve label (`2383` / `3513`) from the embedded print stock.
    var printCurveLabel: String {
        printStock.curveLabel
    }
}

/// Loads the four Stage 3 film stock profiles from the app bundle in deterministic roster order.
enum FilmStockLoader {
    /// Canonical file names in `Resources/FilmStocks/`, ordered to match `FilmStockOption.allCases`.
    static let profileFileNames: [String] = [
        "vision3_500t_2383",
        "vision3_250d_2383",
        "vision3_500t_3513",
        "archival_faded_print"
    ]

    /// Loads, decodes, and deterministically orders every bundled film stock profile.
    ///
    /// `project.yml` copies `Resources/FilmStocks/*.json` into the app bundle root, so the
    /// loader looks there first and falls back to a `FilmStocks/` folder reference.
    static func loadAll(from bundle: Bundle = .main) -> [FilmStockProfile] {
        let decoder = JSONDecoder()
        let profiles: [FilmStockProfile] = profileFileNames.compactMap { fileName in
            guard let url = bundle.url(forResource: fileName, withExtension: "json", subdirectory: "FilmStocks")
                ?? bundle.url(forResource: fileName, withExtension: "json") else {
                return nil
            }
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? decoder.decode(FilmStockProfile.self, from: data)
        }
        return sorted(profiles)
    }

    /// Deterministic order: `FilmStockOption` roster order first, then `id` for unknown profiles.
    static func sorted(_ profiles: [FilmStockProfile]) -> [FilmStockProfile] {
        profiles.sorted { lhs, rhs in
            let lhsIndex = lhs.option?.rosterIndex ?? Int.max
            let rhsIndex = rhs.option?.rosterIndex ?? Int.max
            if lhsIndex != rhsIndex {
                return lhsIndex < rhsIndex
            }
            return lhs.id < rhs.id
        }
    }

    /// Finds the bundled profile bound to a Stage 2 `FilmStockOption`.
    static func profile(
        for option: FilmStockOption,
        in profiles: [FilmStockProfile]? = nil
    ) -> FilmStockProfile? {
        let roster = profiles ?? loadAll()
        return roster.first(where: { $0.id == option.rawValue })
    }

    /// Maps a loaded profile back to its Stage 2 `FilmStockOption` identifier (nil if unknown).
    static func option(for profile: FilmStockProfile) -> FilmStockOption? {
        profile.option
    }
}
