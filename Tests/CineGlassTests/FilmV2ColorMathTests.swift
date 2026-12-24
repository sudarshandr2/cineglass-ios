import CoreGraphics
import Foundation
import ImageIO
import Metal
import Testing
@testable import CineGlass

@Suite("Film V2 physical color math parity")
struct FilmV2ColorMathTests {
    private final class BundleToken: NSObject {}

    // MARK: - Golden vector schema (Tests/PythonReference/golden_vectors/golden_parity_v1.json)

    private struct GoldenRoot: Decodable {
        let filmV2: GoldenFilmV2
    }

    private struct GoldenFilmV2: Decodable {
        let cat16: GoldenCAT16
        let virtualExposure: GoldenVirtualExposure
        let halation: GoldenHalation
        let negativeCurveSamples: GoldenNegativeCurveSamples
        let negativeDir: GoldenNegativeDir
        let print2383: GoldenPrintStage
        let print3513: GoldenPrintStage
        let printFade: GoldenPrintFade
        let viewing: GoldenViewing
        let huntOklab: GoldenHunt
        let dyeExport: GoldenDyeExport
        let stocksDeterministic: [String: GoldenStockRender]
        let grainReference: GoldenGrainReference

        enum CodingKeys: String, CodingKey {
            case cat16
            case virtualExposure = "virtual_exposure"
            case halation
            case negativeCurveSamples = "negative_curve_samples"
            case negativeDir = "negative_dir"
            case print2383 = "print_2383"
            case print3513 = "print_3513"
            case printFade = "print_fade"
            case viewing
            case huntOklab = "hunt_oklab"
            case dyeExport = "dye_export"
            case stocksDeterministic = "stocks_deterministic"
            case grainReference = "grain_reference"
        }
    }

    private struct GoldenCAT16: Decodable {
        let sceneXy: [Double]
        let balanceKelvin: Double
        let degreeFactor: Double
        let adaptingLuminance: Double
        let degreeD: Double
        let matrix3x3Rowmajor: [[Double]]
        let inputLinearRgb: [[[Double]]]
        let outputLinearRgb: [[[Double]]]
        let neutralMatchKelvin: Double
        let neutralMatchOutputRgb: [[Double]]

        enum CodingKeys: String, CodingKey {
            case sceneXy = "scene_xy"
            case balanceKelvin = "balance_kelvin"
            case degreeFactor = "degree_factor"
            case adaptingLuminance = "adapting_luminance"
            case degreeD = "degree_d"
            case matrix3x3Rowmajor = "matrix3x3_rowmajor"
            case inputLinearRgb = "input_linear_rgb"
            case outputLinearRgb = "output_linear_rgb"
            case neutralMatchKelvin = "neutral_match_kelvin"
            case neutralMatchOutputRgb = "neutral_match_output_rgb"
        }
    }

    private struct GoldenVirtualExposure: Decodable {
        let deltaEv: Double
        let clipLevel: Double
        let neutralizeStrength: Double
        let headroom: Double
        let inputLinearRgb: [[[Double]]]
        let outputNeutralizedRgb: [[[Double]]]
        let outputExposedRgb: [[[Double]]]

        enum CodingKeys: String, CodingKey {
            case deltaEv = "delta_ev"
            case clipLevel = "clip_level"
            case neutralizeStrength = "neutralize_strength"
            case headroom
            case inputLinearRgb = "input_linear_rgb"
            case outputNeutralizedRgb = "output_neutralized_rgb"
            case outputExposedRgb = "output_exposed_rgb"
        }
    }

    private struct GoldenHalation: Decodable {
        let halationCfg: FilmStockProfile.Halation
        let widthPx: Int
        let heightPx: Int
        let inputLinearRgb: [[[Double]]]
        let outputLinearRgb: [[[Double]]]

        enum CodingKeys: String, CodingKey {
            case halationCfg = "halation_cfg"
            case widthPx = "width_px"
            case heightPx = "height_px"
            case inputLinearRgb = "input_linear_rgb"
            case outputLinearRgb = "output_linear_rgb"
        }
    }

    private struct GoldenNegativeCurveSamples: Decodable {
        let logE: [Double]
        let gamma: Double
        let dMin: Double
        let dMax: Double
        let logERef: Double
        let outputDensity: [Double]
        let outputSlope: [Double]

        enum CodingKeys: String, CodingKey {
            case logE
            case gamma
            case dMin
            case dMax
            case logERef
            case outputDensity = "output_density"
            case outputSlope = "output_slope"
        }
    }

    private struct GoldenNegativeDir: Decodable {
        let negativeCurveCfg: FilmStockProfile.NegativeCurve
        let dirCouplerCfg: FilmStockProfile.DirCoupler
        let inputExposureRgb: [[[Double]]]
        let outputNegDensityBeforeDirRgb: [[[Double]]]
        let outputNegDensityAfterDirRgb: [[[Double]]]

        enum CodingKeys: String, CodingKey {
            case negativeCurveCfg = "negativeCurve_cfg"
            case dirCouplerCfg = "dirCoupler_cfg"
            case inputExposureRgb = "input_exposure_rgb"
            case outputNegDensityBeforeDirRgb = "output_neg_density_before_dir_rgb"
            case outputNegDensityAfterDirRgb = "output_neg_density_after_dir_rgb"
        }
    }

    private struct GoldenPrintStage: Decodable {
        let printStockCfg: FilmStockProfile.PrintStock
        let printerLightsRgb: [Double]
        let contrast: Double
        let inputNegDensityRgb: [[[Double]]]
        let outputPrintDensityRgb: [[[Double]]]
        let outputTransmittanceRgb: [[[Double]]]
        let printerLightsAltRgb: [Double]
        let outputPrintDensityAltRgb: [[[Double]]]

        enum CodingKeys: String, CodingKey {
            case printStockCfg = "printStock_cfg"
            case printerLightsRgb = "printer_lights_rgb"
            case contrast
            case inputNegDensityRgb = "input_neg_density_rgb"
            case outputPrintDensityRgb = "output_print_density_rgb"
            case outputTransmittanceRgb = "output_transmittance_rgb"
            case printerLightsAltRgb = "printer_lights_alt_rgb"
            case outputPrintDensityAltRgb = "output_print_density_alt_rgb"
        }
    }

    private struct GoldenPrintFade: Decodable {
        let printFadeCfg: FilmStockProfile.PrintFade
        let inputPrintDensityRgb: [[[Double]]]
        let outputPrintDensityRgb: [[[Double]]]
        let outputTransmittanceRgb: [[[Double]]]

        enum CodingKeys: String, CodingKey {
            case printFadeCfg = "printFade_cfg"
            case inputPrintDensityRgb = "input_print_density_rgb"
            case outputPrintDensityRgb = "output_print_density_rgb"
            case outputTransmittanceRgb = "output_transmittance_rgb"
        }
    }

    private struct GoldenViewing: Decodable {
        let viewingCfg: FilmStockProfile.Viewing
        let widthPx: Int
        let inputTransmittanceRgb: [[[Double]]]
        let outputViewedRgb: [[[Double]]]

        enum CodingKeys: String, CodingKey {
            case viewingCfg = "viewing_cfg"
            case widthPx = "width_px"
            case inputTransmittanceRgb = "input_transmittance_rgb"
            case outputViewedRgb = "output_viewed_rgb"
        }
    }

    private struct GoldenHunt: Decodable {
        let perceptualCfg: FilmStockProfile.Perceptual
        let saturation: Double
        let inputLinearRgb: [[[Double]]]
        let outputLinearRgb: [[[Double]]]

        enum CodingKeys: String, CodingKey {
            case perceptualCfg = "perceptual_cfg"
            case saturation
            case inputLinearRgb = "input_linear_rgb"
            case outputLinearRgb = "output_linear_rgb"
        }
    }

    private struct GoldenDyeExport: Decodable {
        let exportCfg: FilmStockProfile.Export
        let inputLinearRgb: [[[Double]]]
        let outputLinearRgb: [[[Double]]]
        let outputSrgb: [[[Double]]]

        enum CodingKeys: String, CodingKey {
            case exportCfg = "export_cfg"
            case inputLinearRgb = "input_linear_rgb"
            case outputLinearRgb = "output_linear_rgb"
            case outputSrgb = "output_srgb"
        }
    }

    private struct GoldenOverrides: Decodable {
        let grainScale: Double
        let negExposureEv: Double
        let printerLights: [Double]
        let sceneIlluminantXy: [Double]

        enum CodingKeys: String, CodingKey {
            case grainScale = "grain_scale"
            case negExposureEv = "neg_exposure_ev"
            case printerLights = "printer_lights"
            case sceneIlluminantXy = "scene_illuminant_xy"
        }
    }

    private struct GoldenStockRender: Decodable {
        let stockId: String
        let overrides: GoldenOverrides
        let balanceKelvin: Double
        let cat16DegreeFactor: Double
        let cat16Degree: Double
        let inputLinearRgb: [[[Double]]]
        let linearOutRgb: [[[Double]]]
        let outputSrgb: [[[Double]]]

        enum CodingKeys: String, CodingKey {
            case stockId = "stock_id"
            case overrides
            case balanceKelvin = "balance_kelvin"
            case cat16DegreeFactor = "cat16_degree_factor"
            case cat16Degree = "cat16_degree"
            case inputLinearRgb = "input_linear_rgb"
            case linearOutRgb = "linear_out_rgb"
            case outputSrgb = "output_srgb"
        }
    }

    private struct GoldenGrainReference: Decodable {
        let grainCfg: FilmStockProfile.Grain
        let seed: Int
        let grainScale: Double
        let inputNegDensityRgb: [[[Double]]]
        let outputNegDensityRgb: [[[Double]]]

        enum CodingKeys: String, CodingKey {
            case grainCfg = "grain_cfg"
            case seed
            case grainScale = "grain_scale"
            case inputNegDensityRgb = "input_neg_density_rgb"
            case outputNegDensityRgb = "output_neg_density_rgb"
        }
    }

    private enum EXIFTestError: Error {
        case missingSource
        case missingProperties
        case missingExif
        case missingTIFF
        case missingUserComment
    }

    // MARK: - Helpers

    private static func loadGolden() throws -> GoldenFilmV2 {
        let bundle = Bundle(for: BundleToken.self)
        guard let url = bundle.url(forResource: "golden_parity_v1", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(GoldenRoot.self, from: data).filmV2
    }

    private static func dimensions(_ image: [[[Double]]]) -> (width: Int, height: Int) {
        (image.first?.count ?? 0, image.count)
    }

    private static func flatten(_ image: [[[Double]]]) -> [Float] {
        let width = image.first?.count ?? 0
        var output = [Float]()
        output.reserveCapacity(image.count * width * 3)
        for row in image {
            for pixel in row {
                for channel in pixel {
                    output.append(Float(channel))
                }
            }
        }
        return output
    }

    private static func flattenPixels(_ pixels: [[Double]]) -> [Float] {
        var output = [Float]()
        output.reserveCapacity(pixels.count * 3)
        for pixel in pixels {
            for channel in pixel {
                output.append(Float(channel))
            }
        }
        return output
    }

    private static func psnr(_ reference: [Float], _ candidate: [Float]) -> Double {
        guard reference.count == candidate.count, !reference.isEmpty else {
            return -Double.infinity
        }
        var sumSquared = 0.0
        for index in reference.indices {
            let expected = Double(reference[index])
            let actual = Double(candidate[index])
            guard expected.isFinite, actual.isFinite else { return -Double.infinity }
            let delta = expected - actual
            sumSquared += delta * delta
        }
        let mse = sumSquared / Double(reference.count)
        if mse <= 1e-20 { return 200.0 }
        return 10.0 * log10(1.0 / mse)
    }

    private static func lumaRec709(_ rgb: [Float]) -> [Float] {
        let pixelCount = rgb.count / 3
        var output = [Float](repeating: 0, count: pixelCount)
        for index in 0..<pixelCount {
            let offset = index * 3
            output[index] = 0.2126 * rgb[offset] + 0.7152 * rgb[offset + 1] + 0.0722 * rgb[offset + 2]
        }
        return output
    }

    private static func standardDeviation(_ values: [Float]) -> Double {
        guard !values.isEmpty else { return 0 }
        var sum = 0.0
        var sumSquares = 0.0
        for value in values {
            let v = Double(value)
            sum += v
            sumSquares += v * v
        }
        let count = Double(values.count)
        let mean = sum / count
        return sqrt(max(sumSquares / count - mean * mean, 0))
    }

    private static func requirePipeline() throws -> FilmPipeline {
        guard let pipeline = FilmPipeline.shared else {
            throw CocoaError(.featureUnsupported)
        }
        return pipeline
    }

    private static func stock(_ id: String) throws -> FilmStockProfile {
        let profiles = FilmStockLoader.loadAll(from: .main)
        guard let profile = profiles.first(where: { $0.id == id }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return profile
    }

    // MARK: - 1. Bundled film stock profiles

    @Test("All four FilmStockProfile JSONs load in roster order and map 1:1 to FilmStockOption")
    func filmStockProfilesLoadAndMap() throws {
        let stocks = FilmStockLoader.loadAll(from: .main)
        #expect(stocks.count == 4)
        #expect(stocks.map(\.id) == FilmStockOption.allCases.map(\.rawValue))

        for (index, stock) in stocks.enumerated() {
            let option = FilmStockOption.allCases[index]
            #expect(stock.id == option.rawValue)
            #expect(stock.schemaVersion == "2.0")
            #expect(stock.option == option)
            #expect(FilmStockLoader.option(for: stock) == option)
            #expect(FilmStockLoader.profile(for: option, in: stocks)?.id == stock.id)
            #expect(!stock.displayName.isEmpty && !stock.shortBadge.isEmpty && !stock.description.isEmpty)
            #expect(stock.balanceKelvin >= 2500 && stock.balanceKelvin <= 8000)
            #expect(stock.cat16DegreeFactor > 0 && stock.cat16DegreeFactor <= 1)
            #expect(stock.sensor.clipLevel > 0 && stock.sensor.clipExtensionHeadroom > 0)
            #expect(stock.halation.tintRGB.count == 3 && stock.halation.radiusFraction > 0)
            #expect(stock.negativeCurve.gammaRGB.count == 3)
            #expect(stock.negativeCurve.gammaRGB.allSatisfy { abs($0 - 0.60) < 0.05 })
            #expect(stock.negativeCurve.dMinRGB.count == 3 && stock.negativeCurve.dMaxRGB.count == 3)
            #expect(stock.dirCoupler.interlayerMatrix3x3.count == 3)
            #expect(stock.dirCoupler.interlayerMatrix3x3.allSatisfy { $0.count == 3 })
            #expect(stock.grain.sigmaRGB.count == 3 && stock.grain.sigmaRGB.allSatisfy { $0 > 0 })
            #expect(stock.printStock.gammaRGB.count == 3 && stock.printStock.midDensityRGB.count == 3)
            #expect(stock.printStock.defaultPrinterLightsRGB == [25, 25, 25])
            #expect(["2383", "3513"].contains(stock.printCurveLabel))
            #expect(stock.export.dyeMatrix3x3.count == 3)
            #expect(stock.export.dyeMatrix3x3.allSatisfy { $0.count == 3 })
            #expect(stock.timing.zoneBoundariesStops.count == 6)
            #expect(stock.timing.zoneCentersStops.count == 7)

            let encoded = try JSONEncoder().encode(stock)
            let decoded = try JSONDecoder().decode(FilmStockProfile.self, from: encoded)
            #expect(decoded == stock)
        }

        let byID = Dictionary(uniqueKeysWithValues: stocks.map { ($0.id, $0) })
        #expect(byID["vision3_500t_2383"]?.balanceKelvin == 3200)
        #expect(byID["vision3_250d_2383"]?.balanceKelvin == 5500)
        #expect(byID["vision3_500t_2383"]?.printCurveLabel == "2383")
        #expect(byID["vision3_250d_2383"]?.printCurveLabel == "2383")
        #expect(byID["vision3_500t_3513"]?.printStock.family == "fuji3513")
        #expect(byID["vision3_500t_3513"]?.printCurveLabel == "3513")
        #expect(byID["archival_faded_print"]?.negativeFade.enabled == true)
        #expect(byID["archival_faded_print"]?.printFade.enabled == true)
        #expect(byID["archival_faded_print"]?.printCurveLabel == "2383")
        if let strong = byID["vision3_500t_2383"]?.halation.strength,
           let subtle = byID["vision3_250d_2383"]?.halation.strength {
            #expect(strong > subtle * 2.0)
        } else {
            Issue.record("Missing halation strength in bundled stocks")
        }

        // Raw Stage 3 JSON files decode directly from the bundled Resources.
        let bundle = Bundle.main
        for fileName in FilmStockLoader.profileFileNames {
            let url = try #require(
                bundle.url(forResource: fileName, withExtension: "json", subdirectory: "FilmStocks")
                    ?? bundle.url(forResource: fileName, withExtension: "json")
            )
            let rawProfile = try JSONDecoder().decode(FilmStockProfile.self, from: try Data(contentsOf: url))
            #expect(rawProfile.id == fileName)
        }
    }

    // MARK: - 2. Shared Swift ↔ Metal uniform ABI

    @Test("Swift uniform mirrors match the 16-byte-aligned Metal struct ABI")
    func shaderUniformLayouts() {
        #expect(MemoryLayout<SIMD4<Float>>.stride == 16)
        #expect(MemoryLayout<SIMD4<UInt32>>.stride == 16)

        #expect(MemoryLayout<FilmUniforms>.size == 64)
        #expect(MemoryLayout<FilmUniforms>.stride == 64)
        #expect(MemoryLayout<FilmUniforms>.alignment == 16)
        #expect(MemoryLayout<FilmUniforms>.offset(of: \.dimensions) == 0)
        #expect(MemoryLayout<FilmUniforms>.offset(of: \.sensor) == 16)
        #expect(MemoryLayout<FilmUniforms>.offset(of: \.flags) == 32)
        #expect(MemoryLayout<FilmUniforms>.offset(of: \.frame) == 48)

        #expect(MemoryLayout<CAT16Params>.size == 64)
        #expect(MemoryLayout<CAT16Params>.alignment == 16)
        #expect(MemoryLayout<CAT16Params>.offset(of: \.params) == 48)

        #expect(MemoryLayout<HalationParams>.size == 32)
        #expect(MemoryLayout<HalationParams>.offset(of: \.tint) == 16)

        #expect(MemoryLayout<GaussianBlurParams>.size == 16)
        #expect(MemoryLayout<GaussianBlurParams>.alignment == 16)

        #expect(MemoryLayout<NegativeCurveParams>.size == 64)
        #expect(MemoryLayout<NegativeCurveParams>.offset(of: \.logERef) == 48)

        #expect(MemoryLayout<DirCouplerParams>.size == 64)
        #expect(MemoryLayout<DirCouplerParams>.offset(of: \.options) == 48)

        #expect(MemoryLayout<GrainParams>.size == 48)
        #expect(MemoryLayout<GrainParams>.offset(of: \.source) == 32)

        #expect(MemoryLayout<GrainStatsPartial>.size == 32)
        #expect(MemoryLayout<GrainStatsPartial>.offset(of: \.sumSq) == 16)
        #expect(MemoryLayout<GrainStatsResult>.size == 32)
        #expect(MemoryLayout<GrainStatsResult>.offset(of: \.std) == 16)

        #expect(MemoryLayout<NegativeFadeParams>.size == 32)
        #expect(MemoryLayout<NegativeFadeParams>.offset(of: \.options) == 16)

        #expect(MemoryLayout<PrintCurveParams>.size == 96)
        #expect(MemoryLayout<PrintCurveParams>.offset(of: \.midDensity) == 48)
        #expect(MemoryLayout<PrintCurveParams>.offset(of: \.options) == 64)
        #expect(MemoryLayout<PrintCurveParams>.offset(of: \.lights) == 80)

        #expect(MemoryLayout<PrintFadeParams>.size == 32)
        #expect(MemoryLayout<PrintFadeParams>.offset(of: \.lift) == 16)

        #expect(MemoryLayout<ViewingParams>.size == 16)
        #expect(MemoryLayout<PerceptualParams>.size == 16)
        #expect(MemoryLayout<ViewingParams>.alignment == 16)
        #expect(MemoryLayout<PerceptualParams>.alignment == 16)

        #expect(MemoryLayout<ExportParams>.size == 64)
        #expect(MemoryLayout<ExportParams>.offset(of: \.config) == 48)

        #expect(MemoryLayout<LightAnalysisAccum>.size == 192)
        #expect(MemoryLayout<LightAnalysisAccum>.alignment == 16)
        #expect(MemoryLayout<LightAnalysisAccum>.offset(of: \.ill2Unweighted) == 176)

        #expect(MemoryLayout<LightAnalysisConfig>.size == 96)
        #expect(MemoryLayout<LightAnalysisConfig>.offset(of: \.medianAndCount) == 80)

        #expect(MemoryLayout<LightAnalysisResultUniform>.size == 128)
        #expect(MemoryLayout<LightAnalysisResultUniform>.offset(of: \.illuminantRGB) == 112)

        #expect(MemoryLayout<RadixSelectParams>.size == 32)
        #expect(MemoryLayout<RadixSelectParams>.offset(of: \.grid) == 16)
        #expect(MemoryLayout<MedianParams>.size == 16)
        #expect(MemoryLayout<ReductionParams>.size == 16)

        #expect(MemoryLayout<PrinterStatsPartial>.size == 32)
        #expect(MemoryLayout<PrinterStatsPartial>.offset(of: \.allSum) == 16)
        #expect(MemoryLayout<PrinterStatsResult>.size == 32)
    }

    // MARK: - 3. Step 4 / 5 — CAT16 + virtual exposure

    @Test("CAT16 chromatic adaptation matches Python golden vectors and preserves matching neutrals")
    func cat16ParityAndNeutralPreservation() async throws {
        let golden = try Self.loadGolden()
        let pipeline = try Self.requirePipeline()
        let cat = golden.cat16
        let sceneXY = SIMD2<Float>(Float(cat.sceneXy[0]), Float(cat.sceneXy[1]))

        // Pure fp64 math → fp32 rows vs golden matrix/degree.
        let matrix = LabTimingEngine.cat16Matrix(
            sceneXY: sceneXY,
            balanceKelvin: Float(cat.balanceKelvin),
            degreeFactor: Float(cat.degreeFactor),
            adaptingLuminance: Float(cat.adaptingLuminance)
        )
        #expect(abs(Double(matrix.degree) - cat.degreeD) < 2e-5)
        let rows: [SIMD4<Float>] = [matrix.row0, matrix.row1, matrix.row2]
        for row in 0..<3 {
            for column in 0..<3 {
                #expect(abs(Double(rows[row][column]) - cat.matrix3x3Rowmajor[row][column]) < 2e-5)
            }
        }

        let dims = Self.dimensions(cat.inputLinearRgb)
        let input = Self.flatten(cat.inputLinearRgb)
        let output = try await pipeline.runCAT16Stage(
            inputRGB: input,
            width: dims.width,
            height: dims.height,
            sceneXY: sceneXY,
            balanceKelvin: Float(cat.balanceKelvin),
            degreeFactor: Float(cat.degreeFactor),
            adaptingLuminance: Float(cat.adaptingLuminance)
        )
        let reference = Self.flatten(cat.outputLinearRgb)
        #expect(output.count == reference.count)
        let psnr = Self.psnr(reference, output)
        #expect(psnr > 45.0, "CAT16 PSNR \(psnr)")

        // Scene white == film balance white → neutral grays preserved (matrix ≈ identity).
        let neutralXY = LabTimingEngine.cctToXY(cat.neutralMatchKelvin)
        let neutralInput: [Float] = [0.05, 0.05, 0.05, 0.18, 0.18, 0.18, 0.7, 0.7, 0.7]
        let neutralOutput = try await pipeline.runCAT16Stage(
            inputRGB: neutralInput,
            width: 3,
            height: 1,
            sceneXY: SIMD2<Float>(Float(neutralXY.x), Float(neutralXY.y)),
            balanceKelvin: Float(cat.neutralMatchKelvin),
            degreeFactor: 0.7,
            adaptingLuminance: 50.0
        )
        let neutralReference = Self.flattenPixels(cat.neutralMatchOutputRgb)
        #expect(Self.psnr(neutralReference, neutralOutput) > 45.0)
        for index in neutralInput.indices {
            #expect(abs(neutralOutput[index] - neutralInput[index]) < 1e-4)
        }
    }

    @Test("Sensor clip neutralization and virtual exposure match Python golden vectors")
    func virtualExposureParity() async throws {
        let golden = try Self.loadGolden()
        let pipeline = try Self.requirePipeline()
        let entry = golden.virtualExposure
        let dims = Self.dimensions(entry.inputLinearRgb)
        let input = Self.flatten(entry.inputLinearRgb)
        let result = try await pipeline.runVirtualExposureStage(
            inputRGB: input,
            width: dims.width,
            height: dims.height,
            deltaEV: Float(entry.deltaEv),
            clipLevel: Float(entry.clipLevel),
            neutralizeStrength: Float(entry.neutralizeStrength),
            headroom: Float(entry.headroom)
        )
        let neutralizedPSNR = Self.psnr(Self.flatten(entry.outputNeutralizedRgb), result.neutralized)
        let exposedPSNR = Self.psnr(Self.flatten(entry.outputExposedRgb), result.exposed)
        #expect(neutralizedPSNR > 45.0, "Neutralize PSNR \(neutralizedPSNR)")
        #expect(exposedPSNR > 45.0, "Virtual exposure PSNR \(exposedPSNR)")
        // Extension shoulder is monotonic and contractive above the clip level.
        #expect(result.exposed.allSatisfy { $0.isFinite && $0 >= 0 })
    }

    // MARK: - 4. Step 6 — Halation

    @Test("Halation matches Python golden vectors with red-orange bloom around bright impulses")
    func halationParityAndRedOrangeBloom() async throws {
        let golden = try Self.loadGolden()
        let pipeline = try Self.requirePipeline()
        let entry = golden.halation
        let dims = Self.dimensions(entry.inputLinearRgb)
        let input = Self.flatten(entry.inputLinearRgb)
        let output = try await pipeline.runHalationStage(
            inputRGB: input,
            width: dims.width,
            height: dims.height,
            halation: entry.halationCfg
        )
        let reference = Self.flatten(entry.outputLinearRgb)
        #expect(reference.count == output.count)
        let psnr = Self.psnr(reference, output)
        #expect(psnr > 45.0, "Halation PSNR \(psnr)")

        // Synthetic white impulse on a dark field: red bloom > green > blue around the bulb.
        let stock = try Self.stock("vision3_500t_2383")
        let width = 160
        let height = 64
        let centerX = 80
        let centerY = 32
        var impulse = [Float](repeating: 0.01, count: width * height * 3)
        let centerIndex = (centerY * width + centerX) * 3
        impulse[centerIndex] = 16.0
        impulse[centerIndex + 1] = 16.0
        impulse[centerIndex + 2] = 16.0
        let bloom = try await pipeline.runHalationStage(
            inputRGB: impulse,
            width: width,
            height: height,
            halation: stock.halation
        )
        let ringIndex = (centerY * width + (centerX + 3)) * 3
        let addedRed = bloom[ringIndex] - impulse[ringIndex]
        let addedGreen = bloom[ringIndex + 1] - impulse[ringIndex + 1]
        let addedBlue = bloom[ringIndex + 2] - impulse[ringIndex + 2]
        #expect(addedRed > addedGreen)
        #expect(addedGreen > addedBlue)
        #expect(addedBlue > 0)
        #expect((bloom[centerIndex] - impulse[centerIndex]) > addedRed)
    }

    // MARK: - 5. Steps 7 & 8 — Negative curves + DIR

    @Test("Negative H&D curves (gamma 0.60) and DIR couplers match Python golden vectors")
    func negativeCurveAndDIRParity() async throws {
        let golden = try Self.loadGolden()
        let pipeline = try Self.requirePipeline()
        let entry = golden.negativeDir
        let dims = Self.dimensions(entry.inputExposureRgb)
        let input = Self.flatten(entry.inputExposureRgb)
        let result = try await pipeline.runNegativeDIRStage(
            exposureRGB: input,
            width: dims.width,
            height: dims.height,
            negative: entry.negativeCurveCfg,
            dir: entry.dirCouplerCfg
        )
        let beforePSNR = Self.psnr(Self.flatten(entry.outputNegDensityBeforeDirRgb), result.beforeDir)
        let afterPSNR = Self.psnr(Self.flatten(entry.outputNegDensityAfterDirRgb), result.afterDir)
        #expect(beforePSNR > 45.0, "Negative curve PSNR \(beforePSNR)")
        #expect(afterPSNR > 45.0, "DIR coupler PSNR \(afterPSNR)")

        // 1D green-layer curve fixture + analytic midtone slope γ = 0.60 at logERef.
        let samples = golden.negativeCurveSamples
        let params = NegativeCurveParams(
            gamma: SIMD4<Float>(Float(samples.gamma), Float(samples.gamma), Float(samples.gamma), 0),
            dMin: SIMD4<Float>(Float(samples.dMin), Float(samples.dMin), Float(samples.dMin), 0),
            dMax: SIMD4<Float>(Float(samples.dMax), Float(samples.dMax), Float(samples.dMax), 0),
            logERef: SIMD4<Float>(Float(samples.logERef), Float(samples.logERef), Float(samples.logERef), 0)
        )
        var exposures = [Float]()
        exposures.reserveCapacity(samples.logE.count * 3)
        for logE in samples.logE {
            let value = Float(pow(10.0, logE))
            exposures.append(contentsOf: [value, value, value])
        }
        let curve = try await pipeline.runNegativeCurveStage(
            exposureRGB: exposures,
            width: samples.logE.count,
            height: 1,
            params: params
        )
        var green = [Float]()
        green.reserveCapacity(samples.logE.count)
        for index in 0..<samples.logE.count {
            green.append(curve[index * 3 + 1])
        }
        let greenReference = samples.outputDensity.map { Float($0) }
        let curvePSNR = Self.psnr(greenReference, green)
        #expect(curvePSNR > 45.0, "Negative curve samples PSNR \(curvePSNR)")

        let epsilon = 1e-3
        let lowExposure = Float(pow(10.0, samples.logERef - epsilon))
        let highExposure = Float(pow(10.0, samples.logERef + epsilon))
        let slopeOut = try await pipeline.runNegativeCurveStage(
            exposureRGB: [lowExposure, lowExposure, lowExposure, highExposure, highExposure, highExposure],
            width: 2,
            height: 1,
            params: params
        )
        let slope = (Double(slopeOut[4]) - Double(slopeOut[1])) / (2.0 * epsilon)
        #expect(abs(slope - 0.60) < 0.01, "Midtone negative slope \(slope)")
    }

    // MARK: - 6. Steps 11–13 — Print stages, print fade, viewing

    @Test("Kodak 2383 and Fuji 3513 print stages match golden vectors and are strictly monotonic")
    func printStagesParityAndMonotonicity() async throws {
        let golden = try Self.loadGolden()
        let pipeline = try Self.requirePipeline()
        let stages: [(name: String, entry: GoldenPrintStage)] = [
            ("2383", golden.print2383),
            ("3513", golden.print3513)
        ]

        for stage in stages {
            let entry = stage.entry
            let dims = Self.dimensions(entry.inputNegDensityRgb)
            let input = Self.flatten(entry.inputNegDensityRgb)
            let lights = SIMD3<Float>(
                Float(entry.printerLightsRgb[0]),
                Float(entry.printerLightsRgb[1]),
                Float(entry.printerLightsRgb[2])
            )
            let result = try await pipeline.runPrintStage(
                densityRGB: input,
                width: dims.width,
                height: dims.height,
                printStock: entry.printStockCfg,
                printerLights: lights,
                contrast: Float(entry.contrast)
            )
            let densityPSNR = Self.psnr(Self.flatten(entry.outputPrintDensityRgb), result.printDensity)
            let transPSNR = Self.psnr(Self.flatten(entry.outputTransmittanceRgb), result.transmittance)
            #expect(densityPSNR > 45.0, "\(stage.name) print density PSNR \(densityPSNR)")
            #expect(transPSNR > 45.0, "\(stage.name) transmittance PSNR \(transPSNR)")

            let altLights = SIMD3<Float>(
                Float(entry.printerLightsAltRgb[0]),
                Float(entry.printerLightsAltRgb[1]),
                Float(entry.printerLightsAltRgb[2])
            )
            let alt = try await pipeline.runPrintStage(
                densityRGB: input,
                width: dims.width,
                height: dims.height,
                printStock: entry.printStockCfg,
                printerLights: altLights,
                contrast: Float(entry.contrast)
            )
            let altPSNR = Self.psnr(Self.flatten(entry.outputPrintDensityAltRgb), alt.printDensity)
            #expect(altPSNR > 45.0, "\(stage.name) alt printer light PSNR \(altPSNR)")
        }

        // Strictly monotonic tone transfer across a 0..3 negative-density ramp on Kodak 2383.
        let rampWidth = 256
        var ramp = [Float]()
        ramp.reserveCapacity(rampWidth * 3)
        for index in 0..<rampWidth {
            let value = 3.0 * Float(index) / Float(rampWidth - 1)
            ramp.append(contentsOf: [value, value, value])
        }
        let rampResult = try await pipeline.runPrintStage(
            densityRGB: ramp,
            width: rampWidth,
            height: 1,
            printStock: golden.print2383.printStockCfg,
            printerLights: SIMD3<Float>(25, 25, 25),
            contrast: 1.0
        )
        for channel in 0..<3 {
            for index in 1..<rampWidth {
                let previousDensity = rampResult.printDensity[(index - 1) * 3 + channel]
                let currentDensity = rampResult.printDensity[index * 3 + channel]
                let previousTrans = rampResult.transmittance[(index - 1) * 3 + channel]
                let currentTrans = rampResult.transmittance[index * 3 + channel]
                #expect(currentDensity < previousDensity)
                #expect(currentTrans > previousTrans)
            }
        }
    }

    @Test("Print dye fade, viewing conditions, Hunt Oklab, and dye export match golden vectors")
    func printFadeViewingHuntExportParity() async throws {
        let golden = try Self.loadGolden()
        let pipeline = try Self.requirePipeline()

        // Step 12 print dye fade fixture.
        let fade = golden.printFade
        let fadeDims = Self.dimensions(fade.inputPrintDensityRgb)
        let fadeResult = try await pipeline.runPrintFadeStage(
            printDensityRGB: Self.flatten(fade.inputPrintDensityRgb),
            width: fadeDims.width,
            height: fadeDims.height,
            printFade: fade.printFadeCfg
        )
        let fadedDensityPSNR = Self.psnr(Self.flatten(fade.outputPrintDensityRgb), fadeResult.fadedDensity)
        let fadedTransPSNR = Self.psnr(Self.flatten(fade.outputTransmittanceRgb), fadeResult.transmittance)
        #expect(fadedDensityPSNR > 45.0, "Print fade density PSNR \(fadedDensityPSNR)")
        #expect(fadedTransPSNR > 45.0, "Print fade transmittance PSNR \(fadedTransPSNR)")

        // Step 13 viewing fixture.
        let viewing = golden.viewing
        let viewingDims = Self.dimensions(viewing.inputTransmittanceRgb)
        let viewed = try await pipeline.runViewingStage(
            transmittanceRGB: Self.flatten(viewing.inputTransmittanceRgb),
            width: viewingDims.width,
            height: viewingDims.height,
            viewing: viewing.viewingCfg
        )
        let viewingPSNR = Self.psnr(Self.flatten(viewing.outputViewedRgb), viewed)
        #expect(viewingPSNR > 45.0, "Viewing PSNR \(viewingPSNR)")

        // Step 14 Hunt effect in Oklab fixture.
        let hunt = golden.huntOklab
        let huntDims = Self.dimensions(hunt.inputLinearRgb)
        let hunted = try await pipeline.runHuntStage(
            linearRGB: Self.flatten(hunt.inputLinearRgb),
            width: huntDims.width,
            height: huntDims.height,
            perceptual: hunt.perceptualCfg,
            saturation: Float(hunt.saturation)
        )
        let huntPSNR = Self.psnr(Self.flatten(hunt.outputLinearRgb), hunted)
        #expect(huntPSNR > 45.0, "Hunt Oklab PSNR \(huntPSNR)")

        // Step 15 dye matrix + highlight desat + sRGB OETF fixture.
        let dye = golden.dyeExport
        let dyeDims = Self.dimensions(dye.inputLinearRgb)
        let exported = try await pipeline.runExportStage(
            linearRGB: Self.flatten(dye.inputLinearRgb),
            width: dyeDims.width,
            height: dyeDims.height,
            export: dye.exportCfg
        )
        let exportLinearPSNR = Self.psnr(Self.flatten(dye.outputLinearRgb), exported.linearOut)
        let exportDisplayPSNR = Self.psnr(Self.flatten(dye.outputSrgb), exported.displaySRGB)
        #expect(exportLinearPSNR > 45.0, "Dye export linear PSNR \(exportLinearPSNR)")
        #expect(exportDisplayPSNR > 45.0, "Dye export sRGB PSNR \(exportDisplayPSNR)")
    }

    // MARK: - 7. Full deterministic stock renders

    @Test("All four deterministic Film V2 stock renders match golden vectors (PSNR > 45 dB)")
    func allFourStocksDeterministicParity() async throws {
        let golden = try Self.loadGolden()
        let pipeline = try Self.requirePipeline()
        let stocks = FilmStockLoader.loadAll(from: .main)
        #expect(stocks.count == 4)
        #expect(golden.stocksDeterministic.count == 4)

        var renderedDisplays: [String: [Float]] = [:]

        for stock in stocks {
            let entry = try #require(golden.stocksDeterministic[stock.id])
            #expect(entry.stockId == stock.id)
            let dims = Self.dimensions(entry.inputLinearRgb)
            let input = Self.flatten(entry.inputLinearRgb)

            let lights = SIMD3<Float>(
                entry.overrides.printerLights.indices.contains(0) ? Float(entry.overrides.printerLights[0]) : 25,
                entry.overrides.printerLights.indices.contains(1) ? Float(entry.overrides.printerLights[1]) : 25,
                entry.overrides.printerLights.indices.contains(2) ? Float(entry.overrides.printerLights[2]) : 25
            )
            let sceneXY = SIMD2<Float>(
                entry.overrides.sceneIlluminantXy.indices.contains(0) ? Float(entry.overrides.sceneIlluminantXy[0]) : 0.3127,
                entry.overrides.sceneIlluminantXy.indices.contains(1) ? Float(entry.overrides.sceneIlluminantXy[1]) : 0.3290
            )
            let overrides = LabTimingOverrides(
                negativeExposureEV: Float(entry.overrides.negExposureEv),
                printerLightsRGB: lights,
                halationScale: 1.0,
                grainScale: Float(entry.overrides.grainScale),
                grainEnabled: false,
                grainSeed: 7,
                sceneIlluminantXYOverride: sceneXY
            )

            let inputTexture = try pipeline.makeLinearTexture(rgb: input, width: dims.width, height: dims.height)
            let output = try await pipeline.render(
                linearTexture: inputTexture,
                stock: stock,
                metadata: nil,
                overrides: overrides
            )

            let reference = Self.flatten(entry.outputSrgb)
            let rendered = output.displayRGB()
            #expect(rendered.count == reference.count)
            #expect(rendered.allSatisfy { $0.isFinite && $0 >= 0.0 && $0 <= 1.0 })
            let displayPSNR = Self.psnr(reference, rendered)
            #expect(displayPSNR > 45.0, "\(stock.id) display PSNR \(displayPSNR)")

            let linearReference = Self.flatten(entry.linearOutRgb)
            let linearRendered = output.linearRGB()
            #expect(linearRendered.count == linearReference.count)
            let linearPSNR = Self.psnr(linearReference, linearRendered)
            #expect(linearPSNR > 45.0, "\(stock.id) linear PSNR \(linearPSNR)")

            // CAT16 degree derived from the GPU light analysis matches the golden trace.
            let matrix = LabTimingEngine.cat16Matrix(
                sceneXY: sceneXY,
                balanceKelvin: Float(entry.balanceKelvin),
                degreeFactor: Float(entry.cat16DegreeFactor),
                adaptingLuminance: output.analysis.adaptingLuminance
            )
            #expect(abs(Double(matrix.degree) - entry.cat16Degree) < 2e-4)
            #expect(output.analysis.ev100.isFinite)
            #expect(output.timing.printerLightsRGB == lights)
            #expect(output.encodedData == nil) // texture-only renders skip PhotoKit encoding

            renderedDisplays[stock.id] = rendered
        }

        // The four stocks must remain visibly distinct.
        for first in 0..<stocks.count {
            for second in (first + 1)..<stocks.count {
                let a = renderedDisplays[stocks[first].id] ?? []
                let b = renderedDisplays[stocks[second].id] ?? []
                let count = min(a.count, b.count)
                guard count > 0 else {
                    Issue.record("Missing rendered stock output")
                    continue
                }
                var diff = 0.0
                for index in 0..<count {
                    diff += abs(Double(a[index]) - Double(b[index]))
                }
                diff /= Double(count)
                #expect(diff > 0.015, "\(stocks[first].id) vs \(stocks[second].id) mean |Δ| \(diff)")
            }
        }
    }

    // MARK: - 7b. Automatic printer-light reduction (exercises printerLightStats kernels)

    @Test("Automatic printer-light reduction matches the Python reference and feeds the print stage")
    func autoPrinterLightsReductionMatchesPythonReference() async throws {
        let pipeline = try Self.requirePipeline()
        let stock = try Self.stock("vision3_500t_2383")
        let width = 8
        let height = 8
        var rgb = [Float]()
        rgb.reserveCapacity(width * height * 3)
        for _ in 0..<(width * height) {
            rgb.append(contentsOf: [0.25, 0.12, 0.06])
        }
        let sceneXY = SIMD2<Float>(0.3127, 0.3290)
        let autoOverrides = LabTimingOverrides(
            negativeExposureEV: 0.0,
            printerLightsRGB: nil,
            halationScale: 1.0,
            grainScale: 0.0,
            grainEnabled: false,
            grainSeed: 0,
            sceneIlluminantXYOverride: sceneXY
        )
        // Python ref_film_v2.render_film_v2 on this uniform RGB patch (500T, grain off, EV 0, D65)
        // computes auto printer lights [26, 25, 24] from the faded negative-density means.
        let autoTexture = try pipeline.makeLinearTexture(rgb: rgb, width: width, height: height)
        let autoOutput = try await pipeline.render(
            linearTexture: autoTexture,
            stock: stock,
            metadata: nil,
            overrides: autoOverrides
        )
        let lights = autoOutput.timing.printerLightsRGB
        #expect(lights == SIMD3<Float>(26, 25, 24), "auto printer lights \(lights)")
        #expect(lights.x >= 0 && lights.x <= 50 && lights.y >= 0 && lights.y <= 50 && lights.z >= 0 && lights.z <= 50)

        let manualOverrides = LabTimingOverrides(
            negativeExposureEV: 0.0,
            printerLightsRGB: lights,
            halationScale: 1.0,
            grainScale: 0.0,
            grainEnabled: false,
            grainSeed: 0,
            sceneIlluminantXYOverride: sceneXY
        )
        let manualTexture = try pipeline.makeLinearTexture(rgb: rgb, width: width, height: height)
        let manualOutput = try await pipeline.render(
            linearTexture: manualTexture,
            stock: stock,
            metadata: nil,
            overrides: manualOverrides
        )
        let equivalencePSNR = Self.psnr(autoOutput.displayRGB(), manualOutput.displayRGB())
        #expect(equivalencePSNR > 90.0, "Auto vs manual printer-light PSNR \(equivalencePSNR)")
    }

    // MARK: - 8. Physical film grain (Step 9)

    @Test("Physical film grain scales as sqrt(D) in negative density and peaks in print midtones")
    func physicalGrainScalingAndMidtonePeak() async throws {
        let pipeline = try Self.requirePipeline()
        let stock = try Self.stock("vision3_500t_2383")

        // --- Negative density space: sigma_c = grainSigma_c * grainScale * sqrt(max(D_c, dMin))
        let patchWidth = 96
        let patchHeight = 96
        let testDensities: [Float] = [0.5, 1.25, 2.0]

        for channel in 0..<3 {
            var measured: [Double] = []
            for densityValue in testDensities {
                var base = [Float](repeating: 0.05, count: patchWidth * patchHeight * 3)
                for pixel in 0..<(patchWidth * patchHeight) {
                    base[pixel * 3 + channel] = densityValue
                }
                let noisy = try await pipeline.runGrainStage(
                    densityRGB: base,
                    width: patchWidth,
                    height: patchHeight,
                    grain: stock.grain,
                    seed: UInt32(101 + channel),
                    grainScale: 1.0
                )
                var delta = [Float](repeating: 0, count: patchWidth * patchHeight)
                for pixel in 0..<(patchWidth * patchHeight) {
                    delta[pixel] = noisy[pixel * 3 + channel] - base[pixel * 3 + channel]
                }
                let std = Self.standardDeviation(delta)
                measured.append(std)
                let expected = stock.grain.sigmaRGB[channel] * sqrt(Double(densityValue))
                #expect(
                    abs(std - expected) / expected < 0.06,
                    "channel \(channel) D=\(densityValue): measured \(std) expected \(expected)"
                )
            }
            let ratio = measured[1] / max(measured[0], 1e-9)
            let expectedRatio = sqrt(1.25 / 0.5)
            #expect(abs(ratio - expectedRatio) < 0.08, "channel \(channel) sqrt(D) ratio \(ratio)")
        }

        // Determinism, seed sensitivity, and grain-scale gate.
        let uniform = [Float](repeating: 1.2, count: 24 * 24 * 3)
        let grainA = try await pipeline.runGrainStage(
            densityRGB: uniform, width: 24, height: 24, grain: stock.grain, seed: 42, grainScale: 1.0
        )
        let grainB = try await pipeline.runGrainStage(
            densityRGB: uniform, width: 24, height: 24, grain: stock.grain, seed: 42, grainScale: 1.0
        )
        let grainC = try await pipeline.runGrainStage(
            densityRGB: uniform, width: 24, height: 24, grain: stock.grain, seed: 43, grainScale: 1.0
        )
        let grainOff = try await pipeline.runGrainStage(
            densityRGB: uniform, width: 24, height: 24, grain: stock.grain, seed: 42, grainScale: 0.0
        )
        #expect(grainA == grainB)
        #expect(grainA != grainC)
        #expect(grainOff == uniform)

        // --- Post-print visible grain peaks in midtones vs deep toe / shoulder -------------
        let size = 96
        let sceneXY = SIMD2<Float>(0.3127, 0.3290)
        let baseOverrides = LabTimingOverrides(
            negativeExposureEV: 0.0,
            printerLightsRGB: SIMD3<Float>(25, 25, 25),
            halationScale: 1.0,
            grainScale: 0.0,
            grainEnabled: false,
            grainSeed: 11,
            sceneIlluminantXYOverride: sceneXY
        )

        func displayGrainStandardDeviation(ev: Double) async throws -> Double {
            let value = Float(0.18 * pow(2.0, ev))
            let rgb = [Float](repeating: value, count: size * size * 3)

            var grainOffOverrides = baseOverrides
            grainOffOverrides.grainEnabled = false
            grainOffOverrides.grainScale = 0.0
            let cleanTexture = try pipeline.makeLinearTexture(rgb: rgb, width: size, height: size)
            let clean = try await pipeline.render(
                linearTexture: cleanTexture,
                stock: stock,
                metadata: nil,
                overrides: grainOffOverrides
            )

            var grainOnOverrides = baseOverrides
            grainOnOverrides.grainEnabled = true
            grainOnOverrides.grainScale = 1.0
            grainOnOverrides.grainSeed = 11
            let grainyTexture = try pipeline.makeLinearTexture(rgb: rgb, width: size, height: size)
            let grainy = try await pipeline.render(
                linearTexture: grainyTexture,
                stock: stock,
                metadata: nil,
                overrides: grainOnOverrides
            )

            let cleanLuma = Self.lumaRec709(clean.displayRGB())
            let grainyLuma = Self.lumaRec709(grainy.displayRGB())
            guard cleanLuma.count == grainyLuma.count, !cleanLuma.isEmpty else { return 0 }
            var difference = [Float](repeating: 0, count: cleanLuma.count)
            for index in cleanLuma.indices {
                difference[index] = grainyLuma[index] - cleanLuma[index]
            }
            return Self.standardDeviation(difference)
        }

        let toe = try await displayGrainStandardDeviation(ev: -4.0)
        let mid = try await displayGrainStandardDeviation(ev: 0.0)
        let shoulder = try await displayGrainStandardDeviation(ev: 5.0)
        #expect(toe < 0.001, "toe grain std \(toe)")
        #expect(mid > 0.006, "midtone grain std \(mid)")
        #expect(mid > 2.5 * shoulder, "mid \(mid) vs shoulder \(shoulder)")
        #expect(shoulder > 0.0008, "shoulder grain std \(shoulder)")
        #expect(mid > 3.0 * toe, "mid \(mid) vs toe \(toe)")
    }

    // MARK: - 9. PhotoKit EXIF encoder round-trip

    @Test("PhotoKitSaver encodes valid HEIC/JPEG with round-tripping custom cinema EXIF")
    func photoKitEXIFEncoderRoundTrip() async throws {
        let width = 16
        let height = 16
        var rgb = [Float](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 3
                rgb[offset] = Float(x) / Float(width - 1)
                rgb[offset + 1] = Float(y) / Float(height - 1)
                rgb[offset + 2] = 0.25
            }
        }
        let image = try PhotoKitSaver.makeSRGBImage(fromRGB: rgb, width: width, height: height)
        let metadata = CaptureMetadata(
            lensID: "hc_80_f28",
            lensEngraving: "HC 80mm F2.8",
            exifFocalLength35mm: 51.0,
            hardwareZoomFactor: 4.25,
            aperture: 2.8,
            shutterSeconds: 1.0 / 125.0,
            iso: 100,
            ev100: 12.6,
            focusMode: .auto,
            focusDistanceMeters: 2.4,
            whiteBalanceKelvin: 5500.0,
            whiteBalanceTint: 0.0,
            timestamp: Date(timeIntervalSince1970: 1_735_000_000)
        )
        let filmTag = FilmExifTag(
            lensId: "hc_80_f28",
            filmStockId: "vision3_500t_2383",
            printStock: "Kodak 2383",
            printerLightsRGB: [25, 25, 25],
            pipeline: "FilmV2"
        )

        // 1) Existing CGImage → HEIC (JPEG fallback) with EXIF.
        let encodedFromImage = try PhotoKitSaver.encodeImageWithMetadata(
            image,
            metadata: metadata,
            filmTag: filmTag
        )
        #expect(!encodedFromImage.isEmpty)
        try Self.verifyEXIF(in: encodedFromImage, metadata: metadata, filmTag: filmTag)

        // 2) Display float path (16-bit source for 10-bit HEIC with 8-bit HEIC / JPEG fallback).
        let encodedFromFloats = try PhotoKitSaver.encodeImageWithMetadata(
            displayRGB: rgb,
            width: width,
            height: height,
            metadata: metadata,
            filmTag: filmTag
        )
        #expect(!encodedFromFloats.isEmpty)
        try Self.verifyEXIF(in: encodedFromFloats, metadata: metadata, filmTag: filmTag)
        let source = try #require(CGImageSourceCreateWithData(encodedFromFloats as CFData, nil))
        #expect(CGImageSourceGetCount(source) == 1)
        let decodedImage = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(decodedImage.width == width)
        #expect(decodedImage.height == height)
    }

    private static func verifyEXIF(
        in data: Data,
        metadata: CaptureMetadata,
        filmTag: FilmExifTag
    ) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw EXIFTestError.missingSource
        }
        var type = ""
        if let typeRef = CGImageSourceGetType(source) {
            type = typeRef as String
        }
        #expect(type == "public.heic" || type == "public.heif" || type == "public.jpeg")
        guard let propertiesRef = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) else {
            throw EXIFTestError.missingProperties
        }
        let properties = propertiesRef as NSDictionary
        guard let exif = properties.object(forKey: kCGImagePropertyExifDictionary as String) as? NSDictionary else {
            throw EXIFTestError.missingExif
        }
        guard let tiff = properties.object(forKey: kCGImagePropertyTIFFDictionary as String) as? NSDictionary else {
            throw EXIFTestError.missingTIFF
        }

        #expect((exif.object(forKey: kCGImagePropertyExifLensModel as String) as? String) == metadata.lensEngraving)
        let focal = (exif.object(forKey: kCGImagePropertyExifFocalLenIn35mmFilm as String) as? NSNumber)?.doubleValue
        #expect(focal != nil && abs((focal ?? 0) - metadata.exifFocalLength35mm) < 1e-6)
        let fNumber = (exif.object(forKey: kCGImagePropertyExifFNumber as String) as? NSNumber)?.doubleValue
        #expect(fNumber != nil && abs((fNumber ?? 0) - metadata.aperture) < 1e-4)
        let exposureTime = (exif.object(forKey: kCGImagePropertyExifExposureTime as String) as? NSNumber)?.doubleValue
        #expect(exposureTime != nil && abs((exposureTime ?? 0) - metadata.shutterSeconds) < 1e-6)

        let isoRaw = exif.object(forKey: kCGImagePropertyExifISOSpeedRatings as String)
        if let isoValues = isoRaw as? [NSNumber] {
            #expect(isoValues.first?.intValue == Int(metadata.iso.rounded()))
        } else if let isoValue = isoRaw as? NSNumber {
            #expect(isoValue.intValue == Int(metadata.iso.rounded()))
        } else {
            Issue.record("Missing ExifISOSpeedRatings")
        }

        let comment: String
        if let text = exif.object(forKey: kCGImagePropertyExifUserComment as String) as? String {
            comment = text
        } else if let commentData = exif.object(forKey: kCGImagePropertyExifUserComment as String) as? Data,
                  let text = String(data: commentData, encoding: .utf8) {
            comment = text
        } else {
            throw EXIFTestError.missingUserComment
        }
        let jsonText: String
        if let braceStart = comment.firstIndex(of: "{"),
           let braceEnd = comment.lastIndex(of: "}"),
           braceStart <= braceEnd {
            jsonText = String(comment[braceStart...braceEnd])
        } else {
            jsonText = comment
        }
        let decodedTag = try JSONDecoder().decode(FilmExifTag.self, from: Data(jsonText.utf8))
        #expect(decodedTag == filmTag)
        #expect(decodedTag.lensId == "hc_80_f28")
        #expect(decodedTag.filmStockId == "vision3_500t_2383")
        #expect(decodedTag.printStock == "Kodak 2383")
        #expect(decodedTag.pipeline == "FilmV2")
        #expect((tiff.object(forKey: kCGImagePropertyTIFFSoftware as String) as? String) == "CineGlass")
    }
}
