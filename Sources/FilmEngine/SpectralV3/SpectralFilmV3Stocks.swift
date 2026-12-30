import Foundation

/// Spectral V3 stock parameter roster.
///
/// The primary Stage 10 stocks are declared explicitly below (the exact `SpectralStockParams(...)`
/// literals are parsed 1:1 by `Tests/PythonReference/test_spectral_v3.py`, which asserts the
/// Python reference parameters equal the Swift constants). Every other CineGlass catalog stock
/// derives deterministically from its `FilmStockProfile` JSON so any non-`None` film stock
/// resolves cleanly without fallback surprises.
enum SpectralFilmV3Stocks {
    /// Explicit stock IDs covered by the Stage 10 reference mirror.
    static let primaryIDs: [String] = [
        "vision3_500t_2383",
        "vision3_250d_2383",
        "vision3_500t_3513",
        "archival_faded_print",
        "kodak_portra_400",
        "cinestill_800t",
        "kodak_trix_400"
    ]

    /// Explicit calibrable stocks (same order as `primaryIDs`).
    static let explicitStocks: [SpectralStockParams] = [
        SpectralStockParams(
            id: "vision3_500t_2383", printStockName: "Kodak 2383", monochrome: false, evOffset: 0.0,
            channelCrosstalk: 0.08, negativeGamma: 0.62, negToeWidth: 0.12, negToeKnee: -1.35,
            negShoulderKnee: 1.30, negDMin: 0.14, negDMax: 2.55, negShoulderSoftness: 1.0,
            couplerStrength: 0.85, couplerRow0: [-0.36, 0.18, 0.18], couplerRow1: [0.18, -0.36, 0.18],
            couplerRow2: [0.18, 0.18, -0.36], printFilterWarmth: -0.006, printFilterTint: 0.0015,
            inputBalanceRGB: [0.742, 1.073, 1.529],
            printGamma: 2.90, printMidTone: 0.282, printDMin: 0.045, printDMax: 2.88,
            paperBlack: 0.0, saturation: 1.0, fadeLift: 0.0, halationThreshold: 1.0,
            halationStrength: 0.55, halationRadiusWide: 0.014, halationRadiusCore: 0.0049,
            halationTint: [1.0, 0.30, 0.07], grainSigma: 0.021, grainScale: 1.0,
            grainDyeCloudSize: 1.6, highlightDesatStart: 0.58, highlightDesatStrength: 0.42,
            whitePoint: 0.98
        ),
        SpectralStockParams(
            id: "vision3_250d_2383", printStockName: "Kodak 2383", monochrome: false, evOffset: 0.0,
            channelCrosstalk: 0.08, negativeGamma: 0.61, negToeWidth: 0.12, negToeKnee: -1.35,
            negShoulderKnee: 1.30, negDMin: 0.14, negDMax: 2.52, negShoulderSoftness: 1.0,
            couplerStrength: 0.80, couplerRow0: [-0.36, 0.18, 0.18], couplerRow1: [0.18, -0.36, 0.18],
            couplerRow2: [0.18, 0.18, -0.36], printFilterWarmth: -0.006, printFilterTint: 0.0015,
            inputBalanceRGB: [1.0, 1.0, 1.0],
            printGamma: 2.90, printMidTone: 0.282, printDMin: 0.045, printDMax: 2.88,
            paperBlack: 0.0, saturation: 1.0, fadeLift: 0.0, halationThreshold: 1.0,
            halationStrength: 0.42, halationRadiusWide: 0.014, halationRadiusCore: 0.0049,
            halationTint: [1.0, 0.32, 0.09], grainSigma: 0.018, grainScale: 1.0,
            grainDyeCloudSize: 1.6, highlightDesatStart: 0.58, highlightDesatStrength: 0.42,
            whitePoint: 0.98
        ),
        SpectralStockParams(
            id: "vision3_500t_3513", printStockName: "Fuji 3513", monochrome: false, evOffset: 0.0,
            channelCrosstalk: 0.08, negativeGamma: 0.62, negToeWidth: 0.125, negToeKnee: -1.35,
            negShoulderKnee: 1.30, negDMin: 0.14, negDMax: 2.56, negShoulderSoftness: 1.0,
            couplerStrength: 0.85, couplerRow0: [-0.36, 0.18, 0.18], couplerRow1: [0.18, -0.36, 0.18],
            couplerRow2: [0.18, 0.18, -0.36], printFilterWarmth: -0.006, printFilterTint: 0.0015,
            inputBalanceRGB: [1.0, 1.0, 1.0],
            printGamma: 2.70, printMidTone: 0.274, printDMin: 0.050, printDMax: 2.78,
            paperBlack: 0.0, saturation: 1.0, fadeLift: 0.0, halationThreshold: 1.0,
            halationStrength: 0.50, halationRadiusWide: 0.014, halationRadiusCore: 0.0049,
            halationTint: [1.0, 0.30, 0.08], grainSigma: 0.022, grainScale: 1.05,
            grainDyeCloudSize: 1.6, highlightDesatStart: 0.58, highlightDesatStrength: 0.42,
            whitePoint: 0.98
        ),
        SpectralStockParams(
            id: "archival_faded_print", printStockName: "Kodak 2383 (Faded)", monochrome: false, evOffset: 0.0,
            channelCrosstalk: 0.09, negativeGamma: 0.60, negToeWidth: 0.13, negToeKnee: -1.30,
            negShoulderKnee: 1.28, negDMin: 0.16, negDMax: 2.50, negShoulderSoftness: 1.05,
            couplerStrength: 0.75, couplerRow0: [-0.36, 0.18, 0.18], couplerRow1: [0.18, -0.36, 0.18],
            couplerRow2: [0.18, 0.18, -0.36], printFilterWarmth: -0.006, printFilterTint: 0.0015,
            inputBalanceRGB: [1.0, 1.0, 1.0],
            printGamma: 2.05, printMidTone: 0.319, printDMin: 0.060, printDMax: 2.24,
            paperBlack: 0.0, saturation: 0.82, fadeLift: 0.14, halationThreshold: 1.0,
            halationStrength: 0.38, halationRadiusWide: 0.014, halationRadiusCore: 0.0049,
            halationTint: [1.0, 0.34, 0.12], grainSigma: 0.023, grainScale: 1.1,
            grainDyeCloudSize: 1.7, highlightDesatStart: 0.54, highlightDesatStrength: 0.46,
            whitePoint: 0.96
        ),
        SpectralStockParams(
            id: "kodak_portra_400", printStockName: "Kodak 2383", monochrome: false, evOffset: 0.0,
            channelCrosstalk: 0.07, negativeGamma: 0.56, negToeWidth: 0.14, negToeKnee: -1.40,
            negShoulderKnee: 1.35, negDMin: 0.16, negDMax: 2.40, negShoulderSoftness: 1.0,
            couplerStrength: 0.62, couplerRow0: [-0.36, 0.18, 0.18], couplerRow1: [0.18, -0.36, 0.18],
            couplerRow2: [0.18, 0.18, -0.36], printFilterWarmth: -0.006, printFilterTint: 0.0015,
            inputBalanceRGB: [1.0, 1.0, 1.0],
            printGamma: 2.66, printMidTone: 0.264, printDMin: 0.048, printDMax: 2.86,
            paperBlack: 0.0, saturation: 0.96, fadeLift: 0.0, halationThreshold: 1.0,
            halationStrength: 0.28, halationRadiusWide: 0.012, halationRadiusCore: 0.0042,
            halationTint: [1.0, 0.32, 0.10], grainSigma: 0.018, grainScale: 0.85,
            grainDyeCloudSize: 1.5, highlightDesatStart: 0.60, highlightDesatStrength: 0.40,
            whitePoint: 0.98
        ),
        SpectralStockParams(
            id: "cinestill_800t", printStockName: "Kodak 2383", monochrome: false, evOffset: 0.0,
            channelCrosstalk: 0.09, negativeGamma: 0.64, negToeWidth: 0.12, negToeKnee: -1.35,
            negShoulderKnee: 1.30, negDMin: 0.15, negDMax: 2.58, negShoulderSoftness: 1.0,
            couplerStrength: 0.90, couplerRow0: [-0.36, 0.18, 0.18], couplerRow1: [0.18, -0.36, 0.18],
            couplerRow2: [0.18, 0.18, -0.36], printFilterWarmth: -0.006, printFilterTint: 0.0015,
            inputBalanceRGB: [1.0, 1.0, 1.0],
            printGamma: 2.65, printMidTone: 0.286, printDMin: 0.050, printDMax: 2.76,
            paperBlack: 0.0, saturation: 1.04, fadeLift: 0.0, halationThreshold: 1.0,
            halationStrength: 0.62, halationRadiusWide: 0.016, halationRadiusCore: 0.0056,
            halationTint: [1.0, 0.28, 0.06], grainSigma: 0.026, grainScale: 1.15,
            grainDyeCloudSize: 1.8, highlightDesatStart: 0.58, highlightDesatStrength: 0.42,
            whitePoint: 0.98
        ),
        SpectralStockParams(
            id: "kodak_trix_400", printStockName: "Kodak 2383 (B&W Print)", monochrome: true, evOffset: 0.0,
            channelCrosstalk: 0.0, negativeGamma: 0.72, negToeWidth: 0.14, negToeKnee: -1.35,
            negShoulderKnee: 1.30, negDMin: 0.22, negDMax: 2.65, negShoulderSoftness: 1.0,
            couplerStrength: 0.0, couplerRow0: [0.0, 0.0, 0.0], couplerRow1: [0.0, 0.0, 0.0],
            couplerRow2: [0.0, 0.0, 0.0], printFilterWarmth: 0.0, printFilterTint: 0.0,
            inputBalanceRGB: [1.0, 1.0, 1.0],
            printGamma: 2.80, printMidTone: 0.237, printDMin: 0.040, printDMax: 2.90,
            paperBlack: 0.0, saturation: 0.0, fadeLift: 0.0, halationThreshold: 1.0,
            halationStrength: 0.12, halationRadiusWide: 0.010, halationRadiusCore: 0.0035,
            halationTint: [1.0, 0.72, 0.50], grainSigma: 0.034, grainScale: 1.25,
            grainDyeCloudSize: 2.0, highlightDesatStart: 0.60, highlightDesatStrength: 0.35,
            whitePoint: 0.97
        )
    ]

    /// Explicit stocks indexed by film stock ID.
    static let explicitByID: [String: SpectralStockParams] = Dictionary(
        explicitStocks.map { ($0.id, $0) },
        uniquingKeysWith: { first, _ in first }
    )

    /// Resolves Spectral V3 parameters for any CineGlass stock (explicit primary or derived).
    static func params(for stock: FilmStockProfile) -> SpectralStockParams {
        if let explicit = explicitByID[stock.id] {
            return explicit
        }
        return derived(from: stock)
    }

    /// Deterministic derivation for the remaining 16 catalog stocks from their V2 profile JSON.
    private static func derived(from stock: FilmStockProfile) -> SpectralStockParams {
        var p = explicitStocks[0]
        p.id = stock.id
        p.printStockName = stock.printStock.name
        p.monochrome = stock.isMonochrome
        p.channelCrosstalk = stock.isMonochrome ? 0 : 0.08
        p.negativeGamma = clamp(mean(stock.negativeCurve.gammaRGB, fallback: 0.60), 0.45, 0.90)
        p.negDMin = clamp(mean(stock.negativeCurve.dMinRGB, fallback: 0.14), 0.05, 0.40)
        p.negDMax = clamp(mean(stock.negativeCurve.dMaxRGB, fallback: 2.55), p.negDMin + 0.5, 3.20)
        p.couplerStrength = stock.isMonochrome
            ? 0
            : clamp(Float(stock.dirCoupler.densityModulation), 0.50, 1.00)
        p.printGamma = clamp(mean(stock.printStock.gammaRGB, fallback: 2.30) * 1.15, 1.70, 2.95)
        p.printDMin = clamp(mean(stock.printStock.dMinRGB, fallback: 0.05), 0.01, 0.20)
        p.printDMax = clamp(mean(stock.printStock.dMaxRGB, fallback: 2.30) + 0.38, p.printDMin + 0.8, 3.00)
        p.printMidTone = clamp(0.801 / max(p.printDMax - p.printDMin, 0.2), 0.15, 0.45)
        p.printFilterWarmth = stock.isMonochrome ? 0 : explicitStocks[0].printFilterWarmth
        p.printFilterTint = stock.isMonochrome ? 0 : explicitStocks[0].printFilterTint
        p.inputBalanceRGB = [1.0, 1.0, 1.0]
        p.saturation = stock.isMonochrome ? 0 : clamp(Float(stock.export.saturation), 0.60, 1.30)
        p.fadeLift = (stock.negativeFade.enabled || stock.printFade.enabled) ? 0.10 : 0.0
        p.halationStrength = stock.isMonochrome
            ? 0.12
            : clamp(Float(stock.halation.strength), 0.0, 1.0)
        p.halationRadiusWide = clamp(Float(stock.halation.radiusFraction), 0.004, 0.030)
        p.halationRadiusCore = p.halationRadiusWide * 0.35
        if stock.halation.tintRGB.count >= 3 {
            p.halationTint = stock.halation.tintRGB.prefix(3).map { Float($0) }
        }
        p.grainSigma = clamp(mean(stock.grain.sigmaRGB, fallback: 0.012) * 1.65, 0.006, 0.038)
        p.grainScale = stock.isMonochrome ? 1.15 : 1.0
        p.highlightDesatStart = clamp(Float(stock.export.highlightDesatStart), 0.30, 0.95)
        p.highlightDesatStrength = clamp(Float(stock.export.highlightDesatStrength), 0.0, 0.80)
        return p
    }

    private static func mean(_ values: [Double], fallback: Double) -> Float {
        guard !values.isEmpty else { return Float(fallback) }
        let total = values.reduce(0, +)
        let average = total / Double(values.count)
        return Float(average.isFinite ? average : fallback)
    }

    private static func clamp(_ value: Float, _ lower: Float, _ upper: Float) -> Float {
        guard value.isFinite else { return lower }
        return min(max(value, lower), upper)
    }
}

