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

    // MARK: Stage 9B optional discovery / photochemical metadata
    //
    // Every new property is optional and defaults to `nil`, so the four original Stage 3 JSONs
    // decode and re-encode byte-for-byte unchanged (zero backwards-compatibility risk).

    /// Compact stock code (`"500T"`, `"Portra 400"`, `"Velvia 50"`, …) used by the smart search engine.
    var shortCode: String? = nil
    /// Manufacturer / brand (`"Kodak"`, `"Fujifilm"`, `"CineStill"`, `"Ilford"`).
    var brand: String? = nil
    /// Photochemical process (`colorNegative` / `e6Slide` / `blackAndWhite`). Absent on the 4
    /// legacy stocks, which resolve to `.colorNegative`.
    var processType: FilmProcessType? = nil
    /// Discovery category (cinema / negative / slide / B&W / archival).
    var category: FilmStockCategory? = nil
    /// Nominal ISO speed rating.
    var isoRating: Double? = nil
    /// Colour balance illuminant in Kelvin (3200 tungsten / 5500 daylight / 3400 CineStill).
    var colorBalanceKelvin: Double? = nil
    /// Short editorial tagline shown in search results.
    var tagline: String? = nil
    /// Semantic tags consumed by smart search (`"tungsten"`, `"portrait"`, `"halation"`, …).
    var tags: [String]? = nil
    /// Canister / UI accent palette as hex strings (`[body, label, accent]`).
    var canisterPalette: [String]? = nil
    /// C-41 integral orange coupler mask (`nil` on E-6 / B&W stocks -> zero mask).
    var orangeMask: OrangeMask? = nil
    /// `true` for silver gelatin B&W stocks (monochrome response, paper tone).
    var monochrome: Bool? = nil
    /// Exposure-formed structural MTF grain sigma (pre-grain optical diffusion, scaled by ISO).
    var structuralMTFSigma: Double? = nil

    // MARK: Resolved Stage 9B metadata

    /// Resolved process family (legacy stocks default to colour negative).
    var resolvedProcessType: FilmProcessType {
        if let processType { return processType }
        if monochrome == true { return .blackAndWhite }
        return .colorNegative
    }

    /// Resolved manufacturer.
    var resolvedBrand: String {
        if let brand, !brand.isEmpty { return brand }
        let name = displayName.lowercased()
        let identifier = id.lowercased()
        if name.contains("kodak") || name.contains("vision3") || identifier.contains("archival") { return "Kodak" }
        if name.contains("fuji") { return "Fujifilm" }
        if name.contains("cinestill") { return "CineStill" }
        if name.contains("ilford") { return "Ilford" }
        return "CineGlass"
    }

    /// Resolved catalog category.
    var resolvedCategory: FilmStockCategory {
        if let category { return category }
        switch resolvedProcessType {
        case .e6Slide: return .slide
        case .blackAndWhite: return .blackAndWhite
        case .colorNegative:
            return negativeFade.enabled || printFade.enabled ? .archival : .cinemaNegative
        }
    }

    /// Resolved catalog short code.
    var resolvedShortCode: String {
        if let shortCode, !shortCode.isEmpty { return shortCode }
        let badge = shortBadge.trimmingCharacters(in: .whitespacesAndNewlines)
        return badge.isEmpty ? displayName : badge
    }

    /// Resolved nominal ISO.
    var resolvedISO: Double {
        if let isoRating, isoRating.isFinite, isoRating > 0 { return isoRating }
        return 100
    }

    /// Resolved colour-balance Kelvin (falls back to the V2 `balanceKelvin`).
    var resolvedColorBalanceKelvin: Double {
        if let colorBalanceKelvin, colorBalanceKelvin.isFinite, colorBalanceKelvin > 0 {
            return colorBalanceKelvin
        }
        return balanceKelvin
    }

    /// Resolved structural MTF sigma (defaults to a fine-grain 0.6 mm-equivalent value).
    var resolvedStructuralMTFSigma: Double {
        if let structuralMTFSigma, structuralMTFSigma.isFinite, structuralMTFSigma >= 0 {
            return min(structuralMTFSigma, 4.0)
        }
        return resolvedISO >= 800 ? 1.1 : (resolvedISO >= 400 ? 0.8 : 0.55)
    }

    /// Resolved semantic tags (derived from metadata for legacy stocks).
    var resolvedTags: [String] {
        if let tags, !tags.isEmpty { return tags }
        var derived = [resolvedBrand, resolvedProcessType.displayName]
        if resolvedCategory == .cinemaNegative { derived.append("cinema") }
        derived.append(resolvedColorBalanceKelvin <= 3800 ? "tungsten" : "daylight")
        return derived
    }

    /// `true` for monochrome stocks.
    var isMonochrome: Bool {
        monochrome == true || resolvedProcessType == .blackAndWhite
    }

    /// Physical orange mask for this stock (`nil` -> zero mask: E-6 and B&W).
    var resolvedOrangeMask: OrangeMask? {
        if isMonochrome || resolvedProcessType == .e6Slide { return nil }
        if let orangeMask { return orangeMask }
        return resolvedBrand.lowercased().contains("fuji") ? .c41Fuji : .c41Kodak
    }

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

    /// Stage 9B: 19 additional calibrated stock JSONs (6 Kodak colour negatives, 3 cinema /
    /// CineStill, 7 Fujifilm colour & slide, 3 black & white). Together with `profileFileNames`
    /// they form the 23-stock catalog. `loadAll` keeps returning the original 4 for parity.
    static let additionalProfileFileNames: [String] = [
        "kodak_portra_160",
        "kodak_portra_400",
        "kodak_portra_800",
        "kodak_gold_200",
        "kodak_ultramax_400",
        "kodak_ektar_100",
        "kodak_vision3_50d_2383",
        "cinestill_400d",
        "cinestill_800t",
        "fuji_classic_chrome",
        "fuji_classic_neg",
        "fuji_provia_100f",
        "fuji_velvia_50",
        "fuji_astia_soft",
        "fuji_pro_400h",
        "fuji_reala_ace",
        "kodak_trix_400",
        "fuji_acros_100",
        "ilford_hp5_400"
    ]

    /// Complete 23-stock catalog file roster.
    static let catalogFileNames: [String] = profileFileNames + additionalProfileFileNames

    /// Loads, decodes, and deterministically orders the 4 original bundled film stock profiles.
    ///
    /// `project.yml` copies `Resources/**` JSONs into the app bundle root, so the loader checks
    /// the `FilmStocks` folder reference first and then the flat bundle root. Stage 9B additions
    /// live under `Resources/FilmStocks/catalog/` (see `loadCatalog`).
    static func loadAll(from bundle: Bundle = .main) -> [FilmStockProfile] {
        sorted(decodeProfiles(named: profileFileNames, subdirectories: ["FilmStocks", nil], from: bundle))
    }

    /// Loads all 23 calibrated film stocks (4 legacy + 19 Stage 9B additions).
    static func loadCatalog(from bundle: Bundle = .main) -> [FilmStockProfile] {
        let legacy = decodeProfiles(named: profileFileNames, subdirectories: ["FilmStocks", nil], from: bundle)
        let additions = decodeProfiles(
            named: additionalProfileFileNames,
            subdirectories: ["FilmStocks/catalog", "catalog", "FilmStocks", nil],
            from: bundle
        )
        return sorted(legacy + additions)
    }

    /// Loads the 19 Stage 9B additions only.
    static func loadAdditionalProfiles(from bundle: Bundle = .main) -> [FilmStockProfile] {
        decodeProfiles(
            named: additionalProfileFileNames,
            subdirectories: ["FilmStocks/catalog", "catalog", "FilmStocks", nil],
            from: bundle
        )
    }

    /// Resolves a bundled stock JSON URL for either the legacy roster or the 19-stock catalog.
    static func profileURL(named fileName: String, from bundle: Bundle = .main) -> URL? {
        let isLegacy = profileFileNames.contains(fileName)
        let subdirectories: [String?] = isLegacy
            ? ["FilmStocks", nil]
            : ["FilmStocks/catalog", "catalog", "FilmStocks", nil]
        for subdirectory in subdirectories {
            if let url = bundle.url(forResource: fileName, withExtension: "json", subdirectory: subdirectory) {
                return url
            }
        }
        return nil
    }

    private static func decodeProfiles(
        named fileNames: [String],
        subdirectories: [String?],
        from bundle: Bundle
    ) -> [FilmStockProfile] {
        let decoder = JSONDecoder()
        return fileNames.compactMap { fileName in
            var url: URL?
            for subdirectory in subdirectories {
                url = bundle.url(forResource: fileName, withExtension: "json", subdirectory: subdirectory)
                if url != nil { break }
            }
            guard let url, let data = try? Data(contentsOf: url) else { return nil }
            return try? decoder.decode(FilmStockProfile.self, from: data)
        }
    }

    /// Finds a stock by its identifier in any roster (catalog by default).
    static func profile(id: String, in profiles: [FilmStockProfile]) -> FilmStockProfile? {
        profiles.first(where: { $0.id == id })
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
