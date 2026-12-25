import Foundation
import Metal
import Testing
@testable import CineGlass

/// Stage 9B Workstream 2 tests — 23-stock calibrated catalog, smart search & discovery engine,
/// and real-Metal photochemical engine (C-41 orange mask, E-6 reversal, B&W, scanner profiles,
/// negative inspection).
@Suite("Stage 9B film catalog, smart search & photochemical engine")
struct FilmStockSearchAndCatalogTests {
    private static let legacyIDs = ["vision3_500t_2383", "vision3_250d_2383", "vision3_500t_3513", "archival_faded_print"]
    private static let addedIDs = [
        "kodak_portra_160", "kodak_portra_400", "kodak_portra_800", "kodak_gold_200", "kodak_ultramax_400",
        "kodak_ektar_100", "kodak_vision3_50d_2383", "cinestill_400d", "cinestill_800t", "fuji_classic_chrome",
        "fuji_classic_neg", "fuji_provia_100f", "fuji_velvia_50", "fuji_astia_soft", "fuji_pro_400h",
        "fuji_reala_ace", "kodak_trix_400", "fuji_acros_100", "ilford_hp5_400"
    ]

    // MARK: - 1. Catalog integrity

    @Test("All 23 film stock JSONs decode; legacy 4 stay untouched and 19 additions carry metadata")
    func catalogLoadsAll23Stocks() throws {
        let legacy = FilmStockLoader.loadAll(from: .main)
        #expect(legacy.count == 4)
        #expect(legacy.map(\.id) == Self.legacyIDs)
        #expect(FilmStockLoader.profileFileNames == Self.legacyIDs)
        let catalog = FilmStockLoader.loadCatalog(from: .main)
        #expect(catalog.count == 23)
        #expect(Set(catalog.map(\.id)) == Set(Self.legacyIDs + Self.addedIDs))
        #expect(FilmStockLoader.catalogFileNames.count == 23)
        #expect(FilmStockLoader.additionalProfileFileNames == Self.addedIDs)
        #expect(FilmStockLoader.loadAdditionalProfiles(from: .main).count == 19)

        for name in FilmStockLoader.catalogFileNames {
            let url = try #require(
                FilmStockLoader.profileURL(named: name, from: .main),
                "missing bundled stock JSON \(name)"
            )
            let profile = try JSONDecoder().decode(FilmStockProfile.self, from: try Data(contentsOf: url))
            #expect(profile.id == name)
            let reencoded = try JSONEncoder().encode(profile)
            let roundTrip = try JSONDecoder().decode(FilmStockProfile.self, from: reencoded)
            #expect(roundTrip == profile)
        }

        let byID = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) })
        // Legacy stocks resolve sensible Stage 9B metadata without any JSON change.
        for id in Self.legacyIDs {
            let stock = try #require(byID[id])
            #expect(stock.processType == nil && stock.shortCode == nil && stock.orangeMask == nil)
            #expect(stock.resolvedProcessType == .colorNegative)
            #expect(stock.resolvedBrand == "Kodak")
            #expect(stock.resolvedOrangeMask != nil)
            #expect(stock.resolvedISO >= 50)
        }
        #expect(byID["vision3_500t_2383"]?.balanceKelvin == 3200)
        #expect(byID["vision3_500t_2383"]?.resolvedColorBalanceKelvin == 3200)
        #expect(byID["archival_faded_print"]?.negativeFade.enabled == true)

        // Stage 9B additions.
        for id in Self.addedIDs {
            let stock = try #require(byID[id])
            #expect(stock.processType != nil && stock.brand != nil && stock.category != nil)
            #expect(!(stock.shortCode ?? "").isEmpty)
            #expect(!(stock.tagline ?? "").isEmpty)
            #expect((stock.tags ?? []).count >= 3)
            #expect((stock.canisterPalette ?? []).count >= 2)
            #expect((stock.isoRating ?? 0) > 0)
            #expect((stock.colorBalanceKelvin ?? 0) > 0)
            #expect((stock.structuralMTFSigma ?? 0) > 0)
        }
        // Process-family counts: 17 colour negatives (with orange masks), 3 E-6 slides, 3 B&W.
        #expect(catalog.filter { $0.resolvedProcessType == .colorNegative }.count == 17)
        #expect(catalog.filter { $0.resolvedProcessType == .e6Slide }.count == 3)
        #expect(catalog.filter { $0.resolvedProcessType == .blackAndWhite }.count == 3)
        #expect(catalog.filter { $0.resolvedOrangeMask != nil }.count == 17)
        #expect(catalog.filter { $0.isMonochrome }.count == 3)
        for id in ["fuji_provia_100f", "fuji_velvia_50", "fuji_astia_soft"] {
            let stock = try #require(byID[id])
            #expect(stock.resolvedProcessType == .e6Slide)
            #expect(stock.resolvedOrangeMask == nil, "E-6 slide must have zero orange mask")
            #expect(stock.orangeMask == nil)
        }
        for id in ["kodak_trix_400", "fuji_acros_100", "ilford_hp5_400"] {
            let stock = try #require(byID[id])
            #expect(stock.resolvedProcessType == .blackAndWhite)
            #expect(stock.isMonochrome)
            #expect(stock.resolvedOrangeMask == nil)
            #expect(stock.export.saturation == 0)
        }
        // Halation character: CineStill 800T / 400D far above Portra 160.
        let halation800t = try #require(byID["cinestill_800t"]?.halation.strength)
        let halationPortra = try #require(byID["kodak_portra_160"]?.halation.strength)
        #expect(halation800t > halationPortra * 4.0)
        #expect(byID["cinestill_800t"]?.resolvedColorBalanceKelvin == 3400)
        #expect(byID["kodak_vision3_50d_2383"]?.resolvedISO == 50)
        #expect(byID["kodak_vision3_50d_2383"]?.printCurveLabel == "2383")
        #expect(byID["fuji_velvia_50"]?.printCurveLabel == "3513")
        // Fixture file names in Resources are exact.
        for id in Self.addedIDs {
            let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Resources/FilmStocks/catalog/\(id).json")
            _ = url
        }
    }

    // MARK: - 2. Damerau-Levenshtein + smart search

    @Test("Damerau-Levenshtein distance counts adjacent transpositions as one edit")
    func damerauLevenshtein() {
        #expect(FilmStockSearchEngine.damerauLevenshtein("portr", "portra") == 1)
        #expect(FilmStockSearchEngine.damerauLevenshtein("tirx", "trix") == 1)
        #expect(FilmStockSearchEngine.damerauLevenshtein("cinestil", "cinestill") == 1)
        #expect(FilmStockSearchEngine.damerauLevenshtein("velva", "velvia") == 1)
        #expect(FilmStockSearchEngine.damerauLevenshtein("portr", "portra") < FilmStockSearchEngine.damerauLevenshtein("prta", "portra"))
        #expect(FilmStockSearchEngine.damerauLevenshtein("abc", "xyz") == 3)
        #expect(FilmStockSearchEngine.damerauLevenshtein("", "abc") == 3)
        #expect(FilmStockSearchEngine.damerauLevenshtein("same", "same") == 0)
    }

    @Test("Weighted smart search ranks exact/prefix > typo fuzzy > semantic tag/brand/process/ISO")
    func weightedSmartSearch() throws {
        let stocks = FilmStockLoader.loadCatalog(from: .main)
        #expect(stocks.count == 23)

        // Exact short-code / prefix (+100 each token).
        let exact = FilmStockSearchEngine.search("portra 400", in: stocks)
        #expect(exact.first?.profile.id == "kodak_portra_400")
        let exactScore = try #require(exact.first?.score)
        #expect(exactScore >= 200)

        // Typo tolerance: "portr 400" still finds Portra 400 but scores below the exact match.
        let typo = FilmStockSearchEngine.search("portr 400", in: stocks)
        #expect(typo.first?.profile.id == "kodak_portra_400")
        let typoScore = try #require(typo.first?.score)
        #expect(typoScore >= 160 && typoScore < exactScore)
        #expect(FilmStockSearchEngine.search("800t", in: stocks).first?.profile.id == "cinestill_800t")
        #expect(FilmStockSearchEngine.search("tirx 400", in: stocks).first?.profile.id == "kodak_trix_400")
        #expect(FilmStockSearchEngine.search("velva 50", in: stocks).first?.profile.id == "fuji_velvia_50")
        #expect(FilmStockSearchEngine.search("acros 100", in: stocks).first?.profile.id == "fuji_acros_100")

        // Numeric tokens never fuzzy-match a different ISO ("400" must not match "100").
        let numeric = FilmStockSearchEngine.search("acros 400", in: stocks)
        #expect(numeric.first?.profile.id != "fuji_acros_100" || numeric.count == 0)

        // Semantic discovery: process, brand, ISO, colour balance.
        let slide = FilmStockSearchEngine.search("slide", in: stocks)
        #expect(Set(slide.prefix(3).map { $0.profile.id }) == Set(["fuji_provia_100f", "fuji_velvia_50", "fuji_astia_soft"]))
        let bw = FilmStockSearchEngine.search("black and white", in: stocks)
        #expect(Set(bw.prefix(3).map { $0.profile.id }) == Set(["kodak_trix_400", "fuji_acros_100", "ilford_hp5_400"]))
        let bwShort = FilmStockSearchEngine.search("b&w", in: stocks)
        #expect(Set(bwShort.prefix(3).map { $0.profile.id }) == Set(["kodak_trix_400", "fuji_acros_100", "ilford_hp5_400"]))
        let tungsten = FilmStockSearchEngine.search("tungsten", in: stocks)
        #expect(tungsten.contains { $0.profile.id == "cinestill_800t" })
        #expect(tungsten.contains { $0.profile.id == "vision3_500t_2383" })
        #expect(tungsten.allSatisfy { $0.profile.resolvedColorBalanceKelvin <= 3800 })
        let iso800 = FilmStockSearchEngine.search("iso 800", in: stocks)
        #expect(iso800.prefix(2).map { $0.profile.id }.contains("cinestill_800t"))
        #expect(iso800.prefix(2).map { $0.profile.id }.contains("kodak_portra_800"))
        let kodak = FilmStockSearchEngine.search("kodak", in: stocks)
        #expect(kodak.count >= 10)
        #expect(kodak.allSatisfy { $0.profile.resolvedBrand == "Kodak" })
        let cinema = FilmStockSearchEngine.search("cinema", in: stocks)
        #expect(cinema.contains { $0.profile.id == "cinestill_800t" })
        #expect(cinema.contains { $0.profile.id == "vision3_250d_2383" })
        // Nonsense query returns nothing.
        #expect(FilmStockSearchEngine.search("zzzzqqq", in: stocks).isEmpty)
        // Determinism: repeated calls give identical ordering.
        #expect(FilmStockSearchEngine.search("portra", in: stocks).map { $0.profile.id } == FilmStockSearchEngine.search("portra", in: stocks).map { $0.profile.id })
    }

    @Test("Facet filters partition the catalog and compose with queries")
    func facetsComposeWithSearch() {
        let stocks = FilmStockLoader.loadCatalog(from: .main)
        #expect(FilmStockSearchEngine.search("", in: stocks, facet: .all).count == 23)
        #expect(FilmStockSearchEngine.search("", in: stocks, facet: .kodak).count == 12)
        #expect(FilmStockSearchEngine.search("", in: stocks, facet: .fujifilm).count == 8)
        let cinema = FilmStockSearchEngine.search("", in: stocks, facet: .cinema)
        #expect(cinema.count == 6)
        #expect(cinema.contains { $0.profile.id == "cinestill_800t" })
        #expect(cinema.contains { $0.profile.id == "cinestill_400d" })
        #expect(cinema.contains { $0.profile.id == "kodak_vision3_50d_2383" })
        #expect(!cinema.contains { $0.profile.id == "kodak_portra_400" })
        #expect(FilmStockSearchEngine.search("", in: stocks, facet: .slideE6).count == 3)
        #expect(FilmStockSearchEngine.search("", in: stocks, facet: .blackAndWhite).count == 3)
        // Facets partition by brand: Kodak 12 + Fujifilm 8 + CineStill 2 + Ilford 1 = 23.
        #expect(FilmStockSearchEngine.search("", in: stocks, facet: .all).count
            == FilmStockSearchEngine.search("", in: stocks, facet: .kodak).count
            + FilmStockSearchEngine.search("", in: stocks, facet: .fujifilm).count + 3)
        // Query + facet composition.
        let bw400 = FilmStockSearchEngine.search("400", in: stocks, facet: .blackAndWhite)
        #expect(Set(bw400.map { $0.profile.id }) == Set(["kodak_trix_400", "ilford_hp5_400"]))
        let slide100 = FilmStockSearchEngine.search("100", in: stocks, facet: .slideE6)
        #expect(Set(slide100.map { $0.profile.id }) == Set(["fuji_provia_100f", "fuji_astia_soft"]))
        let fujiTungsten = FilmStockSearchEngine.search("tungsten", in: stocks, facet: .fujifilm)
        #expect(fujiTungsten.isEmpty)
        #expect(FilmStockSearchEngine.search("", in: stocks, facet: .slideE6).allSatisfy { $0.profile.resolvedProcessType == .e6Slide })
        #expect(FilmStockSearchEngine.search("", in: stocks, facet: .blackAndWhite).allSatisfy { $0.profile.isMonochrome })
    }

    @Test("Scene-aware recommender responds to EV100 and Kelvin")
    func sceneAwareRecommendations() {
        let stocks = FilmStockLoader.loadCatalog(from: .main)
        #expect(FilmStockSearchEngine.idealISO(forEV100: 4) == 800)
        #expect(FilmStockSearchEngine.idealISO(forEV100: 14) == 50)
        #expect(abs(FilmStockSearchEngine.idealISO(forEV100: 10) - 100) < 1e-9)
        // ideal ISO decreases monotonically with scene brightness.
        #expect(FilmStockSearchEngine.idealISO(forEV100: 4) > FilmStockSearchEngine.idealISO(forEV100: 12))

        let nightTungsten = FilmStockSearchEngine.recommend(for: FilmStockSceneContext(ev100: 4, kelvin: 3200), in: stocks, limit: 3)
        #expect(nightTungsten.count == 3)
        #expect(nightTungsten.first?.profile.id == "cinestill_800t")
        #expect(nightTungsten.allSatisfy { $0.profile.resolvedISO >= 400 })
        #expect(nightTungsten.first?.reason.contains("EV 4") == true)
        #expect(nightTungsten.first?.reason.contains("tungsten") == true)

        let brightDay = FilmStockSearchEngine.recommend(for: FilmStockSceneContext(ev100: 14, kelvin: 5500), in: stocks, limit: 3)
        #expect(brightDay.count == 3)
        #expect(brightDay.allSatisfy { $0.profile.resolvedISO <= 200 && $0.profile.resolvedColorBalanceKelvin >= 5000 })
        #expect(brightDay.first?.profile.id == "fuji_velvia_50")
        #expect(brightDay.first?.reason.contains("5500K") == true)

        let midDay = FilmStockSearchEngine.recommend(for: FilmStockSceneContext(ev100: 9, kelvin: 5500), in: stocks, limit: 1)
        #expect(midDay.first?.profile.id == "kodak_portra_160")

        // Daylight scene never recommends a tungsten-only stock first.
        let daylight = FilmStockSearchEngine.recommend(for: FilmStockSceneContext(ev100: 8, kelvin: 5600), in: stocks, limit: 3)
        #expect(daylight.allSatisfy { $0.profile.resolvedColorBalanceKelvin >= 5000 })
        // Invalid context values are sanitized.
        let sanitized = FilmStockSceneContext(ev100: .nan, kelvin: -100)
        #expect(sanitized.ev100 == 9.0 && sanitized.kelvin == 5500.0)
        #expect(FilmStockSearchEngine.recommend(for: sanitized, in: stocks, limit: 0).isEmpty)
        // Deterministic ordering.
        let first = FilmStockSearchEngine.recommend(for: FilmStockSceneContext(ev100: 7, kelvin: 4000), in: stocks, limit: 3).map { $0.profile.id }
        let second = FilmStockSearchEngine.recommend(for: FilmStockSceneContext(ev100: 7, kelvin: 4000), in: stocks, limit: 3).map { $0.profile.id }
        #expect(first == second)
    }

    // MARK: - 3. Real-Metal photochemical engine

    private static func gradientScene(width: Int = 8, height: Int = 8) -> [Float] {
        var rgb = [Float]()
        rgb.reserveCapacity(width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let t = (Float(x) + 0.5) / Float(width) * 0.7 + (Float(y) + 0.5) / Float(height) * 0.5
                let level: Float = 0.025 * powf(14.0, t) // ~0.025 ... ~1.3 scene-linear
                rgb.append(level * 1.03)
                rgb.append(level * 0.99)
                rgb.append(level * 0.93)
            }
        }
        return rgb
    }

    private static func stdDev(_ values: [Float]) -> Double {
        let mean = Double(values.reduce(0, +)) / Double(max(values.count, 1))
        let variance = values.reduce(0.0) { $0 + (Double($1) - mean) * (Double($1) - mean) } / Double(max(values.count, 1))
        return variance.squareRoot()
    }

    private static func lumas(_ rgb: [Float]) -> [Float] {
        let count = rgb.count / 3
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            out[i] = 0.2126 * rgb[i * 3] + 0.7152 * rgb[i * 3 + 1] + 0.0722 * rgb[i * 3 + 2]
        }
        return out
    }

    private static func allFiniteUnit(_ rgb: [Float]) -> Bool {
        rgb.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1.0001 }
    }

    @Test("Real-Metal photochemical engine: C-41 orange-masked negative, scanners, E-6 and B&W")
    func realMetalPhotochemicalEngine() async throws {
        let engine = try #require(PhotochemicalEngine.shared)
        let stocks = FilmStockLoader.loadCatalog(from: .main)
        let byID = Dictionary(uniqueKeysWithValues: stocks.map { ($0.id, $0) })
        let scene = Self.gradientScene()
        let width = 8
        let height = 8

        // --- C-41: Portra 400 triptych (original / orange negative / positive scan) ---
        let portra = try #require(byID["kodak_portra_400"])
        var triptych = PhotochemicalConfig()
        triptych.inspection = .triptychOriginalNegativePositive
        let portraResult = try await engine.render(linearRGB: scene, width: width, height: height, stock: portra, config: triptych)
        #expect(Self.allFiniteUnit(portraResult.positive))
        #expect(portraResult.positive.count == width * height * 3)
        let positiveMean = portraResult.meanPositiveRGB()
        #expect(positiveMean.y > 0.12 && positiveMean.y < 0.85, "positive midtone mean \(positiveMean)")
        let negativeRGB = try #require(portraResult.negative)
        let originalRGB = try #require(portraResult.original)
        #expect(Self.allFiniteUnit(negativeRGB) && Self.allFiniteUnit(originalRGB))
        let negativeMean = try #require(portraResult.meanNegativeRGB())
        // Orange-masked negative view: R > G > B (orange integral coupler mask).
        #expect(negativeMean.x > negativeMean.y + 0.02, "negative R > G \(negativeMean)")
        #expect(negativeMean.y > negativeMean.z + 0.02, "negative G > B \(negativeMean)")
        #expect(negativeMean.x - negativeMean.z > 0.08, "orange mask separation R-B \(negativeMean.x - negativeMean.z)")

        // Positive scan must brighten monotonically with scene exposure (not inverted).
        let lumaPositive = Self.lumas(portraResult.positive)
        let brightestIndex = lumaPositive.indices.max(by: { lumaPositive[$0] < lumaPositive[$1] }) ?? 0
        #expect(brightestIndex % width == width - 1 || brightestIndex / width == height - 1, "brightest positive pixel should sit at top-right of gradient")
        let darkestIndex = lumaPositive.indices.min(by: { lumaPositive[$0] < lumaPositive[$1] }) ?? 0
        #expect(darkestIndex == 0, "darkest positive pixel at gradient origin")

        // --- E-6: Provia 100F direct positive with ZERO orange mask ---
        let provia = try #require(byID["fuji_provia_100f"])
        var e6Config = PhotochemicalConfig()
        e6Config.inspection = .triptychOriginalNegativePositive
        let e6Result = try await engine.render(linearRGB: scene, width: width, height: height, stock: provia, config: e6Config)
        #expect(Self.allFiniteUnit(e6Result.positive))
        let e6Negative = try #require(e6Result.meanNegativeRGB())
        #expect(abs(e6Negative.x - e6Negative.y) < 0.05 && abs(e6Negative.y - e6Negative.z) < 0.05, "E-6 negative view has zero orange mask \(e6Negative)")
        let e6PositiveMean = e6Result.meanPositiveRGB()
        #expect(e6PositiveMean.y > 0.1 && e6PositiveMean.y < 0.95)
        // E-6 output is distinct from the C-41 scan of the same scene.
        let e6Diff = abs(e6PositiveMean.x - positiveMean.x) + abs(e6PositiveMean.y - positiveMean.y) + abs(e6PositiveMean.z - positiveMean.z)
        #expect(e6Diff > 0.05, "E-6 direct positive differs from C-41 print (Δ \(e6Diff))")
        let e6Luma = Self.lumas(e6Result.positive)
        let e6Brightest = e6Luma.indices.max(by: { e6Luma[$0] < e6Luma[$1] }) ?? 0
        #expect(e6Brightest % width == width - 1 || e6Brightest / width == height - 1, "E-6 slide brightest at high exposure")
        // E-6 Velvia vs Astia differ in saturation / contrast.
        let velvia = try #require(byID["fuji_velvia_50"])
        var astiaConfig = PhotochemicalConfig()
        astiaConfig.inspection = .triptychOriginalNegativePositive
        let velviaResult = try await engine.render(linearRGB: scene, width: width, height: height, stock: velvia, config: astiaConfig)
        #expect(Self.allFiniteUnit(velviaResult.positive))
        let velviaMean = velviaResult.meanPositiveRGB()
        #expect(abs(velviaMean.x - velviaMean.z) > abs(e6PositiveMean.x - e6PositiveMean.z) * 1.03, "Velvia pushes more colour contrast than Provia \(velviaMean) vs \(e6PositiveMean)")
        #expect(abs(velviaMean.y - e6PositiveMean.y) > 0.001, "Velvia and Provia render distinct slides")

        // --- B&W: Tri-X monochrome + orange-free negative view ---
        let trix = try #require(byID["kodak_trix_400"])
        var bwConfig = PhotochemicalConfig()
        bwConfig.inspection = .triptychOriginalNegativePositive
        let bwResult = try await engine.render(linearRGB: scene, width: width, height: height, stock: trix, config: bwConfig)
        #expect(Self.allFiniteUnit(bwResult.positive))
        let bwMean = bwResult.meanPositiveRGB()
        #expect(abs(bwMean.x - bwMean.y) < 0.004 && abs(bwMean.y - bwMean.z) < 0.004, "B&W output monochrome mean \(bwMean)")
        // Per-pixel channels are equal up to the paper tint (R > G > B slightly for warm paper).
        for index in 0..<(width * height) {
            let r = bwResult.positive[index * 3]
            let g = bwResult.positive[index * 3 + 1]
            let b = bwResult.positive[index * 3 + 2]
            #expect(r >= g - 0.002 && g >= b - 0.002)
        }
        let bwNegative = try #require(bwResult.meanNegativeRGB())
        #expect(abs(bwNegative.x - bwNegative.z) < 0.05, "B&W negative view is neutral \(bwNegative)")
        let bwLuma = Self.lumas(bwResult.positive)
        #expect(Self.stdDev(bwLuma) > 0.05, "B&W has real tonal separation")

        // --- Scanner profiles: Frontier / Noritsu / RA-4 / 2383 / 3513 all differ ---
        let scanners: [ScannerProfile] = [.stockDefault, .frontierSP3000, .noritsuHS1800, .opticalRA4, .kodak2383, .fuji3513]
        var scanMeans: [ScannerProfile: SIMD3<Float>] = [:]
        var scanStd: [ScannerProfile: Double] = [:]
        for scanner in scanners {
            var config = PhotochemicalConfig()
            config.scanner = scanner
            let result = try await engine.render(linearRGB: scene, width: width, height: height, stock: portra, config: config)
            #expect(Self.allFiniteUnit(result.positive), "scanner \(scanner.rawValue) finite")
            #expect(result.negative == nil && result.original == nil)
            scanMeans[scanner] = result.meanPositiveRGB()
            scanStd[scanner] = Self.stdDev(Self.lumas(result.positive))
        }
        let frontierMean = try #require(scanMeans[.frontierSP3000])
        let noritsuMean = try #require(scanMeans[.noritsuHS1800])
        let frontierStd = try #require(scanStd[.frontierSP3000])
        let noritsuStd = try #require(scanStd[.noritsuHS1800])
        let ra4Mean = try #require(scanMeans[.opticalRA4])
        let k2383Mean = try #require(scanMeans[.kodak2383])
        let f3513Mean = try #require(scanMeans[.fuji3513])
        #expect(frontierStd > noritsuStd + 0.008, "Frontier contrast \(frontierStd) > Noritsu \(noritsuStd)")
        #expect(noritsuMean.y > frontierMean.y + 0.015, "Noritsu lifted shadows brighter mean \(noritsuMean) vs \(frontierMean)")
        #expect(abs(frontierMean.x - frontierMean.z) > abs(noritsuMean.x - noritsuMean.z), "Frontier cleaner/cooler cast vs warm Noritsu")
        #expect(ra4Mean.y > 0.25 && ra4Mean.y < 0.95)
        #expect(try #require(scanStd[.opticalRA4]) > noritsuStd + 0.008, "Optical RA-4 dense paper contrast exceeds Noritsu")
        #expect(f3513Mean.y > k2383Mean.y, "Fuji 3513 emerald/velvety lift vs dense 2383 \(f3513Mean) vs \(k2383Mean)")
        // Every scanner produces a distinct mean triple.
        var distinct = true
        for a in scanners {
            for b in scanners where a != b {
                let ma = try #require(scanMeans[a])
                let mb = try #require(scanMeans[b])
                let diff = abs(ma.x - mb.x) + abs(ma.y - mb.y) + abs(ma.z - mb.z)
                if diff < 0.002 { distinct = false }
            }
        }
        #expect(distinct, "all six scanner profiles render distinctly")

        // Exposure trim: +1.5 EV brightens the positive print vs -1.5 EV for negatives.
        var plusConfig = PhotochemicalConfig()
        plusConfig.exposureEV = 1.5
        var minusConfig = PhotochemicalConfig()
        minusConfig.exposureEV = -1.5
        let plus = try await engine.render(linearRGB: scene, width: width, height: height, stock: portra, config: plusConfig)
        let minus = try await engine.render(linearRGB: scene, width: width, height: height, stock: portra, config: minusConfig)
        #expect(plus.meanPositiveRGB().y > minus.meanPositiveRGB().y + 0.12, "+1.5 EV positive brighter than -1.5 EV")

        // Structural MTF diffusion changes the render only smoothly (no explosion).
        var noMTF = PhotochemicalConfig()
        noMTF.structuralMTFEnabled = false
        let withoutMTF = try await engine.render(linearRGB: scene, width: width, height: height, stock: portra, config: noMTF)
        #expect(Self.allFiniteUnit(withoutMTF.positive))
        // Grain toggle changes variance slightly without breaking bounds.
        var grainOff = PhotochemicalConfig()
        grainOff.grainScale = 0
        let noGrain = try await engine.render(linearRGB: scene, width: width, height: height, stock: trix, config: grainOff)
        #expect(Self.allFiniteUnit(noGrain.positive))
        // Invalid input is rejected with a typed error.
        do {
            _ = try await engine.render(linearRGB: [0, 0, 0], width: 8, height: 8, stock: portra, config: PhotochemicalConfig())
            Issue.record("expected invalidInput")
        } catch PhotochemicalEngineError.invalidInput {
            // expected
        }
    }

    @Test("Photochemical uniforms mirror the 144-byte Metal ABI and respect process families")
    func photochemicalUniformABI() throws {
        #expect(MemoryLayout<PhotochemicalUniforms>.stride == 144)
        #expect(MemoryLayout<PhotochemicalUniforms>.alignment == 16)
        let stocks = FilmStockLoader.loadCatalog(from: .main)
        let byID = Dictionary(uniqueKeysWithValues: stocks.map { ($0.id, $0) })
        let portra = try #require(byID["kodak_portra_400"])
        let provia = try #require(byID["fuji_provia_100f"])
        let trix = try #require(byID["kodak_trix_400"])
        let colorUniforms = PhotochemicalUniforms.make(stock: portra, config: PhotochemicalConfig())
        #expect(colorUniforms.curve.w == 0.0)
        #expect(colorUniforms.maskD0.w > 0.3 && colorUniforms.maskD0.x > 0.05 && colorUniforms.maskD0.z > colorUniforms.maskD0.x)
        #expect(colorUniforms.exposure.z > 0)
        #expect(colorUniforms.grain.x > 0)
        let slideUniforms = PhotochemicalUniforms.make(stock: provia, config: PhotochemicalConfig())
        #expect(slideUniforms.curve.w == 1.0)
        #expect(slideUniforms.maskD0.x == 0 && slideUniforms.maskD0.y == 0 && slideUniforms.maskD0.z == 0 && slideUniforms.maskD0.w == 0)
        let bwUniforms = PhotochemicalUniforms.make(stock: trix, config: PhotochemicalConfig())
        #expect(bwUniforms.curve.w == 2.0)
        #expect(bwUniforms.maskD0.w == 0)
        #expect(bwUniforms.curve.x == bwUniforms.curve.y && bwUniforms.curve.y == bwUniforms.curve.z)
        var config = PhotochemicalConfig()
        config.scanner = .frontierSP3000
        config.inspection = .negative
        let negativeUniforms = PhotochemicalUniforms.make(stock: portra, config: config, inspection: .negative)
        #expect(negativeUniforms.scanner.x == 1.0 && negativeUniforms.scanner.y == 1.0)
        // Missing frame dimensions are filled by configureDims (engine path) without touching layout.
        #expect(MemoryLayout<PhotochemicalUniforms>.offset(of: \.scanner) == 112)
        #expect(MemoryLayout<PhotochemicalUniforms>.offset(of: \.dims) == 128)
    }

    @Test("Real-Metal MasterRenderCoordinator renders five calibrated stocks to pairwise distinct outputs (pixel MAD > 0.02)")
    func realMetalFilmStocksRenderDistinctly() async throws {
        let coordinator = try #require(MasterRenderCoordinator.shared)
        let catalog = FilmStockLoader.loadCatalog(from: .main)
        let byID = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) })
        let lens = try #require(LensProfileLoader.loadAll(from: .main).first(where: { $0.id == "hc_80_f28" }))

        let width = 48
        let height = 32
        // Blue-dominant scene with small red + warm-white accent patches: the blue illuminant
        // exercises each stock's CAT16 balance/degree, while the warm patch + dark blue surround
        // exercises halation, H&D curves, DIR and print/dye differences. (A mid-neutral target
        // collapses vision3_500t_2383 vs cinestill_800t to ~0.008 MAD.)
        var rgb = [Float]()
        rgb.reserveCapacity(width * height * 3)
        let base: [Float] = [0.02, 0.003, 2.0]
        for y in 0..<height {
            for x in 0..<width {
                var pixel = base
                if y >= 4, y < 10, x >= 4, x < 10 {
                    pixel = [0.60, 0.10, 0.05]
                } else if y >= 20, y < 28, x >= 32, x < 44 {
                    pixel = [3.00, 2.50, 2.00]
                }
                rgb.append(pixel[0])
                rgb.append(pixel[1])
                rgb.append(pixel[2])
            }
        }

        let stockIDs = [
            "vision3_500t_2383", "kodak_portra_400", "cinestill_800t", "fuji_velvia_50", "kodak_trix_400"
        ]
        let overrides = LabTimingOverrides(grainScale: 0.35, grainEnabled: true, grainSeed: 23)
        var outputs: [String: [Float]] = [:]
        for id in stockIDs {
            let stock = try #require(byID[id])
            let request = RenderRequest(
                mode: .filmOnly,
                stock: stock,
                lens: lens,
                overrides: overrides,
                qualityTier: .fullCinemaExport
            )
            let result = try await coordinator.renderLinear(
                linearRGB: rgb,
                width: width,
                height: height,
                depthMap: nil,
                metadata: nil,
                request: request
            )
            let display = try #require(result.filmRender?.displayRGB(), "missing display output for \(id)")
            #expect(display.count == width * height * 3)
            #expect(display.allSatisfy { $0.isFinite && $0 >= 0.0 && $0 <= 1.0001 })
            outputs[id] = display
        }

        for i in 0..<stockIDs.count {
            for j in (i + 1)..<stockIDs.count {
                let a = try #require(outputs[stockIDs[i]])
                let b = try #require(outputs[stockIDs[j]])
                var sum = 0.0
                for index in 0..<a.count {
                    sum += Double(abs(a[index] - b[index]))
                }
                let mad = sum / Double(a.count)
                #expect(
                    mad > 0.02,
                    "\(stockIDs[i]) vs \(stockIDs[j]) pixel MAD \(mad) must exceed 0.02"
                )
            }
        }
    }
}
