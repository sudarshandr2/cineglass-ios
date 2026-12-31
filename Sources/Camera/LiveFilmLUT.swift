import CoreGraphics
import Foundation
import ImageIO
import Metal
import simd
import UniformTypeIdentifiers

/// 33×33×33 3D LUT payload baked on the CPU from the real Film V2 stock math and stored as
/// interleaved IEEE-754 half-float RGBA texels (`x = red` fastest, then green, then blue).
struct LiveFilmLUTData: Sendable, Equatable {
    static let defaultDimension = 33
    let dimension: Int
    /// Length = `dimension³ × 4` half-float bit patterns.
    let halfBits: [UInt16]
}

/// Pure Swift CPU baker for the 60 fps live-viewfinder film look.
///
/// For each of the `33³` input display-sRGB lattice points it runs the same physical chain as
/// `FilmPipeline`:
/// 1. exact inverse sRGB EOTF → linear sRGB,
/// 2. Rec.709 luminance mixing for monochrome stocks (B&W silver response),
/// 3. CAT16 chromatic adaptation to the stock balance illuminant,
/// 4. sensor clip neutralization + virtual exposure / rational highlight headroom,
/// 5. halation excess (local highlight approximation of the blur integral),
/// 6. logistic H&D negative curves (γ, Dmin/Dmax, per-layer speed),
/// 7. density-dependent DIR coupler interlayer matrix,
/// 8. optional negative fade (base+fog lift + shoulder softening),
/// 9. positive print curve (Kodak 2383 / Fuji 3513) + Film Lab printer lights RGB / contrast,
/// 10. optional cyan-first print dye fade, transmittance `10^-D`,
/// 11. surround gamma + black-point tightening,
/// 12. Oklab Hunt dark-chroma attenuation × manual saturation (0 for B&W),
/// 13. calibrated dye matrix, highlight chroma roll-off, clamp + sRGB OETF.
///
/// Live film grain and spatial halation bloom remain lightweight per-frame GPU passes; the LUT
/// carries the colour response of all 23 stocks with zero per-frame CPU work.
actor LiveFilmLUTBaker {
    static let shared = LiveFilmLUTBaker()

    private var cache: [LiveFilmLUTKey: LiveFilmLUTData] = [:]

    nonisolated static func identityData(dimension: Int = LiveFilmLUTData.defaultDimension) -> LiveFilmLUTData {
        let n = max(dimension, 2)
        var bits = [UInt16]()
        bits.reserveCapacity(n * n * n * 4)
        let one = Float16(1.0).bitPattern
        let scale = Float(n - 1)
        for b in 0..<n {
            let bv = Float(b) / scale
            for g in 0..<n {
                let gv = Float(g) / scale
                for r in 0..<n {
                    let rv = Float(r) / scale
                    bits.append(Float16(rv).bitPattern)
                    bits.append(Float16(gv).bitPattern)
                    bits.append(Float16(bv).bitPattern)
                    bits.append(one)
                }
            }
        }
        return LiveFilmLUTData(dimension: n, halfBits: bits)
    }

    nonisolated static func bakeSync(
        stock: FilmStockProfile,
        overrides: LabTimingOverrides = LabTimingOverrides(),
        dimension: Int = LiveFilmLUTData.defaultDimension
    ) -> LiveFilmLUTData {
        let n = max(dimension, 2)
        let scale = Float(n - 1)
        let one = Float16(1.0).bitPattern
        var bits = [UInt16]()
        bits.reserveCapacity(n * n * n * 4)

        let sceneXY = LabTimingEngine.cctToXY(5500.0)
        let cat16 = LabTimingEngine.cat16Matrix(
            sceneXY: SIMD2<Float>(Float(sceneXY.x), Float(sceneXY.y)),
            balanceKelvin: Float(stock.resolvedColorBalanceKelvin),
            degreeFactor: Float(stock.cat16DegreeFactor),
            adaptingLuminance: 100.0
        )
        let sensor = stock.sensor
        let clipLevel = Float(sensor.clipLevel)
        let neutralStrength = Float(sensor.neutralizeStrength)
        let headroom = max(Float(sensor.clipExtensionHeadroom), 1e-6)

        let halation = stock.halation
        let halThreshold = Float(halation.threshold)
        let halStrength = max(Float(halation.strength) * max(overrides.halationScale, 0), 0)
        let halTint = vec3(halation.tintRGB)

        let negative = stock.negativeCurve
        let negGamma = vec3(negative.gammaRGB)
        let negDMin = vec3(negative.dMinRGB)
        let negDMax = vec3(negative.dMaxRGB)
        let negDelta = simdMax(negDMax - negDMin, SIMD3<Float>(repeating: 1e-9))
        let logMid = Float(log10(0.18))
        let logERef = logMid + vec3(negative.layerSpeedLogE)

        let dir = stock.dirCoupler
        let dirRow0 = matrixRow(dir.interlayerMatrix3x3, 0)
        let dirRow1 = matrixRow(dir.interlayerMatrix3x3, 1)
        let dirRow2 = matrixRow(dir.interlayerMatrix3x3, 2)
        let dirModulation = Float(dir.densityModulation)
        let meanDMin = (negDMin.x + negDMin.y + negDMin.z) / 3.0
        let meanDelta = max((negDelta.x + negDelta.y + negDelta.z) / 3.0, 1e-9)

        let negativeFade = stock.negativeFade
        let negFadeEnabled = overrides.negativeFadeOverride ?? negativeFade.enabled
        let negFogLift = vec3(negativeFade.baseFogLiftRGB)
        let negShoulder = Float(negativeFade.shoulderSoften)
        let negKnee = Float(negativeFade.shoulderKnee)

        let print = stock.printStock
        let printGamma = vec3(print.gammaRGB)
        let printDMin = vec3(print.dMinRGB)
        let printDMax = vec3(print.dMaxRGB)
        let printDelta = simdMax(printDMax - printDMin, SIMD3<Float>(repeating: 1e-9))
        let printMid = vec3(print.midDensityRGB)
        let printStep = Float(print.printerLightStepLogE)
        let lights: SIMD3<Float> = {
            if let override = overrides.printerLightsRGB {
                return SIMD3<Float>(
                    clamp(override.x, 0, 50),
                    clamp(override.y, 0, 50),
                    clamp(override.z, 0, 50)
                )
            }
            return vec3(print.defaultPrinterLightsRGB, fallback: 25.0)
        }()
        let printContrast = max(overrides.printContrast ?? Float(stock.timing.printContrast), 0.05)

        let printFade = stock.printFade
        let printFadeEnabled = overrides.printFadeOverride ?? printFade.enabled
        let printAtten = vec3(printFade.dyeAttenuationCMY)
        let printLift = vec3(printFade.densityLiftRGB)

        let viewing = stock.viewing
        let surroundGamma = max(Float(viewing.surroundGamma), 1e-3)
        let blackTighten = clamp(Float(viewing.blackTighten), 0, 0.95)

        let perceptual = stock.perceptual
        let huntStrength = Float(perceptual.huntDarkDesatStrength)
        let huntKnee = max(Float(perceptual.huntLumaKnee), 1e-4)
        let effectiveSaturation: Float = {
            // Match Film V2 LabTimingEngine.resolveTiming: manual saturation override else
            // stock.timing.printSaturation. B&W silver stocks use Rec.709 luminance weights and
            // zero chroma (stage 9B B&W luminance weights).
            if stock.isMonochrome { return 0 }
            return max(overrides.saturation ?? Float(stock.timing.printSaturation), 0)
        }()

        let export = stock.export
        let dyeRow0 = matrixRow(export.dyeMatrix3x3, 0)
        let dyeRow1 = matrixRow(export.dyeMatrix3x3, 1)
        let dyeRow2 = matrixRow(export.dyeMatrix3x3, 2)
        let desatStart = Float(export.highlightDesatStart)
        let desatStrength = Float(export.highlightDesatStrength)

        let deltaEV = min(max(overrides.negativeExposureEV ?? 0.0, -2.5), 2.5)
        let exposureScale = exp2(deltaEV)

        for b in 0..<n {
            let bv = Float(b) / scale
            for g in 0..<n {
                let gv = Float(g) / scale
                for r in 0..<n {
                    let rv = Float(r) / scale
                    let displayIn = SIMD3<Float>(rv, gv, bv)
                    let output = Self.develop(
                        displayIn: displayIn,
                        isMonochrome: stock.isMonochrome,
                        cat16: cat16,
                        clipLevel: clipLevel,
                        neutralStrength: neutralStrength,
                        headroom: headroom,
                        exposureScale: exposureScale,
                        halThreshold: halThreshold,
                        halStrength: halStrength,
                        halTint: halTint,
                        negGamma: negGamma,
                        negDMin: negDMin,
                        negDelta: negDelta,
                        logERef: logERef,
                        dirRow0: dirRow0,
                        dirRow1: dirRow1,
                        dirRow2: dirRow2,
                        dirModulation: dirModulation,
                        meanDMin: meanDMin,
                        meanDelta: meanDelta,
                        negFadeEnabled: negFadeEnabled,
                        negFogLift: negFogLift,
                        negShoulder: negShoulder,
                        negKnee: negKnee,
                        printGamma: printGamma,
                        printDMin: printDMin,
                        printDelta: printDelta,
                        printMid: printMid,
                        printStep: printStep,
                        lights: lights,
                        printContrast: printContrast,
                        printFadeEnabled: printFadeEnabled,
                        printAtten: printAtten,
                        printLift: printLift,
                        surroundGamma: surroundGamma,
                        blackTighten: blackTighten,
                        huntStrength: huntStrength,
                        huntKnee: huntKnee,
                        saturation: effectiveSaturation,
                        dyeRow0: dyeRow0,
                        dyeRow1: dyeRow1,
                        dyeRow2: dyeRow2,
                        desatStart: desatStart,
                        desatStrength: desatStrength
                    )
                    bits.append(Float16(clamp(output.x, 0, 1)).bitPattern)
                    bits.append(Float16(clamp(output.y, 0, 1)).bitPattern)
                    bits.append(Float16(clamp(output.z, 0, 1)).bitPattern)
                    bits.append(one)
                }
            }
        }
        return LiveFilmLUTData(dimension: n, halfBits: bits)
    }

    func bake(
        stock: FilmStockProfile,
        overrides: LabTimingOverrides = LabTimingOverrides(),
        dimension: Int = LiveFilmLUTData.defaultDimension
    ) -> LiveFilmLUTData {
        let key = LiveFilmLUTKey(stock: stock, overrides: overrides, dimension: dimension)
        if let cached = cache[key] {
            return cached
        }
        let data = Self.bakeSync(stock: stock, overrides: overrides, dimension: dimension)
        if cache.count > 6 {
            cache.removeAll(keepingCapacity: true)
        }
        cache[key] = data
        return data
    }

    // MARK: - Per-lattice-point film math

    private static func develop(
        displayIn: SIMD3<Float>,
        isMonochrome: Bool,
        cat16: CAT16MatrixResult,
        clipLevel: Float,
        neutralStrength: Float,
        headroom: Float,
        exposureScale: Float,
        halThreshold: Float,
        halStrength: Float,
        halTint: SIMD3<Float>,
        negGamma: SIMD3<Float>,
        negDMin: SIMD3<Float>,
        negDelta: SIMD3<Float>,
        logERef: SIMD3<Float>,
        dirRow0: SIMD4<Float>,
        dirRow1: SIMD4<Float>,
        dirRow2: SIMD4<Float>,
        dirModulation: Float,
        meanDMin: Float,
        meanDelta: Float,
        negFadeEnabled: Bool,
        negFogLift: SIMD3<Float>,
        negShoulder: Float,
        negKnee: Float,
        printGamma: SIMD3<Float>,
        printDMin: SIMD3<Float>,
        printDelta: SIMD3<Float>,
        printMid: SIMD3<Float>,
        printStep: Float,
        lights: SIMD3<Float>,
        printContrast: Float,
        printFadeEnabled: Bool,
        printAtten: SIMD3<Float>,
        printLift: SIMD3<Float>,
        surroundGamma: Float,
        blackTighten: Float,
        huntStrength: Float,
        huntKnee: Float,
        saturation: Float,
        dyeRow0: SIMD4<Float>,
        dyeRow1: SIMD4<Float>,
        dyeRow2: SIMD4<Float>,
        desatStart: Float,
        desatStrength: Float
    ) -> SIMD3<Float> {
        var linear = SIMD3<Float>(srgbEOTF(displayIn.x), srgbEOTF(displayIn.y), srgbEOTF(displayIn.z))
        if isMonochrome {
            let y = 0.2126 * linear.x + 0.7152 * linear.y + 0.0722 * linear.z
            linear = SIMD3<Float>(repeating: y)
        }

        // Step 4: CAT16 chromatic adaptation (stock-specific balance illuminant).
        let catAdapted = SIMD3<Float>(
            cat16.row0.x * linear.x + cat16.row0.y * linear.y + cat16.row0.z * linear.z,
            cat16.row1.x * linear.x + cat16.row1.y * linear.y + cat16.row1.z * linear.z,
            cat16.row2.x * linear.x + cat16.row2.y * linear.y + cat16.row2.z * linear.z
        )

        // Step 4b: sensor clip neutralization.
        let m = max(catAdapted.x, max(catAdapted.y, catAdapted.z))
        let excess = max(m - clipLevel, 0)
        let amount = clamp(excess / max(clipLevel, 1e-6), 0, 1) * neutralStrength
        var exposed = catAdapted + (SIMD3<Float>(repeating: m) - catAdapted) * amount
        exposed = simdMax(exposed, SIMD3<Float>.zero) * exposureScale
        exposed = SIMD3<Float>(
            extendSensorClip(exposed.x, clip: clipLevel, headroom: headroom),
            extendSensorClip(exposed.y, clip: clipLevel, headroom: headroom),
            extendSensorClip(exposed.z, clip: clipLevel, headroom: headroom)
        )

        // Step 6: local highlight excess (flat-region halation integral approximation).
        if halStrength > 0 {
            let rgbExcess = simdMax(exposed - SIMD3<Float>(repeating: halThreshold), SIMD3<Float>.zero)
            let luma = 0.2126 * rgbExcess.x + 0.7152 * rgbExcess.y + 0.0722 * rgbExcess.z
            if luma > 0 {
                exposed += SIMD3<Float>(repeating: halStrength * luma) * halTint
            }
        }

        // Step 7: logistic negative H&D curves.
        let logE = SIMD3<Float>(
            log10(max(exposed.x, 1e-8)),
            log10(max(exposed.y, 1e-8)),
            log10(max(exposed.z, 1e-8))
        )
        let kNeg = 4.0 * negGamma / negDelta
        let zNeg = clamp(-kNeg * (logE - logERef), -60, 60)
        let yNeg = SIMD3<Float>(1 / (1 + exp(zNeg.x)), 1 / (1 + exp(zNeg.y)), 1 / (1 + exp(zNeg.z)))
        var density = negDMin + negDelta * yNeg

        // Step 8: DIR coupler interlayer coupling (no spatial adjacency term in a 3D LUT).
        if abs(dirModulation) > 1e-6 {
            let meanD = (density.x + density.y + density.z) / 3.0
            let t = clamp((meanD - meanDMin) / meanDelta, 0, 1)
            let coupled = SIMD3<Float>(
                dirRow0.x * density.x + dirRow0.y * density.y + dirRow0.z * density.z,
                dirRow1.x * density.x + dirRow1.y * density.y + dirRow1.z * density.z,
                dirRow2.x * density.x + dirRow2.y * density.y + dirRow2.z * density.z
            )
            density += dirModulation * t * coupled
        }
        density = clamp(density, 0.02, 4.0)

        // Step 10: optional negative fade.
        if negFadeEnabled {
            density += negFogLift
            density = SIMD3<Float>(
                fadeShoulder(density.x, knee: negKnee, shoulder: negShoulder),
                fadeShoulder(density.y, knee: negKnee, shoulder: negShoulder),
                fadeShoulder(density.z, knee: negKnee, shoulder: negShoulder)
            )
            density = clamp(density, 0, 4)
        }

        // Step 11: print curve + Film Lab printer lights / contrast.
        let u = density - printMid - (lights - SIMD3<Float>(repeating: 25)) * printStep
        let kPrint = 4.0 * printGamma * printContrast / printDelta
        let zPrint = clamp(kPrint * u, -60, 60)
        let sig = SIMD3<Float>(1 / (1 + exp(zPrint.x)), 1 / (1 + exp(zPrint.y)), 1 / (1 + exp(zPrint.z)))
        var printDensity = printDMin + printDelta * sig

        // Step 12: print dye fade + transmittance.
        if printFadeEnabled {
            let stain = printLift * clamp(printDensity / 0.6, 0, 1)
            printDensity = simdMax(printDensity * (1 - printAtten) + stain, SIMD3<Float>.zero)
        }
        var transmittance = simdMax(printDensity * -Float(log2(10.0)), SIMD3<Float>(repeating: -80))
        transmittance = SIMD3<Float>(exp2(transmittance.x), exp2(transmittance.y), exp2(transmittance.z))
        transmittance = simdMax(transmittance, SIMD3<Float>.zero)

        // Step 13: viewing gamma + black-point tightening (projection flare ≈ local value).
        var viewed = SIMD3<Float>(
            pow(max(transmittance.x, 0), surroundGamma),
            pow(max(transmittance.y, 0), surroundGamma),
            pow(max(transmittance.z, 0), surroundGamma)
        )
        if blackTighten > 0 {
            let denom = max(1 - blackTighten, 1e-6)
            viewed = simdMax(viewed - SIMD3<Float>(repeating: blackTighten), SIMD3<Float>.zero) / denom
        }

        // Step 14: Oklab Hunt attenuation × saturation (0 → exact Rec.709 monochrome).
        let lab = linearToOklab(viewed)
        let tHunt = clamp(lab.x / huntKnee, 0, 1)
        let ease = tHunt * tHunt * (3 - 2 * tHunt)
        let attenuation = (1 - huntStrength * (1 - ease)) * saturation
        let labOut = SIMD3<Float>(lab.x, lab.y * attenuation, lab.z * attenuation)
        var linearOut = oklabToLinear(labOut)

        // Step 15: dye matrix, highlight chroma roll-off, clamp, sRGB OETF.
        linearOut = SIMD3<Float>(
            dyeRow0.x * max(linearOut.x, 0) + dyeRow0.y * max(linearOut.y, 0) + dyeRow0.z * max(linearOut.z, 0),
            dyeRow1.x * max(linearOut.x, 0) + dyeRow1.y * max(linearOut.y, 0) + dyeRow1.z * max(linearOut.z, 0),
            dyeRow2.x * max(linearOut.x, 0) + dyeRow2.y * max(linearOut.y, 0) + dyeRow2.z * max(linearOut.z, 0)
        )
        linearOut = simdMax(linearOut, SIMD3<Float>.zero)
        if desatStrength > 0 {
            let y = max(0.2126 * linearOut.x + 0.7152 * linearOut.y + 0.0722 * linearOut.z, 0)
            let t = smoothstep(desatStart, 1, y)
            let amount = t * desatStrength
            let target = clamp(y, 0, 1)
            linearOut += (SIMD3<Float>(repeating: target) - linearOut) * amount
        }
        linearOut = clamp(linearOut, 0, 1)
        return SIMD3<Float>(
            srgbOETF(linearOut.x),
            srgbOETF(linearOut.y),
            srgbOETF(linearOut.z)
        )
    }

    // MARK: - Math helpers

    private static func srgbEOTF(_ encoded: Float) -> Float {
        let c = clamp(encoded, 0, 1)
        if c <= 0.04045 { return c / 12.92 }
        return Float(pow(Double((c + 0.055) / 1.055), 2.4))
    }

    private static func srgbOETF(_ linear: Float) -> Float {
        let c = clamp(linear, 0, 1)
        if c <= 0.0031308 { return 12.92 * c }
        return Float(1.055 * pow(Double(c), 1.0 / 2.4) - 0.055)
    }

    private static func extendSensorClip(_ x: Float, clip: Float, headroom: Float) -> Float {
        guard x > clip else { return max(x, 0) }
        let over = x - clip
        return clip + headroom * over / (headroom + over)
    }

    private static func fadeShoulder(_ value: Float, knee: Float, shoulder: Float) -> Float {
        guard shoulder > 0, value > knee else { return value }
        let over = value - knee
        return knee + over / (1 + shoulder * over)
    }

    private static func linearToOklab(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        let c = simdMax(rgb, SIMD3<Float>.zero)
        let lms = SIMD3<Float>(
            0.4122214708 * c.x + 0.5363325363 * c.y + 0.0514459929 * c.z,
            0.2119034982 * c.x + 0.6806995451 * c.y + 0.1073969566 * c.z,
            0.0883024619 * c.x + 0.2817188376 * c.y + 0.6299787005 * c.z
        )
        let cbrt = SIMD3<Float>(cbrtF(max(lms.x, 0)), cbrtF(max(lms.y, 0)), cbrtF(max(lms.z, 0)))
        return SIMD3<Float>(
            0.2104542553 * cbrt.x + 0.7936177850 * cbrt.y - 0.0040720468 * cbrt.z,
            1.9779984951 * cbrt.x - 2.4285922050 * cbrt.y + 0.4505937099 * cbrt.z,
            0.0259040371 * cbrt.x + 0.7827717662 * cbrt.y - 0.8086757660 * cbrt.z
        )
    }

    private static func oklabToLinear(_ lab: SIMD3<Float>) -> SIMD3<Float> {
        let lmsCbrt = SIMD3<Float>(
            0.999999998451 * lab.x + 0.396337792174 * lab.y + 0.215803758061 * lab.z,
            1.000000008882 * lab.x - 0.105561342324 * lab.y - 0.063854174772 * lab.z,
            1.000000054672 * lab.x - 0.089484182095 * lab.y - 1.291485537864 * lab.z
        )
        let lms = SIMD3<Float>(lmsCbrt.x * lmsCbrt.x * lmsCbrt.x, lmsCbrt.y * lmsCbrt.y * lmsCbrt.y, lmsCbrt.z * lmsCbrt.z * lmsCbrt.z)
        return SIMD3<Float>(
            4.076741661348 * lms.x - 3.307711590408 * lms.y + 0.230969928729 * lms.z,
            -1.268438004092 * lms.x + 2.609757400663 * lms.y - 0.341319396310 * lms.z,
            -0.004196086542 * lms.x - 0.703418614459 * lms.y + 1.707614700931 * lms.z
        )
    }

    private static func cbrtF(_ value: Float) -> Float {
        value <= 0 ? 0 : Float(pow(Double(value), 1.0 / 3.0))
    }

    private static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        guard edge1 > edge0 else { return x >= edge0 ? 1 : 0 }
        let t = clamp((x - edge0) / (edge1 - edge0), 0, 1)
        return t * t * (3 - 2 * t)
    }

    private static func clamp(_ value: Float, _ lower: Float, _ upper: Float) -> Float {
        guard value.isFinite else { return lower }
        return min(max(value, lower), upper)
    }

    private static func clamp(_ value: SIMD3<Float>, _ lower: Float, _ upper: Float) -> SIMD3<Float> {
        SIMD3<Float>(clamp(value.x, lower, upper), clamp(value.y, lower, upper), clamp(value.z, lower, upper))
    }

    private static func simdMax(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(Swift.max(a.x, b.x), Swift.max(a.y, b.y), Swift.max(a.z, b.z))
    }

    private static func simdMax(_ a: SIMD3<Float>, _ b: Float) -> SIMD3<Float> {
        SIMD3<Float>(Swift.max(a.x, b), Swift.max(a.y, b), Swift.max(a.z, b))
    }

    private static func vec3(_ values: [Double], fallback: Float = 0) -> SIMD3<Float> {
        SIMD3<Float>(
            Float(values.indices.contains(0) ? values[0] : Double(fallback)),
            Float(values.indices.contains(1) ? values[1] : Double(fallback)),
            Float(values.indices.contains(2) ? values[2] : Double(fallback))
        )
    }

    private static func matrixRow(_ rows: [[Double]], _ index: Int) -> SIMD4<Float> {
        guard rows.indices.contains(index) else { return SIMD4<Float>(repeating: 0) }
        let row = rows[index]
        return SIMD4<Float>(
            Float(row.indices.contains(0) ? row[0] : 0),
            Float(row.indices.contains(1) ? row[1] : 0),
            Float(row.indices.contains(2) ? row[2] : 0),
            0
        )
    }
}

/// Inputs that determine one baked live film LUT. Only stock ID + Film Lab look parameters
/// trigger an async re-bake in the viewfinder coordinator.
struct LiveFilmLUTKey: Hashable, Sendable {
    let stockID: String
    let printerR: Int
    let printerG: Int
    let printerB: Int
    let negativeExposure: Int
    let printContrast: Int
    let saturation: Int
    let halationScale: Int
    let negativeFade: Bool
    let printFade: Bool
    let dimension: Int

    init(stock: FilmStockProfile, overrides: LabTimingOverrides, dimension: Int) {
        self.stockID = stock.id
        let lights = overrides.printerLightsRGB ?? SIMD3<Float>(
            Float(stock.printStock.defaultPrinterLightsRGB.first ?? 25),
            Float(stock.printStock.defaultPrinterLightsRGB.dropFirst().first ?? 25),
            Float(stock.printStock.defaultPrinterLightsRGB.dropFirst(2).first ?? 25)
        )
        self.printerR = Int((lights.x * 10).rounded())
        self.printerG = Int((lights.y * 10).rounded())
        self.printerB = Int((lights.z * 10).rounded())
        self.negativeExposure = Int(((overrides.negativeExposureEV ?? 0) * 100).rounded())
        self.printContrast = Int(((overrides.printContrast ?? 1) * 1000).rounded())
        self.saturation = Int(((overrides.saturation ?? 1) * 1000).rounded())
        self.halationScale = Int((overrides.halationScale * 100).rounded())
        self.negativeFade = overrides.negativeFadeOverride ?? stock.negativeFade.enabled
        self.printFade = overrides.printFadeOverride ?? stock.printFade.enabled
        self.dimension = dimension
    }
}

/// Grades a display-encoded sRGB image with the live viewfinder 33³ Film V2 LUT on the CPU.
///
/// The quick preview generated from the `.speed` capture companion is **ungraded** Apple output;
/// the live viewfinder shows the selected film stock through this exact LUT. Applying the cached
/// LUT to the quick preview makes the Darkroom's first frame (while the full Cinema Full render is
/// still running) match the viewfinder look instead of the flat companion image.
extension LiveFilmLUTBaker {
    /// Applies the stock's baked live film LUT to JPEG bytes and returns JPEG bytes.
    func grade(
        jpegData: Data,
        stock: FilmStockProfile,
        overrides: LabTimingOverrides = LabTimingOverrides(),
        quality: Double = 0.85
    ) -> Data? {
        let lut = bake(stock: stock, overrides: overrides)
        guard let source = CGImageSourceCreateWithData(jpegData as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return Self.applyLUT(lut, to: image, quality: quality)
    }

    /// Trilinear 3D LUT grade of a `CGImage` in display sRGB (CPU, off-MainActor).
    nonisolated static func applyLUT(_ data: LiveFilmLUTData, to image: CGImage, quality: Double = 0.85) -> Data? {
        let n = data.dimension
        guard n >= 2, data.halfBits.count == n * n * n * 4 else { return nil }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0, let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let rowBytes = RawDemosaic.alignedRowBytes(width: width, bytesPerPixel: 4)
        var canvas = [UInt8](repeating: 0, count: rowBytes * height)
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )
        let drew: Bool = canvas.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: rowBytes,
                      space: sRGB,
                      bitmapInfo: bitmapInfo.rawValue
                  ) else { return false }
            context.clear(CGRect(x: 0, y: 0, width: width, height: height))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drew else { return nil }
        var table = [Float](repeating: 0, count: n * n * n * 4)
        for index in table.indices {
            table[index] = Float(Float16(bitPattern: data.halfBits[index]))
        }
        let maxIndex = n - 1
        let scale = Float(maxIndex)
        func texel(_ r: Int, _ g: Int, _ b: Int) -> Int {
            ((b * n + g) * n + r) * 4
        }
        var out = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            let srcRow = y * rowBytes
            for x in 0..<width {
                let s = srcRow + x * 4
                let t = (y * width + x) * 4
                let fr = min(max(Float(canvas[s]) / 255.0, 0), 1) * scale
                let fg = min(max(Float(canvas[s + 1]) / 255.0, 0), 1) * scale
                let fb = min(max(Float(canvas[s + 2]) / 255.0, 0), 1) * scale
                let r0 = min(Int(fr.rounded(.down)), maxIndex - 1)
                let g0 = min(Int(fg.rounded(.down)), maxIndex - 1)
                let b0 = min(Int(fb.rounded(.down)), maxIndex - 1)
                let dr = fr - Float(r0)
                let dg = fg - Float(g0)
                let db = fb - Float(b0)
                let r1 = r0 + 1, g1 = g0 + 1, b1 = b0 + 1
                for channel in 0..<3 {
                    let c000 = table[texel(r0, g0, b0) + channel]
                    let c100 = table[texel(r1, g0, b0) + channel]
                    let c010 = table[texel(r0, g1, b0) + channel]
                    let c110 = table[texel(r1, g1, b0) + channel]
                    let c001 = table[texel(r0, g0, b1) + channel]
                    let c101 = table[texel(r1, g0, b1) + channel]
                    let c011 = table[texel(r0, g1, b1) + channel]
                    let c111 = table[texel(r1, g1, b1) + channel]
                    let c00 = c000 + (c100 - c000) * dr
                    let c10 = c010 + (c110 - c010) * dr
                    let c01 = c001 + (c101 - c001) * dr
                    let c11 = c011 + (c111 - c011) * dr
                    let c0 = c00 + (c10 - c00) * dg
                    let c1 = c01 + (c11 - c01) * dg
                    let value = c0 + (c1 - c0) * db
                    out[t + channel] = UInt8(clamping: Int((min(max(value, 0), 1) * 255.0).rounded()))
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(out) as CFData) else { return nil }
        let outInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )
        guard let graded = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: sRGB,
            bitmapInfo: outInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        ) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        CGImageDestinationAddImage(
            destination,
            graded,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}

/// Creates Metal `.type3D` `.rgba16Float` LUT textures with trilinear sampling support.
enum LiveFilmLUTTextureFactory {
    static func makeTexture(device: MTLDevice, data: LiveFilmLUTData) -> MTLTexture? {
        makeTexture(device: device, dimension: data.dimension, halfBits: data.halfBits)
    }

    static func makeTexture(device: MTLDevice, data: LiveSpectralLUTData) -> MTLTexture? {
        makeTexture(device: device, dimension: data.dimension, halfBits: data.halfBits)
    }

    private static func makeTexture(
        device: MTLDevice,
        dimension n: Int,
        halfBits: [UInt16]
    ) -> MTLTexture? {
        guard n >= 2, halfBits.count == n * n * n * 4 else { return nil }
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = .rgba16Float
        descriptor.width = n
        descriptor.height = n
        descriptor.depth = n
        descriptor.mipmapLevelCount = 1
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        let rowBytes = n * 4 * MemoryLayout<UInt16>.stride
        let sliceBytes = rowBytes * n
        let region = MTLRegionMake3D(0, 0, 0, n, n, n)
        let ok: Bool = halfBits.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return false }
            texture.replace(
                region: region,
                mipmapLevel: 0,
                slice: 0,
                withBytes: base,
                bytesPerRow: rowBytes,
                bytesPerImage: sliceBytes
            )
            return true
        }
        return ok ? texture : nil
    }
}
